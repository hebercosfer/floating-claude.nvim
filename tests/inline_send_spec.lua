-- Getting an inline request into Claude: whether now is a good time (the gate),
-- how it goes in (the paste), and whether anything has been typed into
-- Claude's terminal since its last prompt, which is what tells a draft from the
-- prompt Claude Code suggests.

local record = require("floating-claude.hooks.record")
local send = require("floating-claude.inline.send")

describe("inline send", function()
  describe("gate", function()
    -- when_busy, session phase, draft, typed -> what to do.
    local rows = {
      -- "send" skips only the wait for Claude's turn: busy or not, it goes at
      -- once, and Claude Code queues it...
      { "send", "idle", "", false, "send" },
      { "send", "working", "", false, "send" },
      { "send", "working", "", true, "send" },
      -- ...but not over a question Claude is asking...
      { "send", "request", "", false, "asking" },
      { "send", "request", "half a thought", true, "asking" },
      { "send", "request", nil, false, "asking" },
      -- ...nor over a draft you typed, busy or not (nil: it could not be read)...
      { "send", "idle", "half a thought", true, "draft" },
      { "send", "working", "half a thought", true, "draft" },
      { "send", "idle", nil, false, "draft" },
      { "send", "working", nil, true, "draft" },
      -- ...but text nobody typed is Claude's suggestion, and as good as empty.
      { "send", "idle", "In three words, what is Neovim?", false, "send" },
      { "send", "working", "In three words, what is Neovim?", false, "send" },
      -- "wait": a request open is asking, before anything else.
      { "wait", "request", "", false, "asking" },
      { "wait", "request", "half a thought", true, "asking" },
      { "wait", "request", nil, false, "asking" },
      -- then a draft in the box, even while Claude works.
      { "wait", "idle", "half a thought", true, "draft" },
      { "wait", "working", "half a thought", true, "draft" },
      -- a box that cannot be read counts as a draft: do not paste over it.
      { "wait", "idle", nil, false, "draft" },
      { "wait", "idle", nil, true, "draft" },
      { "wait", "working", nil, false, "draft" },
      -- then a turn in progress.
      { "wait", "working", "", false, "wait" },
      { "wait", "working", "", true, "wait" },
      -- else it goes.
      { "wait", "idle", "", false, "send" },
      { "wait", "idle", "", true, "send" },
      -- text nobody typed is Claude's suggestion, and as good as an empty box.
      { "wait", "idle", "In three words, what is Neovim?", false, "send" },
      { "wait", "working", "In three words, what is Neovim?", false, "wait" },
      { "wait", "request", "In three words, what is Neovim?", false, "asking" },
      -- the same text, typed into the terminal, is a draft.
      { "wait", "idle", "In three words, what is Neovim?", true, "draft" },
      { "wait", "working", "In three words, what is Neovim?", true, "draft" },
    }

    for _, row in ipairs(rows) do
      local busy, phase, draft, typed, want = unpack(row, 1, 5)
      local what = ("%s, %s, draft %s, %s"):format(
        busy,
        phase,
        draft == nil and "unreadable" or (draft == "" and "empty" or "text"),
        typed and "typed" or "not typed"
      )
      it(what .. " -> " .. want, function()
        assert.equals(want, send.gate(busy, phase, draft, typed))
      end)
    end

    -- A Claude just started has not drawn its input box yet: a box that cannot
    -- be read then is Claude starting, not a draft, and the request waits for it
    -- -- whichever way when_busy is set, for there is nothing yet to paste into.
    describe("while Claude is starting", function()
      for _, busy in ipairs({ "wait", "send" }) do
        it(busy .. ": waits for an unreadable box, typed into or not", function()
          assert.equals("starting", send.gate(busy, "idle", nil, false, true))
          assert.equals("starting", send.gate(busy, "idle", nil, true, true))
          assert.equals("starting", send.gate(busy, "working", nil, false, true))
        end)

        it(busy .. ": still says Claude is asking before anything else", function()
          assert.equals("asking", send.gate(busy, "request", nil, false, true))
        end)

        it(busy .. ": reads a box it can read as it always does", function()
          assert.equals("send", send.gate(busy, "idle", "", false, true))
          assert.equals("draft", send.gate(busy, "idle", "half a thought", true, true))
        end)
      end
    end)

    it("does not paste over text when it cannot tell whether it was typed", function()
      assert.equals("draft", send.gate("wait", "idle", "some text"))
      assert.equals("draft", send.gate("send", "idle", "some text"))
    end)

    it("never makes `send` wait, whatever Claude and the box are doing", function()
      for _, phase in ipairs({ "idle", "working", "request" }) do
        for _, draft in ipairs({ "", "text" }) do
          for _, typed in ipairs({ true, false }) do
            assert.is_not.equals("wait", send.gate("send", phase, draft, typed))
          end
        end
        assert.is_not.equals("wait", send.gate("send", phase, nil, false))
      end
    end)
  end)

  describe("paste", function()
    local calls, chansend

    before_each(function()
      calls = {}
      chansend = vim.fn.chansend
      vim.fn.chansend = function(job, data)
        table.insert(calls, { job, data })
        return #data
      end
    end)

    after_each(function()
      vim.fn.chansend = chansend
    end)

    it("pastes the text in brackets, then presses Enter", function()
      send.paste(7, "@lua/net.lua#L12-14 add a retry")
      assert.same({
        { 7, "\27[200~@lua/net.lua#L12-14 add a retry\27[201~" },
        { 7, "\r" },
      }, calls)
    end)

    it("keeps the line breaks of a multi-line text in the one paste", function()
      send.paste(7, "first\nsecond")
      assert.same({
        { 7, "\27[200~first\nsecond\27[201~" },
        { 7, "\r" },
      }, calls)
    end)

    it("leaves an escape in the text out of the paste, where it could end it early", function()
      send.paste(7, "a\27[201~\rb")
      assert.same({
        { 7, "\27[200~a[201~\rb\27[201~" },
        { 7, "\r" },
      }, calls)
    end)
  end)

  describe("typing", function()
    local buf, other, box_readable

    before_each(function()
      buf = vim.api.nvim_create_buf(false, true)
      other = vim.api.nvim_create_buf(false, true)
      -- Claude's box is on the screen unless a spec says it is not.
      box_readable = send.box_readable
      send.box_readable = function()
        return true
      end
    end)

    after_each(function()
      send.box_readable = box_readable
      send.unwatch_typing()
      vim.api.nvim_buf_delete(buf, { force = true })
      vim.api.nvim_buf_delete(other, { force = true })
      send.reset_typed()
    end)

    it("starts out with nothing typed", function()
      send.watch_typing(buf)
      assert.is_false(send.typed())
    end)

    it("does not take the keys of a buffer that is not a terminal for typing", function()
      vim.api.nvim_set_current_buf(buf)
      send.watch_typing(buf)
      vim.api.nvim_feedkeys(vim.keycode("ix<Esc>"), "tx", false)
      assert.equals("x", vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1])
      assert.is_false(send.typed())
    end)

    describe("a paste", function()
      local original, calls

      before_each(function()
        original, calls = vim.paste, {}
        vim.paste = function(lines, phase)
          table.insert(calls, { lines, phase })
          return true
        end
      end)

      after_each(function()
        send.unwatch_typing()
        vim.paste = original
      end)

      it("into the watched buffer counts as typed, and goes on to the real paste", function()
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        assert.is_true(vim.paste({ "a draft", "of two lines" }, -1))
        assert.same({ { { "a draft", "of two lines" }, -1 } }, calls)
        assert.is_true(send.typed())
      end)

      it("hands the real paste's answer back", function()
        vim.paste = function()
          return false
        end
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        assert.is_false(vim.paste({ "x" }, -1))
        assert.is_true(send.typed())
      end)

      it("into another buffer does not count, though it goes through", function()
        vim.api.nvim_set_current_buf(other)
        send.watch_typing(buf)
        assert.is_true(vim.paste({ "elsewhere" }, -1))
        assert.equals(1, #calls)
        assert.is_false(send.typed())
      end)

      it("while no input box is on the screen does not count, though it goes through", function()
        send.box_readable = function()
          return false
        end
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        assert.is_true(vim.paste({ "answering a dialog" }, -1))
        assert.equals(1, #calls)
        assert.is_false(send.typed())
        assert.is_nil(send.typed_at())
      end)

      it("of nothing does not count", function()
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        vim.paste({ "" }, -1)
        vim.paste({}, -1)
        assert.is_false(send.typed())
      end)

      it("is not what send.paste makes: that goes to the job, not through vim.paste", function()
        local chansend = vim.fn.chansend
        vim.fn.chansend = function(_, data)
          return #data
        end
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        send.paste(7, "@lua/net.lua#L1 x")
        vim.fn.chansend = chansend
        assert.is_false(send.typed())
        assert.equals(0, #calls)
      end)

      it(
        "is wrapped once however often the watch begins, and put back by unwatch_typing",
        function()
          local before = vim.paste
          send.watch_typing(buf)
          local wrapped = vim.paste
          assert.is_not.equals(before, wrapped)
          send.watch_typing(other)
          send.watch_typing(buf)
          assert.equals(wrapped, vim.paste)
          send.unwatch_typing()
          assert.equals(before, vim.paste)
        end
      )

      it("is no longer seen once the watch is taken down", function()
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        send.unwatch_typing()
        vim.paste({ "x" }, -1)
        assert.is_false(send.typed())
      end)

      it("leaves a wrapper somebody put on top of ours where it is, and goes quiet", function()
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        local ours = vim.paste
        local theirs = function(lines, phase)
          return ours(lines, phase)
        end
        vim.paste = theirs
        send.unwatch_typing()
        assert.equals(theirs, vim.paste)
        vim.paste({ "x" }, -1)
        assert.is_false(send.typed())
        assert.equals(1, #calls)
      end)
    end)

    describe("typed_at", function()
      local original, now_ms, clock

      before_each(function()
        original, now_ms, clock = vim.paste, record.now_ms, 1000
        record.now_ms = function()
          return clock
        end
        vim.paste = function()
          return true
        end
        vim.api.nvim_set_current_buf(buf)
      end)

      after_each(function()
        send.unwatch_typing()
        vim.paste = original
        record.now_ms = now_ms
      end)

      it("is nil while nothing has been typed", function()
        send.watch_typing(buf)
        assert.is_nil(send.typed_at())
      end)

      it("is when something was last put into the terminal, in record.now_ms's time", function()
        send.watch_typing(buf)
        vim.paste({ "a draft" }, -1)
        assert.equals(1000, send.typed_at())
        clock = 1300
        vim.paste({ "more" }, -1)
        assert.equals(1300, send.typed_at())
      end)

      it("is not moved by a paste that does not count", function()
        send.watch_typing(buf)
        vim.paste({ "a draft" }, -1)
        clock = 1300
        vim.paste({ "" }, -1)
        assert.equals(1000, send.typed_at())
      end)

      it("goes with what was typed: on reset_typed, and on a watch that begins afresh", function()
        send.watch_typing(buf)
        vim.paste({ "a draft" }, -1)
        send.reset_typed()
        assert.is_nil(send.typed_at())
        vim.paste({ "a draft" }, -1)
        send.watch_typing(buf)
        assert.is_nil(send.typed_at())
      end)

      it("goes when the box reads empty, as the typing does", function()
        send.watch_typing(buf)
        vim.paste({ "a draft" }, -1)
        clock = clock + send.SETTLE_MS
        send.note_box("a draft")
        assert.equals(1000, send.typed_at())
        send.note_box("")
        assert.is_nil(send.typed_at())
      end)

      it("is nil once the watch is taken down", function()
        send.watch_typing(buf)
        vim.paste({ "a draft" }, -1)
        send.unwatch_typing()
        assert.is_nil(send.typed_at())
      end)
    end)

    -- Whether Claude's input box has been on the screen since the watch began:
    -- until it has, Claude is still starting.
    describe("box_seen", function()
      after_each(function()
        send.unwatch_typing()
      end)

      it("is false when the watch begins, and while the box cannot be read", function()
        send.note_box("")
        send.watch_typing(buf)
        assert.is_false(send.box_seen())
        send.note_box(nil)
        send.note_stop(nil)
        assert.is_false(send.box_seen())
      end)

      it("is true once the box is read, empty or not, at a key or at a Stop", function()
        send.watch_typing(buf)
        send.note_box("")
        assert.is_true(send.box_seen())
        send.watch_typing(buf)
        send.note_box('Try "write a test"')
        assert.is_true(send.box_seen())
        send.watch_typing(buf)
        send.note_stop("")
        assert.is_true(send.box_seen())
      end)

      it("stays true when the box later cannot be read: a dialog over it", function()
        send.watch_typing(buf)
        send.note_box("")
        send.note_box(nil)
        assert.is_true(send.box_seen())
      end)

      it("is true even when a key a moment ago keeps the read from counting", function()
        local original, now_ms, clock = vim.paste, record.now_ms, 1000
        record.now_ms = function()
          return clock
        end
        vim.paste = function()
          return true
        end
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        vim.paste({ "k" }, -1)
        send.note_box("k")
        vim.paste = original
        record.now_ms = now_ms
        assert.is_true(send.box_seen())
      end)

      it("is forgotten by a new watch and by unwatch_typing", function()
        send.watch_typing(buf)
        send.note_box("")
        send.watch_typing(buf)
        assert.is_false(send.box_seen())
        send.note_box("")
        send.unwatch_typing()
        assert.is_false(send.box_seen())
      end)
    end)

    describe("note_box", function()
      local original, now_ms, clock

      before_each(function()
        original, now_ms, clock = vim.paste, record.now_ms, 1000
        record.now_ms = function()
          return clock
        end
        vim.paste = function()
          return true
        end
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        -- Something typed, in the one way a spec can do here, a while ago: the
        -- screen has caught up with it.
        vim.paste({ "a draft" }, -1)
        clock = clock + send.SETTLE_MS
      end)

      after_each(function()
        send.unwatch_typing()
        vim.paste = original
        record.now_ms = now_ms
      end)

      -- The screen may not show a key yet a moment after it: an empty box then is
      -- not believed, whoever reads it.
      it("does not forget a key within SETTLE_MS of it, the box empty or not", function()
        clock = 1000 + send.SETTLE_MS - 1
        send.note_box("")
        assert.is_true(send.typed())
        clock = 1000 + send.SETTLE_MS
        send.note_box("")
        assert.is_false(send.typed())
      end)

      it("forgets what was typed when the box reads empty", function()
        assert.is_true(send.typed())
        send.note_box("")
        assert.is_false(send.typed())
      end)

      it("keeps it while the box holds text", function()
        send.note_box("a draft")
        assert.is_true(send.typed())
      end)

      it("keeps it when the box could not be read", function()
        send.note_box(nil)
        assert.is_true(send.typed())
      end)

      it("makes the gate send again over what was typed and then deleted", function()
        assert.equals("draft", send.gate("wait", "idle", "half", send.typed()))
        send.note_box("")
        assert.equals("send", send.gate("wait", "idle", "Claude's next suggestion", send.typed()))
      end)
    end)

    -- After a turn Claude Code fills the box with a suggestion, so it never reads
    -- empty: one stray key -- an arrow, Ctrl-C -- would count as a draft until
    -- the next prompt. What the box held before you typed tells it apart.
    describe("what the box held before you typed", function()
      local parser = require("floating-claude.parser")
      local original_paste, original_draft, now_ms, screen, clock

      -- A key typed into Claude's terminal, with the box showing `before` as it
      -- goes in and `after` once it has: a paste is the one way a spec can type
      -- here, and it reads the box the way a key does. Then the screen catches up.
      local function key(before, after)
        screen = before
        vim.paste({ "k" }, -1)
        screen = after
        clock = clock + send.SETTLE_MS
      end

      before_each(function()
        send.box_readable = box_readable
        now_ms, clock = record.now_ms, 1000
        record.now_ms = function()
          return clock
        end
        original_draft = parser.input_draft
        parser.input_draft = function()
          return screen
        end
        original_paste = vim.paste
        vim.paste = function()
          return true
        end
        vim.api.nvim_set_current_buf(buf)
        send.watch_typing(buf)
        screen = ""
      end)

      after_each(function()
        send.unwatch_typing()
        vim.paste = original_paste
        parser.input_draft = original_draft
        record.now_ms = now_ms
      end)

      it("does not forget a key a moment after it, the suggestion still on screen", function()
        screen = "Fix the test"
        vim.paste({ "k" }, -1)
        clock = clock + 50
        send.note_box("Fix the test")
        assert.is_true(send.typed())
      end)

      -- At a Stop the box may not show a key that went in just before it: what
      -- is read there is only remembered, never taken to clear the typing.
      describe("note_stop", function()
        it("remembers the box when nothing is typed", function()
          send.note_stop("Run the suite")
          key("Run the suite", "Run the suite")
          send.note_box("Run the suite")
          assert.is_false(send.typed())
        end)

        it("never forgets typing, the box empty or as remembered", function()
          key("Fix the test", "Fix the test")
          send.note_stop("")
          assert.is_true(send.typed())
          send.note_stop("Fix the test")
          assert.is_true(send.typed())
        end)

        it("does not remember a box you have typed into", function()
          key("Fix the test", "half")
          send.note_stop("half")
          send.note_box("Fix the test")
          assert.is_false(send.typed())
        end)

        it("changes nothing on a box it cannot read", function()
          send.note_stop("Run the suite")
          send.note_stop(nil)
          key("Run the suite", "Run the suite")
          send.note_box("Run the suite")
          assert.is_false(send.typed())
        end)
      end)

      it("forgets a key that left Claude's suggestion as it was", function()
        key("Fix the test", "Fix the test")
        assert.is_true(send.typed())
        send.note_box(screen)
        assert.is_false(send.typed())
        assert.is_nil(send.typed_at())
        assert.equals("send", send.gate("wait", "idle", screen, send.typed()))
      end)

      it("keeps a prompt the key brought back, and text you typed", function()
        key("Fix the test", "an earlier prompt")
        send.note_box(screen)
        assert.is_true(send.typed())
        assert.equals("draft", send.gate("wait", "idle", screen, send.typed()))
        send.note_box("Fix the test and more")
        assert.is_true(send.typed())
      end)

      it("keeps an @-mention put in the box", function()
        key("Fix the test", "@lua/net.lua#L1 ")
        send.note_box(screen)
        assert.is_true(send.typed())
      end)

      it("does not learn the box while something is typed in it", function()
        key("Fix the test", "half")
        key("half", "half a thought")
        send.note_box("half")
        assert.is_true(send.typed())
        send.note_box("Fix the test")
        assert.is_false(send.typed())
      end)

      it("learns the next suggestion after the next turn, and forgets the last", function()
        key("Fix the test", "Fix the test")
        send.note_box(screen)
        assert.is_false(send.typed())
        -- Claude takes a prompt, and suggests something else after the turn.
        send.reset_typed()
        key("Run the suite", "Run the suite")
        send.note_box("Fix the test")
        assert.is_true(send.typed())
        send.note_box("Run the suite")
        assert.is_false(send.typed())
      end)

      it("changes nothing on a box it cannot read", function()
        key("Fix the test", "Fix the test")
        send.note_box(nil)
        assert.is_true(send.typed())
      end)
    end)

    describe("is_typing", function()
      -- The key, as typed, of a terminal-mode mapping of floating-claude's own.
      local OWN = "<C-x><C-m>"

      before_each(function()
        send.watch_typing(buf, { own_keys = { OWN } })
      end)

      local function typing(key, pressed, mode, current, prev)
        return send.is_typing(buf, key, pressed, mode, current or buf, prev)
      end

      local function key(k)
        return vim.keycode(k)
      end

      it(
        "is a text key that reaches the terminal, in terminal mode, in the watched buffer",
        function()
          assert.is_true(typing("a", "a", "t"))
          assert.is_true(typing(" ", " ", "t"))
          assert.is_true(typing("É", "É", "t"))
        end
      )

      -- Claude Code builds a draft out of keys that are not text, too: the
      -- up arrow and Ctrl-R bring back an earlier prompt, Tab and the right
      -- arrow take its suggestion. So any key that reaches the terminal is
      -- typing, but for the few below.
      it("is a key that brings back an earlier prompt: Up, Ctrl-R", function()
        assert.is_true(typing(key("<Up>"), key("<Up>"), "t"))
        assert.is_true(typing(key("<C-r>"), key("<C-r>"), "t"))
      end)

      it("is a key that takes Claude Code's suggestion: Tab, the right arrow", function()
        assert.is_true(typing(key("<Tab>"), key("<Tab>"), "t"))
        assert.is_true(typing(key("<Right>"), key("<Right>"), "t"))
      end)

      it("is any other key: Backspace, a chord, a function key", function()
        for _, k in ipairs({ "<BS>", "<S-Tab>", "<M-a>", "<C-j>", "<C-c>", "<F5>", "<Down>" }) do
          assert.is_true(typing(key(k), key(k), "t"), k)
        end
      end)

      it("is a key mapped to something else, which may well type into Claude", function()
        -- <C-q> mapped to x: Neovim hands over the x, and the key as typed.
        assert.is_true(typing("x", "\17", "t"))
        -- A mapping that pastes: the first key it makes, and the key typed.
        assert.is_true(typing("\28", key("<F6>"), "t"))
      end)

      it("is not Enter, which sends what is in the box, nor Esc", function()
        assert.is_false(typing("\r", "\r", "t"))
        assert.is_false(typing("\27", "\27", "t"))
        -- Nor what a mapping of yours on either of them does.
        assert.is_false(typing("\28", "\27", "t"))
      end)

      it("is not a key of floating-claude's own terminal mappings", function()
        -- The minimize key, mapped to a function: Neovim hands over K_LUA.
        assert.is_false(typing(key("<Cmd>"), key(OWN), "t"))
        assert.is_true(typing(key("<Cmd>"), key("<C-x><C-n>"), "t"))
      end)

      it("is not the keys that leave terminal mode, which never reach the terminal", function()
        assert.is_false(typing("\28", "\28", "t"))
        assert.is_false(typing("\14", "\14", "t", buf, "\28"))
        assert.is_false(typing("\15", "\15", "t", buf, "\28"))
        -- Ctrl-N or Ctrl-O on their own do reach it.
        assert.is_true(typing("\14", "\14", "t", buf, "a"))
        assert.is_true(typing("\15", "\15", "t"))
      end)

      it("is not the mouse", function()
        for _, k in ipairs({
          "<LeftMouse>",
          "<LeftRelease>",
          "<LeftDrag>",
          "<RightMouse>",
          "<C-LeftMouse>",
          "<ScrollWheelUp>",
          "<ScrollWheelDown>",
          "<S-ScrollWheelLeft>",
          "<RightRelease>",
          "<MiddleRelease>",
          "<MiddleDrag>",
          "<MouseMove>",
        }) do
          assert.is_false(typing(key(k), key(k), "t"), k)
        end
      end)

      it("is the middle button, which pastes into the terminal", function()
        assert.is_true(typing(key("<MiddleMouse>"), key("<MiddleMouse>"), "t"))
        assert.is_true(typing(key("<C-MiddleMouse>"), key("<C-MiddleMouse>"), "t"))
      end)

      it("is not a key typed in another buffer", function()
        assert.is_false(typing("a", "a", "t", other))
      end)

      it("is not a key in any mode but terminal mode", function()
        for _, mode in ipairs({ "n", "i", "nt", "c", "v", "no" }) do
          assert.is_false(typing("a", "a", mode), mode)
        end
      end)

      it("is a put in terminal-normal mode, which sends the register to the terminal", function()
        assert.is_true(typing("p", "p", "nt"))
        assert.is_true(typing("P", "P", "nt"))
      end)

      it("is a put from <C-\\><C-o>, one normal-mode command out of terminal mode", function()
        assert.is_true(typing("p", "p", "ntT"))
        assert.is_true(typing("P", "P", "ntT"))
        assert.is_false(typing("j", "j", "ntT"))
        assert.is_false(typing("p", "p", "ntT", other))
      end)

      it("is not a put anywhere else, nor another key in terminal-normal mode", function()
        assert.is_false(typing("p", "p", "n"))
        assert.is_false(typing("p", "p", "i"))
        assert.is_false(typing("p", "p", "nt", other))
        assert.is_false(typing("j", "j", "nt"))
        assert.is_false(typing("y", "y", "nt"))
      end)

      it("is not a key that was not typed", function()
        assert.is_false(typing("a", "", "t"))
      end)

      it("forgets the own keys of a watch that is taken down", function()
        send.unwatch_typing()
        send.watch_typing(buf)
        assert.is_true(typing(key("<Cmd>"), key(OWN), "t"))
      end)
    end)

    -- claudecode.nvim puts text in Claude's box without a key being pressed:
    -- an @-mention (:ClaudeCodeSend, :ClaudeCodeAdd, <leader>as, <leader>ab)
    -- through send_at_mention, and text through its terminal's
    -- send_to_terminal (:ClaudeCodeSendText! leaves it there unsent).
    describe("claudecode.nvim's sends", function()
      local main, term, calls

      before_each(function()
        calls = {}
        main = {
          send_at_mention = function(...)
            table.insert(calls, { "mention", ... })
            return true, nil
          end,
        }
        term = {
          send_to_terminal = function(...)
            table.insert(calls, { "text", ... })
            return false
          end,
        }
        package.loaded["claudecode"] = main
        package.loaded["claudecode.terminal"] = term
      end)

      after_each(function()
        send.unwatch_typing()
        package.loaded["claudecode"] = nil
        package.loaded["claudecode.terminal"] = nil
      end)

      it("an @-mention counts as typed, and goes on as it would have", function()
        send.watch_typing(buf)
        local ok, err = main.send_at_mention("/x/net.lua", 1, 3, "ClaudeCodeSend")
        assert.same({ true, nil }, { ok, err })
        assert.same({ { "mention", "/x/net.lua", 1, 3, "ClaudeCodeSend" } }, calls)
        assert.is_true(send.typed())
        assert.is_not_nil(send.typed_at())
      end)

      it("text sent to the terminal counts as typed, and goes on as it would have", function()
        send.watch_typing(buf)
        assert.is_false(term.send_to_terminal("half a thought", { submit = false }))
        assert.same({ { "text", "half a thought", { submit = false } } }, calls)
        assert.is_true(send.typed())
      end)

      it("counts what an @-mention that starts Claude leaves, under the new watch", function()
        -- Not connected: claudecode.nvim queues the mention and opens the
        -- terminal, and the watch begins afresh with the new Claude.
        main.send_at_mention = function()
          send.watch_typing(other)
          return true
        end
        send.watch_typing(buf)
        main.send_at_mention("/x/net.lua")
        assert.is_true(send.typed())
      end)

      it("counts nothing while nothing is watched", function()
        send.watch_typing(buf)
        send.unwatch_typing()
        main.send_at_mention("/x/net.lua")
        assert.is_false(send.typed())
        assert.equals(1, #calls)
      end)

      it(
        "are wrapped once however often the watch begins, and put back by unwatch_typing",
        function()
          local mention, text = main.send_at_mention, term.send_to_terminal
          send.watch_typing(buf)
          local wrapped = main.send_at_mention
          assert.is_not.equals(mention, wrapped)
          assert.is_not.equals(text, term.send_to_terminal)
          send.watch_typing(other)
          send.watch_typing(buf)
          assert.equals(wrapped, main.send_at_mention)
          send.unwatch_typing()
          assert.equals(mention, main.send_at_mention)
          assert.equals(text, term.send_to_terminal)
        end
      )

      it("leaves a wrapper somebody put on top of ours where it is, and goes quiet", function()
        send.watch_typing(buf)
        local ours = main.send_at_mention
        local theirs = function(...)
          return ours(...)
        end
        main.send_at_mention = theirs
        send.unwatch_typing()
        assert.equals(theirs, main.send_at_mention)
        main.send_at_mention("/x/net.lua")
        assert.is_false(send.typed())
        assert.equals(1, #calls)
      end)

      it("are left alone where claudecode.nvim is not loaded, or names them otherwise", function()
        package.loaded["claudecode"] = nil
        package.loaded["claudecode.terminal"] = { send = true }
        assert.has_no.errors(function()
          send.watch_typing(buf)
          send.unwatch_typing()
        end)
        assert.same({ send = true }, package.loaded["claudecode.terminal"])
      end)
    end)

    describe("with a real terminal", function()
      -- Terminal mode needs the main loop, which a spec runs inside of, so
      -- this runs a Neovim of its own, once, and each spec reads what it found.
      local function run(script)
        local dir = vim.fn.tempname()
        vim.fn.mkdir(dir, "p")
        local out = dir .. "/out.json"
        local file = dir .. "/script.lua"
        vim.fn.writefile(vim.split(script:gsub("OUT", vim.inspect(out)), "\n"), file)
        local done = vim
          .system({
            vim.v.progpath,
            "--headless",
            "--noplugin",
            "-u",
            "NONE",
            "-c",
            "set runtimepath^=" .. vim.fn.fnameescape(vim.fn.getcwd()),
            "-c",
            "luafile " .. file,
          }, { text = true })
          :wait(30000)
        assert.equals(0, done.code, done.stderr)
        local lines = vim.fn.readfile(out)
        vim.fn.delete(dir, "rf")
        local seen = {}
        for _, pair in ipairs(vim.json.decode(table.concat(lines, "\n"))) do
          seen[pair[1]] = pair[2]
        end
        return seen
      end

      local seen
      -- What the Neovim of its own saw, for each step: whether something was
      -- typed into Claude's terminal by it.
      local function saw(label)
        seen = seen
          or run([[
          local send = require("floating-claude.inline.send")
          local parser = require("floating-claude.parser")
          -- Claude's box is on the screen unless a step says it is not, and
          -- holds what `screen` says.
          local readable, screen = true, ""
          parser.input_draft = function() return readable and screen or nil end
          -- A clock of its own: a read of the box is a while after the key.
          local clock = 0
          require("floating-claude.hooks.record").now_ms = function() return clock end
          local function read_box() clock = clock + 1000; send.note_box(screen) end
          vim.keymap.set("t", "<C-q>", "x")
          vim.keymap.set("t", "<F5>", function() end)
          -- A mapping that pastes, as a terminal-mode mapping of yours might.
          vim.keymap.set("t", "<F6>", [=[<C-\><C-n>"+pi]=])

          -- Two terminals; Claude's is the first, and you are in the second.
          vim.cmd("enew")
          local claude = vim.api.nvim_get_current_buf()
          vim.fn.jobstart({ "cat" }, { term = true })
          -- floating-claude's own minimize key, as terminal.lua maps it.
          vim.keymap.set("t", "<C-x><C-m>", function() end, { buffer = claude })
          vim.cmd("enew")
          local second = vim.api.nvim_get_current_buf()
          vim.fn.jobstart({ "cat" }, { term = true })

          local seen = {}
          local function note(label)
            -- typed_at() is set exactly when something was typed.
            local typed, at = send.typed(), send.typed_at()
            local seen_typed = typed
            if typed ~= (at ~= nil) then
              seen_typed = "typed_at disagrees"
            end
            table.insert(seen, { label, seen_typed })
            send.reset_typed()
          end
          local function feed(keys, mode)
            vim.api.nvim_feedkeys(vim.keycode(keys), mode or "t", false)
          end

          send.watch_typing(claude, { own_keys = { "<C-x><C-m>" } })
          vim.cmd("startinsert")

          local steps = {
            function() note("nothing typed yet"); feed("a") end,
            function()
              note("a typed in the other terminal")
              vim.api.nvim_set_current_buf(claude)
              vim.cmd("startinsert")
            end,
            function() send.reset_typed(); feed("a") end,
            function() note("a typed in the watched terminal"); feed("<Up>") end,
            function() note("the up arrow"); feed("<C-r>") end,
            function() note("Ctrl-R"); feed("<Tab>") end,
            function() note("Tab"); feed("<Right>") end,
            function() note("the right arrow"); feed("<C-q>") end,
            function() note("a key mapped to another key"); feed("<F5>") end,
            function() note("a key mapped to a function"); feed("<C-x><C-m>") end,
            function() note("floating-claude's own key"); feed("<CR>") end,
            function() note("Enter"); feed("z", "n") end,
            function() note("a key that was not typed"); feed("<F6>") end,
            function() note("a mapping that pastes"); vim.cmd("startinsert") end,
            function() send.reset_typed(); feed("<C-\\><C-n>") end,
            function() note("Ctrl-\\ Ctrl-N, out of terminal mode"); feed("j") end,
            function() note("a motion in terminal-normal mode"); vim.fn.setreg('"', "put"); feed("p") end,
            function() note("p in terminal-normal mode"); feed("P") end,
            function() note("P in terminal-normal mode"); feed("i") end,
            function() send.reset_typed(); feed("<C-\\><C-o>") end,
            function() note("Ctrl-\\ Ctrl-O, out of terminal mode for a command"); vim.fn.setreg('"', "put"); feed("p") end,
            function() note("p after Ctrl-\\ Ctrl-O") end,
            function() send.reset_typed(); feed("<Esc>") end,
            function() note("Esc") end,
            function() vim.api.nvim_paste("pasted text", false, -1) end,
            function() note("a paste into the watched terminal"); readable = false; feed("a") end,
            function() note("a key with no box on the screen"); readable = true; feed("a") end,
            function() note("a key with the box on the screen"); screen = "Fix the test"; send.reset_typed(); feed("<Left>") end,
            function() read_box(); note("Left over the suggestion, which stays"); feed("<Down>") end,
            function() screen = "an earlier prompt"; read_box(); note("a key that brought back a prompt") end,
            function() screen = "Fix the test"; send.reset_typed(); feed("<Tab>") end,
            function() read_box(); note("Tab, which takes the suggestion"); send.reset_typed(); feed("<Right>") end,
            function() read_box(); note("Right, which takes it too") end,
          }
          local at = 0
          local function step()
            at = at + 1
            if steps[at] then
              steps[at]()
              vim.defer_fn(step, 150)
              return
            end
            local f = assert(io.open(OUT, "w"))
            f:write(vim.json.encode(seen))
            f:close()
            vim.cmd("qa!")
          end
          vim.defer_fn(step, 300)
        ]])
        assert.is_not_nil(seen[label], "no step " .. label)
        return seen[label]
      end

      it("sees nothing typed before anything is", function()
        assert.is_false(saw("nothing typed yet"))
      end)

      it("does not see a key typed in another terminal", function()
        assert.is_false(saw("a typed in the other terminal"))
      end)

      it("sees a text key", function()
        assert.is_true(saw("a typed in the watched terminal"))
      end)

      it("sees the up arrow, which brings back an earlier prompt", function()
        assert.is_true(saw("the up arrow"))
      end)

      it("sees Ctrl-R, which searches the earlier prompts", function()
        assert.is_true(saw("Ctrl-R"))
      end)

      it("sees Tab, which takes Claude Code's suggestion", function()
        assert.is_true(saw("Tab"))
      end)

      it("sees the right arrow, which takes it too", function()
        assert.is_true(saw("the right arrow"))
      end)

      it("sees a key mapped to another key", function()
        assert.is_true(saw("a key mapped to another key"))
      end)

      it("sees a key mapped to a function of yours", function()
        assert.is_true(saw("a key mapped to a function"))
      end)

      it("sees a mapping that pastes", function()
        assert.is_true(saw("a mapping that pastes"))
      end)

      it("does not see floating-claude's own key", function()
        assert.is_false(saw("floating-claude's own key"))
      end)

      it("does not see Enter, nor Esc", function()
        assert.is_false(saw("Enter"))
        assert.is_false(saw("Esc"))
      end)

      it("does not see a key that was not typed", function()
        assert.is_false(saw("a key that was not typed"))
      end)

      it("does not see the way out of terminal mode", function()
        assert.is_false(saw("Ctrl-\\ Ctrl-N, out of terminal mode"))
      end)

      it("sees a put in terminal-normal mode, and nothing else there", function()
        assert.is_false(saw("a motion in terminal-normal mode"))
        assert.is_true(saw("p in terminal-normal mode"))
        assert.is_true(saw("P in terminal-normal mode"))
      end)

      it("sees a put run by Ctrl-\\ Ctrl-O, and not the way out itself", function()
        assert.is_false(saw("Ctrl-\\ Ctrl-O, out of terminal mode for a command"))
        assert.is_true(saw("p after Ctrl-\\ Ctrl-O"))
      end)

      it("sees a paste", function()
        assert.is_true(saw("a paste into the watched terminal"))
      end)

      it("forgets a stray key that left Claude's suggestion as it was", function()
        assert.is_false(saw("Left over the suggestion, which stays"))
        assert.is_true(saw("a key that brought back a prompt"))
      end)

      it("keeps a key that took the suggestion, which then reads the same", function()
        assert.is_true(saw("Tab, which takes the suggestion"))
        assert.is_true(saw("Right, which takes it too"))
      end)

      it("sees a key only while the box is on the screen", function()
        assert.is_false(saw("a key with no box on the screen"))
        assert.is_true(saw("a key with the box on the screen"))
      end)
    end)
  end)
end)
