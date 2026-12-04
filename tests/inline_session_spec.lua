-- Inline mode in session mode, end to end: a request typed into the running
-- Claude, followed through its hook records and the regular look at the screen,
-- and shown as the lines under the code. Claude is a scripted session (records
-- injected as the hooks would deliver them), a `cat` standing in for its job,
-- and the paste, the screen and the clock are the spec's.

local config = require("floating-claude.config")
local inline = require("floating-claude.inline")
local input = require("floating-claude.inline.input")
local lines = require("floating-claude.inline.lines")
local parser = require("floating-claude.parser")
local process = require("floating-claude.inline.headless.process")
local record = require("floating-claude.hooks.record")
local request = require("floating-claude.inline.request")
local send = require("floating-claude.inline.send")
local session = require("floating-claude.hooks.session")
local state = require("floating-claude.state")

local DRAFT = "Claude's prompt has a draft · <CR> to open Claude"
local ASKING = "Claude is asking you something · <CR> to open Claude"
local EXITED = "Claude exited · start it with :ClaudeCode"
local WAITING = "waiting for Claude to finish · :FloatingClaudeInline clear cancels"
local STARTING = "waiting for Claude to start · :FloatingClaudeInline clear cancels"
local THINKING = "thinking… · :FloatingClaudeInline clear cancels"
local NO_SESSION = "no Claude session · asked a separate claude -p"
local NOT_HEARD = "Claude isn't heard through its hooks · asked a separate claude -p"
local SESSION_TITLE = " Claude Code - Inline (Session) "
local HEADLESS_TITLE = " Claude Code - Inline (Headless) "

-- The input as it opens when nothing stands in for it.
local open_input = input.open

-- The extmark's row, and what the lines say.
local function shown(buf)
  local found = vim.api.nvim_buf_get_extmarks(buf, lines.ns, 0, -1, { details = true })
  if #found == 0 then
    return nil
  end
  return found[1][2],
    vim.tbl_map(function(chunks)
      return chunks[1][1]
    end, found[1][4].virt_lines)
end

local function texts(buf)
  local _, items = shown(buf)
  return items
end

describe("inline session mode", function()
  local file, buf, claude
  local pasted, notes, opened, submit_text, restored, started, starts
  local clock, ticks, working, box, box_seen
  local saved = {}

  local function stub(tbl, name, fn)
    table.insert(saved, { tbl, name, tbl[name] })
    tbl[name] = fn
  end

  local function at(ms)
    clock = ms
  end

  -- Ask about lines 2-4, typing `text` into the input.
  local function ask(text, line1, line2, mode)
    submit_text = text
    inline.ask({ line1 = line1 or 2, line2 = line2 or 4, mode = mode or "session" })
  end

  -- What <leader>ai does: no mode is asked for, so `inline.mode` decides.
  local function key(text, line1, line2)
    submit_text = text
    inline.ask({ line1 = line1 or 2, line2 = line2 or 4 })
  end

  local function prompt_of(n)
    return pasted[n or 1][2]
  end

  local function submitted(extra)
    return vim.tbl_extend("force", {
      event = "UserPromptSubmit",
      at = clock,
      prompt = prompt_of(),
      synthetic = false,
    }, extra or {})
  end

  local function turn_ahead()
    session.inject({
      event = "UserPromptSubmit",
      at = clock,
      prompt = "something else",
      synthetic = false,
    })
  end

  local function permission()
    session.inject({
      event = "PermissionRequest",
      at = clock,
      tool_name = "Bash",
      tool_input = { command = "rm -rf build" },
    })
  end

  -- Wait for the next look at the screen.
  local function next_tick()
    local seen = ticks
    assert.is_true(vim.wait(2000, function()
      return ticks > seen
    end))
  end

  local function notes_text()
    return vim.tbl_map(function(note)
      return note[1]
    end, notes)
  end

  before_each(function()
    config.setup({})
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    file = dir .. "/net.lua"
    vim.fn.writefile({ "one", "two", "three", "four", "five" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    buf = vim.api.nvim_get_current_buf()

    session.start_scripted()
    claude = vim.api.nvim_create_buf(false, true)
    state.buf = claude
    state.jobid = vim.fn.jobstart({ "cat" })

    pasted, notes, restored, opened = {}, {}, 0, 0
    submit_text, clock, ticks, working, box = nil, 1000, 0, false, ""
    stub(send, "paste", function(job, text)
      table.insert(pasted, { job, text })
    end)
    started, starts = 0, {}
    -- A headless request is a process; these specs are about sessions.
    stub(process, "start", function(opts)
      started = started + 1
      table.insert(starts, opts)
      return { stop = function() end }
    end)
    stub(input, "open", function(opts)
      opened = opened + 1
      if submit_text then
        opts.on_submit(submit_text)
      end
    end)
    stub(parser, "input_draft", function()
      return box
    end)
    -- Claude has drawn its input box by now, unless a spec says it is starting.
    box_seen = true
    stub(send, "box_seen", function()
      return box_seen
    end)
    stub(parser, "status", function()
      ticks = ticks + 1
      return { working = working }
    end)
    stub(record, "now_ms", function()
      return clock
    end)
    stub(vim, "notify", function(msg, level)
      -- Not the editor's own chatter (an LSP client attaching to the temp file).
      if not msg:find("^Attached to LSP") then
        table.insert(notes, { msg, level })
      end
    end)
    stub(require("floating-claude"), "restore", function()
      restored = restored + 1
    end)
  end)

  after_each(function()
    pcall(inline.clear, buf)
    for i = #saved, 1, -1 do
      local tbl, name, original = unpack(saved[i])
      tbl[name] = original
    end
    saved = {}
    session.stop()
    if state.jobid > 0 then
      vim.fn.jobstop(state.jobid)
    end
    state.buf, state.win, state.jobid = -1, -1, -1
    for _, b in ipairs({ buf, claude }) do
      if vim.api.nvim_buf_is_valid(b) then
        vim.api.nvim_buf_delete(b, { force = true })
      end
    end
    vim.fn.delete(vim.fn.fnamemodify(file, ":h"), "rf")
    config.setup({})
  end)

  describe("refusing", function()
    it("says so, and opens no input, while another request is running", function()
      ask("add a retry")
      assert.equals(1, #pasted)
      notes, opened = {}, 0
      ask("and a timeout")
      assert.same({
        {
          "An inline request is already running · :FloatingClaudeInline clear cancels it",
          vim.log.levels.WARN,
        },
      }, notes)
      assert.equals(0, opened)
      assert.equals(1, #pasted)
    end)

    it("says so when Claude is not running", function()
      state.buf = -1
      ask("add a retry")
      assert.same(
        { { "Claude isn't running · start it with :ClaudeCode", vim.log.levels.WARN } },
        notes
      )
      assert.equals(0, opened)
      assert.equals(0, #pasted)
      assert.is_nil(shown(buf))
    end)

    it("says why when Claude is not heard through its hooks", function()
      config.setup({ hooks = false })
      session.prepare({ "claude" }, "claude")
      ask("add a retry")
      assert.same({
        { "Inline mode needs Claude's hooks: hooks = false in setup()", vim.log.levels.WARN },
      }, notes)
      assert.equals(0, opened)
      assert.equals(0, #pasted)
    end)

    it("asks again at the submit, for the input stayed open while things changed", function()
      local on_submit
      stub(input, "open", function(opts)
        on_submit = opts.on_submit
      end)
      ask(nil)
      state.buf = -1
      on_submit("add a retry")
      assert.same({
        { "Claude isn't running · start it with :ClaudeCode", vim.log.levels.WARN },
      }, notes)
      assert.equals(0, #pasted)
    end)

    it("says why, and sends nothing, when the buffer cannot be written", function()
      vim.cmd("edit " .. vim.fn.fnameescape(vim.fn.tempname() .. "/no/such/dir/x.lua"))
      local unwritable = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(unwritable, 0, -1, false, { "a", "b" })
      ask("add a retry", 1, 2)
      assert.equals(1, #notes)
      assert.is_truthy(notes[1][1]:find("^Inline mode couldn't save "))
      assert.is_truthy(notes[1][1]:find("E212", 1, true))
      assert.equals(vim.log.levels.WARN, notes[1][2])
      assert.equals(0, #pasted)
      assert.is_nil(shown(unwritable))
      assert.is_false(session.inline_active())
      -- Nothing is held: the next request is not told one is running.
      vim.cmd("buffer " .. buf)
      vim.api.nvim_buf_delete(unwritable, { force = true })
      notes = {}
      ask("add a retry")
      assert.equals(1, #pasted)
      assert.same({}, notes)
    end)

    it("says so for a buffer that is not a file", function()
      local scratch = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_set_current_buf(scratch)
      ask("add a retry", 1, 1)
      assert.same({
        { "Inline mode needs a file: this buffer is not one on disk", vim.log.levels.WARN },
      }, notes)
      assert.equals(0, #pasted)
      vim.api.nvim_set_current_buf(buf)
      vim.api.nvim_buf_delete(scratch, { force = true })
    end)

    it("does not look at Claude for a request that will not go to it", function()
      state.buf = -1
      ask("add a retry", 2, 4, "headless")
      assert.same({}, notes)
      assert.same(
        { "▸ add a retry", "thinking… · :FloatingClaudeInline clear cancels" },
        texts(buf)
      )
    end)
  end)

  -- <leader>ai with no session to take the request: it is asked of a `claude -p`
  -- instead (inline.fallback), and the lines say why.
  describe("falling back to headless", function()
    -- Claude is running, but is not heard through its hooks.
    local function unheard()
      config.setup({ hooks = false })
      session.prepare({ "claude" }, "claude")
    end

    local NOT_RUNNING = "Claude isn't running · start it with :ClaudeCode"
    local HOOKS = "Inline mode needs Claude's hooks: hooks = false in setup()"

    it("is on by default", function()
      assert.equals("headless", config.options.inline.fallback)
    end)

    describe("when Claude is not running", function()
      before_each(function()
        state.buf = -1
      end)

      it("asks a claude -p instead, and says why: nothing is pasted", function()
        key("add a retry")
        assert.same({}, notes)
        assert.equals(1, opened)
        assert.equals(1, started)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", THINKING, NO_SESSION }, texts(buf))
        -- A process of its own, with no place in the session's.
        assert.is_false(session.inline_active())
      end)

      it("runs the request exactly as :FloatingClaudeInline headless does", function()
        key("add a retry")
        local fell = starts[1]
        inline.clear(buf)
        notes, starts = {}, {}
        ask("add a retry", 2, 4, "headless")
        assert.equals(1, #starts)
        assert.same(starts[1].cmd, fell.cmd)
        assert.same(starts[1].prompt, fell.prompt)
        assert.same(starts[1].system, fell.system)
        assert.is_truthy(fell.prompt:find("add a retry", 1, true))
        -- And the explicit one has no reason to give.
        assert.same({ "▸ add a retry", THINKING }, texts(buf))
      end)

      it(
        "shows the note after the instruction and Claude's words, where the cap cuts it first",
        function()
          key("what does this return?")
          starts[1].on_delta("ANSWER\nThe body of the response.")
          starts[1].on_done()
          assert.same({
            "▸ what does this return?",
            "Claude: The body of the response.",
            NO_SESSION,
          }, texts(buf))

          config.setup({ inline = { lines = 2 } })
          inline.clear(buf)
          key("what does this return?")
          starts[2].on_delta("ANSWER\nThe body of the response.")
          starts[2].on_done()
          assert.same(
            { "▸ what does this return?", "Claude: The body of the response." },
            texts(buf)
          )
        end
      )

      it("keeps the instruction when only one line is allowed", function()
        config.setup({ inline = { lines = 1 } })
        key("add a retry")
        assert.same({ "▸ add a retry" }, texts(buf))
      end)

      it("keeps a review's keys, with the note last", function()
        key("add a retry")
        starts[1].on_delta("EDIT\nnew line")
        starts[1].on_done()
        assert.same({
          "▸ add a retry",
          "accept <leader>aa · reject <leader>ad",
          NO_SESSION,
        }, texts(buf))
      end)

      it(
        "is used for the one request: the next, with Claude running, goes to the session",
        function()
          key("add a retry")
          starts[1].on_done()
          state.buf = claude
          notes = {}
          key("and a timeout")
          assert.equals(1, #pasted)
          assert.equals(1, started)
          assert.equals("▸ and a timeout", texts(buf)[1])
          assert.is_false(vim.tbl_contains(texts(buf), NO_SESSION))
          assert.is_true(session.inline_active())
        end
      )

      it("does not say so for a request asked for headless", function()
        ask("add a retry", 2, 4, "headless")
        assert.same({ "▸ add a retry", THINKING }, texts(buf))
      end)
    end)

    describe("when Claude is not heard through its hooks", function()
      it("asks a claude -p instead, and says why: nothing is pasted", function()
        unheard()
        key("add a retry")
        assert.same({}, notes)
        assert.equals(1, opened)
        assert.equals(1, started)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", THINKING, NOT_HEARD }, texts(buf))
        assert.is_false(session.inline_active())
      end)

      it("says so when the CLI is too old, the same way", function()
        config.setup({})
        session.prepare({ "claude" }, "claude --settings /tmp/mine.json")
        key("add a retry")
        assert.equals(1, started)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", THINKING, NOT_HEARD }, texts(buf))
      end)
    end)

    -- A headless request is sent the lines, as they are in the buffer, and writes
    -- nothing to disk first: it needs no file, which a session request does.
    describe("in a buffer that is not a file", function()
      local scratch

      before_each(function()
        scratch = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { "alpha", "beta", "gamma" })
        vim.api.nvim_set_current_buf(scratch)
        state.buf = -1
      end)

      after_each(function()
        -- This one may run after the spec's own, which has wiped `buf` by now.
        pcall(inline.clear, scratch)
        if vim.api.nvim_buf_is_valid(scratch) then
          vim.api.nvim_buf_delete(scratch, { force = true })
        end
      end)

      it("asks a claude -p when Claude is not running, which is meant", function()
        key("add a retry", 1, 2)
        assert.same({}, notes)
        assert.equals(1, opened)
        assert.equals(1, started)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", THINKING, NO_SESSION }, texts(scratch))
        assert.is_truthy(starts[1].prompt:find("alpha", 1, true))
        assert.is_truthy(starts[1].prompt:find("beta", 1, true))
        assert.is_false(session.inline_active())
      end)

      it("asks a claude -p when Claude is not heard through its hooks, too", function()
        unheard()
        state.buf = claude
        key("add a retry", 1, 2)
        assert.same({}, notes)
        assert.equals(1, started)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", THINKING, NOT_HEARD }, texts(scratch))
      end)

      it("is still refused with fallback = false: there is no session to ask either", function()
        config.setup({ inline = { fallback = false } })
        key("add a retry", 1, 2)
        assert.same({ { NOT_RUNNING, vim.log.levels.WARN } }, notes)
        assert.equals(0, opened)
        assert.equals(0, started)
        assert.is_nil(shown(scratch))
      end)
    end)

    -- `true` is the plain way to say "headless", and is read as it.
    describe("with fallback = true", function()
      before_each(function()
        config.setup({ inline = { fallback = true } })
      end)

      it('behaves as "headless" when Claude is not running', function()
        state.buf = -1
        key("add a retry")
        assert.same({}, notes)
        assert.equals(1, opened)
        assert.equals(1, started)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", THINKING, NO_SESSION }, texts(buf))
      end)

      it('behaves as "headless" when Claude is not heard through its hooks', function()
        config.setup({ hooks = false, inline = { fallback = true } })
        session.prepare({ "claude" }, "claude")
        key("add a retry")
        assert.same({}, notes)
        assert.equals(1, started)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", THINKING, NOT_HEARD }, texts(buf))
      end)

      it('behaves as "headless" at the submit too', function()
        local on_submit
        stub(input, "open", function(opts)
          on_submit = opts.on_submit
        end)
        key(nil)
        state.buf = -1
        on_submit("add a retry")
        assert.same({}, notes)
        assert.equals(1, started)
        assert.same({ "▸ add a retry", THINKING, NO_SESSION }, texts(buf))
      end)

      it("still refuses a session request asked for by name", function()
        state.buf = -1
        inline.ask({ line1 = 2, line2 = 4, mode = "session" })
        assert.same({ { NOT_RUNNING, vim.log.levels.WARN } }, notes)
        assert.equals(0, started)
        assert.is_nil(shown(buf))
      end)
    end)

    -- Neither "headless", true nor false: it is not guessed at. It is off, and
    -- :checkhealth says so (health_spec).
    for _, value in ipairs({ "heedless", "session", "", 1 }) do
      describe(
        ("with fallback = %s, which is not recognised"):format(vim.inspect(value)),
        function()
          before_each(function()
            config.setup({ inline = { fallback = value } })
          end)

          it("behaves as false when Claude is not running: refused, with the reason", function()
            state.buf = -1
            key("add a retry")
            assert.same({ { NOT_RUNNING, vim.log.levels.WARN } }, notes)
            assert.equals(0, opened)
            assert.equals(0, started)
            assert.equals(0, #pasted)
            assert.is_nil(shown(buf))
          end)

          it("behaves as false when Claude is not heard through its hooks", function()
            config.setup({ hooks = false, inline = { fallback = value } })
            session.prepare({ "claude" }, "claude")
            key("add a retry")
            assert.same({ { HOOKS, vim.log.levels.WARN } }, notes)
            assert.equals(0, opened)
            assert.equals(0, started)
            assert.is_nil(shown(buf))
          end)

          it("behaves as false at the submit too", function()
            local on_submit
            stub(input, "open", function(opts)
              on_submit = opts.on_submit
            end)
            key(nil)
            state.buf = -1
            on_submit("add a retry")
            assert.same({ { NOT_RUNNING, vim.log.levels.WARN } }, notes)
            assert.equals(0, started)
          end)

          it("still sends a request to a session that can take it", function()
            key("add a retry")
            assert.equals(1, #pasted)
            assert.equals(0, started)
          end)
        end
      )
    end

    describe("with fallback = false", function()
      before_each(function()
        config.setup({ inline = { fallback = false } })
      end)

      it("refuses when Claude is not running, as before the option", function()
        state.buf = -1
        key("add a retry")
        assert.same({ { NOT_RUNNING, vim.log.levels.WARN } }, notes)
        assert.equals(0, opened)
        assert.equals(0, started)
        assert.equals(0, #pasted)
        assert.is_nil(shown(buf))
      end)

      it("refuses when Claude is not heard through its hooks, as before the option", function()
        config.setup({ hooks = false, inline = { fallback = false } })
        session.prepare({ "claude" }, "claude")
        key("add a retry")
        assert.same({ { HOOKS, vim.log.levels.WARN } }, notes)
        assert.equals(0, opened)
        assert.equals(0, started)
        assert.is_nil(shown(buf))
      end)

      it("refuses at the submit too", function()
        local on_submit
        stub(input, "open", function(opts)
          on_submit = opts.on_submit
        end)
        key(nil)
        state.buf = -1
        on_submit("add a retry")
        assert.same({ { NOT_RUNNING, vim.log.levels.WARN } }, notes)
        assert.equals(0, started)
        assert.equals(0, #pasted)
      end)
    end)

    describe("when session mode was asked for", function()
      it("still refuses when Claude is not running", function()
        assert.equals("headless", config.options.inline.fallback)
        state.buf = -1
        inline.ask({ line1 = 2, line2 = 4, mode = "session" })
        assert.same({ { NOT_RUNNING, vim.log.levels.WARN } }, notes)
        assert.equals(0, opened)
        assert.equals(0, started)
        assert.is_nil(shown(buf))
      end)

      it("still refuses when Claude is not heard through its hooks", function()
        unheard()
        inline.ask({ line1 = 2, line2 = 4, mode = "session" })
        assert.same({ { HOOKS, vim.log.levels.WARN } }, notes)
        assert.equals(0, opened)
        assert.equals(0, started)
        assert.is_nil(shown(buf))
      end)

      it("refuses at the submit too, whatever the option says", function()
        local on_submit
        stub(input, "open", function(opts)
          on_submit = opts.on_submit
        end)
        inline.ask({ line1 = 2, line2 = 4, mode = "session" })
        state.buf = -1
        on_submit("add a retry")
        assert.same({ { NOT_RUNNING, vim.log.levels.WARN } }, notes)
        assert.equals(0, started)
        assert.equals(0, #pasted)
      end)
    end)

    describe("at the submit, which asks again", function()
      local on_submit

      before_each(function()
        stub(input, "open", function(opts)
          opened = opened + 1
          on_submit = opts.on_submit
        end)
      end)

      it("falls back when Claude went away while the input was open", function()
        key(nil)
        assert.equals(1, opened)
        state.buf = -1
        on_submit("add a retry")
        assert.same({}, notes)
        assert.equals(1, started)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", THINKING, NO_SESSION }, texts(buf))
      end)

      it("falls back when it stopped being heard while the input was open", function()
        key(nil)
        unheard()
        on_submit("add a retry")
        assert.same({}, notes)
        assert.equals(1, started)
        assert.same({ "▸ add a retry", THINKING, NOT_HEARD }, texts(buf))
      end)

      it("goes to the session when Claude came back while the input was open", function()
        state.buf = -1
        key(nil)
        assert.equals(1, opened)
        state.buf = claude
        on_submit("add a retry")
        assert.same({}, notes)
        assert.equals(0, started)
        assert.equals(1, #pasted)
        assert.is_true(session.inline_active())
      end)
    end)

    describe("the other refusals", function()
      it("still refuse while a session request is running", function()
        key("add a retry")
        assert.equals(1, #pasted)
        state.buf = -1
        notes, opened = {}, 0
        key("and a timeout")
        assert.same({
          {
            "An inline request is already running · :FloatingClaudeInline clear cancels it",
            vim.log.levels.WARN,
          },
        }, notes)
        assert.equals(0, opened)
        assert.equals(0, started)
      end)

      it("still refuse while a fallback request is running", function()
        state.buf = -1
        key("add a retry")
        assert.equals(1, started)
        notes, opened = {}, 0
        key("and a timeout")
        assert.same({
          {
            "An inline request is already running · :FloatingClaudeInline clear cancels it",
            vim.log.levels.WARN,
          },
        }, notes)
        assert.equals(0, opened)
        assert.equals(1, started)
        assert.same({ "▸ add a retry", THINKING, NO_SESSION }, texts(buf))
      end)

      it("still refuse at the submit when a request began while the input was open", function()
        local submits = {}
        stub(input, "open", function(opts)
          table.insert(submits, opts.on_submit)
        end)
        state.buf = -1
        key(nil)
        inline.ask({ line1 = 2, line2 = 4, mode = "headless" })
        submits[2]("add a retry")
        assert.equals(1, started)
        notes = {}
        submits[1]("and a timeout")
        assert.same({
          {
            "An inline request is already running · :FloatingClaudeInline clear cancels it",
            vim.log.levels.WARN,
          },
        }, notes)
        assert.equals(1, started)
      end)

      it("still say a buffer that is not a file is no place for a request to Claude", function()
        local scratch = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_set_current_buf(scratch)
        key("add a retry", 1, 1)
        assert.same({
          { "Inline mode needs a file: this buffer is not one on disk", vim.log.levels.WARN },
        }, notes)
        assert.equals(0, #pasted)
        assert.equals(0, started)
        vim.api.nvim_set_current_buf(buf)
        vim.api.nvim_buf_delete(scratch, { force = true })
      end)

      it("still drop a request over a draft in Claude's box, not hand it to a claude -p", function()
        stub(send, "typed", function()
          return true
        end)
        box = "half a thought"
        key("add a retry")
        assert.equals(0, #pasted)
        assert.equals(0, started)
        assert.same({ "▸ add a retry", DRAFT }, texts(buf))
      end)

      it("still drop a request while Claude is asking you something", function()
        permission()
        key("add a retry")
        assert.equals(0, #pasted)
        assert.equals(0, started)
        assert.same({ "▸ add a retry", ASKING }, texts(buf))
      end)
    end)
  end)

  -- The title on the input names where a request typed now would go: the
  -- mode it asked for, unless the fallback sends it to a `claude -p`.
  describe("the title on the input", function()
    local on_submit

    local function floats()
      return vim.tbl_filter(function(win)
        return vim.api.nvim_win_get_config(win).relative ~= ""
      end, vim.api.nvim_list_wins())
    end

    -- The title of the one input that is open.
    local function title()
      local wins = floats()
      assert.equals(1, #wins, "the input is not open")
      local chunks = vim.api.nvim_win_get_config(wins[1]).title
      return chunks and chunks[1][1]
    end

    -- A change to the text, which is when the input looks again.
    local function typing()
      vim.api.nvim_exec_autocmds("TextChangedI", { buffer = vim.api.nvim_win_get_buf(floats()[1]) })
    end

    before_each(function()
      -- Not the stub: the real input, which wears the title.
      stub(input, "open", function(opts)
        opened = opened + 1
        on_submit = opts.on_submit
        return open_input(opts)
      end)
      on_submit = nil
    end)

    after_each(function()
      vim.cmd("stopinsert")
      for _, win in ipairs(floats()) do
        pcall(vim.api.nvim_win_close, win, true)
      end
    end)

    it("says Session, by default, with a session to take the request", function()
      key(nil)
      assert.equals(1, opened)
      assert.equals(SESSION_TITLE, title())
    end)

    it("says Headless with inline.mode = headless", function()
      config.setup({ inline = { mode = "headless" } })
      key(nil)
      assert.equals(HEADLESS_TITLE, title())
    end)

    it("says Session for a request asked for the session, whatever inline.mode says", function()
      config.setup({ inline = { mode = "headless" } })
      ask(nil, 2, 4, "session")
      assert.equals(SESSION_TITLE, title())
    end)

    it("says Headless for a request asked for headless, whatever inline.mode says", function()
      ask(nil, 2, 4, "headless")
      assert.equals(HEADLESS_TITLE, title())
    end)

    it("says Headless when Claude is not running and the fallback is on", function()
      state.buf = -1
      key(nil)
      assert.equals(HEADLESS_TITLE, title())
    end)

    it(
      "says Headless when Claude is not heard through its hooks, and the fallback is on",
      function()
        config.setup({ hooks = false })
        session.prepare({ "claude" }, "claude")
        key(nil)
        assert.equals(HEADLESS_TITLE, title())
      end
    )

    it("says Headless for a fallback written as true, too", function()
      config.setup({ inline = { fallback = true } })
      state.buf = -1
      key(nil)
      assert.equals(HEADLESS_TITLE, title())
    end)

    it("is in the style of the float's: spaces either side, centred", function()
      key(nil)
      local cfg = vim.api.nvim_win_get_config(floats()[1])
      assert.equals(config.options.float.title_pos, cfg.title_pos)
      assert.is_true(cfg.title[1][1]:find("^ .* $") ~= nil)
      assert.is_true(config.options.float.title:find("^ .* $") ~= nil)
    end)

    describe("while the input is open", function()
      it("follows Claude going away, and coming back", function()
        key(nil)
        assert.equals(SESSION_TITLE, title())
        state.buf = -1
        typing()
        assert.equals(HEADLESS_TITLE, title())
        state.buf = claude
        typing()
        assert.equals(SESSION_TITLE, title())
      end)

      it("follows Claude no longer being heard through its hooks", function()
        key(nil)
        config.setup({ hooks = false })
        session.prepare({ "claude" }, "claude")
        typing()
        assert.equals(HEADLESS_TITLE, title())
      end)

      it("follows Claude starting, when there was none", function()
        state.buf = -1
        key(nil)
        assert.equals(HEADLESS_TITLE, title())
        state.buf = claude
        typing()
        assert.equals(SESSION_TITLE, title())
      end)

      it("follows what you type, with the route changing in between", function()
        key(nil)
        vim.api.nvim_feedkeys(vim.keycode(":<CR>add a retry"), "x", false)
        state.buf = -1
        typing()
        assert.equals(HEADLESS_TITLE, title())
        assert.same({ "add a retry" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
      end)

      it("keeps the mode asked for when it is the session, by name, that has gone", function()
        ask(nil, 2, 4, "session")
        state.buf = -1
        typing()
        -- It is refused at the submit, saying why: the title is not a promise it
        -- would go anywhere else.
        assert.equals(SESSION_TITLE, title())
        on_submit("add a retry")
        assert.same(
          { { "Claude isn't running · start it with :ClaudeCode", vim.log.levels.WARN } },
          notes
        )
        assert.equals(0, started)
      end)

      it("keeps what was asked for with the fallback off, too", function()
        config.setup({ inline = { fallback = false } })
        key(nil)
        state.buf = -1
        typing()
        assert.equals(SESSION_TITLE, title())
      end)

      it("goes with the route at the submit: the title was not a promise either", function()
        key(nil)
        assert.equals(SESSION_TITLE, title())
        state.buf = -1
        on_submit("add a retry")
        assert.equals(1, started)
        assert.equals(0, #pasted)
      end)
    end)
  end)

  describe("sending", function()
    it("sends at once to an idle session: one paste of the mention and the instruction", function()
      ask("add a retry")
      assert.same({
        {
          state.jobid,
          "@" .. vim.fn.fnamemodify(file, ":.") .. "#L2-4 " .. request.FRAME .. "add a retry",
        },
      }, pasted)
      assert.same({}, notes)
    end)

    describe("the path in the mention", function()
      -- `elsewhere` is made here: a directory the runner has, unlike
      -- stdpath("cache"), which a fresh CI machine does not.
      local dir, elsewhere

      before_each(function()
        dir = vim.fn.fnamemodify(file, ":h")
        elsewhere = vim.fn.tempname()
        vim.fn.mkdir(elsewhere, "p")
      end)

      after_each(function()
        state.cwd = nil
        vim.cmd("silent! lcd " .. vim.fn.fnameescape(vim.fn.getcwd(-1, -1)))
      end)

      it("is relative to the directory Claude was started in", function()
        state.cwd = dir
        ask("add a retry")
        assert.equals("@net.lua#L2-4 " .. request.FRAME .. "add a retry", prompt_of())
      end)

      it("is so whatever :lcd has made Neovim's", function()
        state.cwd = dir
        vim.cmd("lcd " .. vim.fn.fnameescape(elsewhere))
        ask("add a retry")
        assert.equals("@net.lua#L2-4 " .. request.FRAME .. "add a retry", prompt_of())
      end)

      it("is the full path when the file is outside Claude's directory", function()
        state.cwd = elsewhere
        vim.cmd("lcd " .. vim.fn.fnameescape(dir))
        ask("add a retry")
        assert.equals("@" .. file .. "#L2-4 " .. request.FRAME .. "add a retry", prompt_of())
      end)
    end)

    it("writes the buffer first, for Claude reads the file", function()
      vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "TWO" })
      assert.is_true(vim.bo[buf].modified)
      ask("add a retry")
      assert.is_false(vim.bo[buf].modified)
      assert.same({ "one", "TWO", "three", "four", "five" }, vim.fn.readfile(file))
      assert.equals(1, #pasted)
    end)

    it("asks about the lines where saving has left them: a formatter may move them", function()
      vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "TWO" })
      local group = vim.api.nvim_create_augroup("SpecFormatOnSave", { clear = true })
      vim.api.nvim_create_autocmd("BufWritePre", {
        group = group,
        buffer = buf,
        callback = function()
          vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "-- a header the formatter adds" })
        end,
      })
      ask("add a retry")
      vim.api.nvim_del_augroup_by_id(group)
      assert.equals("#L3-5 " .. request.FRAME .. "add a retry", prompt_of():match("#.*$"))
      local row, items = shown(buf)
      assert.equals(2, row)
      assert.same({ "▸ add a retry" }, items)
      assert.same({ 2, 4 }, { lines.range(buf) })
    end)

    it("shows the instruction above the range, from the first row of it", function()
      ask("add a retry")
      local row, items = shown(buf)
      assert.equals(1, row)
      assert.same({ "▸ add a retry" }, items)
      assert.same({ 1, 3 }, { lines.range(buf) })
    end)

    it("takes the place for the request, and keeps the float from coming back for it", function()
      assert.is_false(session.inline_active())
      ask("add a retry")
      assert.is_true(session.inline_active())
    end)

    describe("with when_busy = send", function()
      before_each(function()
        config.setup({ inline = { when_busy = "send" } })
      end)

      it("sends to a working session at once, the box empty", function()
        turn_ahead()
        ask("add a retry")
        assert.equals(1, #pasted)
        assert.same({ "▸ add a retry" }, texts(buf))
        assert.is_true(session.inline_active())
      end)

      it("sends over Claude's suggestion, which nobody typed", function()
        turn_ahead()
        box = "In three words, what is Neovim?"
        ask("add a retry")
        assert.equals(1, #pasted)
      end)

      it("still does not send over a draft you typed, busy or not", function()
        stub(send, "typed", function()
          return true
        end)
        box = "half a thought"
        turn_ahead()
        ask("add a retry")
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", DRAFT }, texts(buf))
        assert.is_false(session.inline_active())
      end)

      it("does not send when the box cannot be read: that is not known to be empty", function()
        turn_ahead()
        box = nil
        ask("add a retry")
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", DRAFT }, texts(buf))
      end)

      it("still does not answer a question Claude is asking", function()
        permission()
        ask("add a retry")
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", ASKING }, texts(buf))
        assert.is_false(session.inline_active())
      end)
    end)

    describe("with something in Claude's input box", function()
      local typed_flag, typed_when, cleared

      before_each(function()
        typed_flag, typed_when, cleared = false, nil, {}
        stub(send, "typed", function()
          return typed_flag
        end)
        stub(send, "typed_at", function()
          return typed_when
        end)
        stub(send, "note_box", function(draft)
          table.insert(cleared, draft)
        end)
      end)

      it("drops the request, and sends nothing, when it is a draft you typed", function()
        box, typed_flag, typed_when = "half a thought", true, clock - 5000
        ask("add a retry")
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", DRAFT }, texts(buf))
        assert.same({}, notes)
        assert.is_false(session.inline_active())
      end)

      it("lets go of the place when it drops one, so the next request is not refused", function()
        box, typed_flag, typed_when = "half a thought", true, clock - 5000
        ask("add a retry")
        box, typed_flag, typed_when = "", false, nil
        ask("add a retry again")
        assert.same({}, notes)
        assert.equals(1, #pasted)
      end)

      it("drops it when the box cannot be read: that is not known to be empty", function()
        box = nil
        ask("add a retry")
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", DRAFT }, texts(buf))
      end)

      it("sends over Claude's suggested prompt, which nobody typed", function()
        box = "In three words, what is Neovim?"
        ask("add a retry")
        assert.equals(1, #pasted)
        assert.same({ box }, cleared)
      end)

      it("forgets what was typed once the box has been empty a while", function()
        box, typed_flag, typed_when = "", true, clock - 600
        ask("add a retry")
        assert.same({ "" }, cleared)
        assert.equals(1, #pasted)
      end)

      it("does not believe an empty box a moment after a key, nor forget the key", function()
        box, typed_flag, typed_when = "", true, clock - 100
        ask("add a retry")
        assert.same({}, cleared)
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", DRAFT }, texts(buf))
      end)
    end)

    -- A stray key after a turn -- an arrow, Ctrl-C -- leaves Claude's
    -- suggestion where it was: that is no draft, and must not stop a request.
    describe("after a key typed into Claude's terminal", function()
      before_each(function()
        send.watch_typing(claude)
      end)

      after_each(function()
        send.unwatch_typing()
      end)

      -- A key typed into Claude, with the box holding `before` as it goes in
      -- and `after` once it has. A paste is the one way a spec can type there,
      -- and it reads the box the way a key does.
      local function key(before, after)
        box = before
        vim.api.nvim_set_current_buf(claude)
        vim.paste({ "k" }, -1)
        vim.api.nvim_set_current_buf(buf)
        box = after
        assert.is_true(send.typed())
      end

      it("sends when the key left Claude's suggestion as it was", function()
        key("Run the suite", "Run the suite")
        at(clock + 1000)
        ask("add a retry")
        assert.equals(1, #pasted)
        assert.is_false(send.typed())
      end)

      it("drops it when the key brought back an earlier prompt", function()
        key("Run the suite", "an earlier prompt")
        at(clock + 1000)
        ask("add a retry")
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", DRAFT }, texts(buf))
      end)

      it("drops it when you typed text", function()
        key("Run the suite", "Run the suite, then the linter")
        at(clock + 1000)
        ask("add a retry")
        assert.equals(0, #pasted)
      end)

      it("does not believe the box a moment after the key, nor forget the key", function()
        key("Run the suite", "Run the suite")
        at(clock + 100)
        ask("add a retry")
        assert.equals(0, #pasted)
        assert.is_true(send.typed())
      end)
    end)

    describe("when Claude is asking you something", function()
      it("drops the request with the question's line, and sends nothing", function()
        permission()
        ask("add a retry")
        assert.equals(0, #pasted)
        assert.same({ "▸ add a retry", ASKING }, texts(buf))
        assert.is_false(session.inline_active())
      end)

      it("does the same with the box empty or full", function()
        permission()
        box = "half a thought"
        ask("add a retry")
        assert.same({ "▸ add a retry", ASKING }, texts(buf))
      end)
    end)
  end)

  -- Asked the moment Claude starts, before it has drawn its input box: there is
  -- nothing to paste into yet, and nothing typed either.
  describe("waiting for Claude to start", function()
    before_each(function()
      box, box_seen = nil, false
    end)

    -- The box comes up, as the next look at the screen finds it.
    local function box_drawn(text)
      box, box_seen = text or "", true
    end

    it("holds the request, saying so, and sends it once the box is drawn", function()
      ask("add a retry")
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", STARTING }, texts(buf))
      assert.same({}, notes)
      assert.is_true(session.inline_active())
      next_tick()
      assert.equals(0, #pasted)
      box_drawn('Try "write a test for parser_spec.lua"')
      next_tick()
      assert.equals(1, #pasted)
      assert.equals(
        "@" .. vim.fn.fnamemodify(file, ":.") .. "#L2-4 " .. request.FRAME .. "add a retry",
        prompt_of()
      )
      assert.same({ "▸ add a retry" }, texts(buf))
    end)

    it("holds it with when_busy = send too", function()
      config.setup({ inline = { when_busy = "send" } })
      ask("add a retry")
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", STARTING }, texts(buf))
      box_drawn()
      assert.is_true(vim.wait(2000, function()
        return #pasted == 1
      end))
    end)

    it("waits for Claude to finish instead, if the box comes up with Claude at work", function()
      ask("add a retry")
      working = true
      box_drawn()
      next_tick()
      next_tick()
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", WAITING }, texts(buf))
      working = false
      next_tick()
      next_tick()
      assert.equals(1, #pasted)
    end)

    it("is dropped, with the draft's line, if you typed one before the box came up", function()
      stub(send, "typed", function()
        return true
      end)
      ask("add a retry")
      box_drawn("half a thought")
      next_tick()
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", DRAFT }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("ends as failed if Claude exits before it is up", function()
      ask("add a retry")
      vim.api.nvim_buf_delete(claude, { force = true })
      -- The tick finds Claude gone before it looks at the screen.
      assert.is_true(vim.wait(2000, function()
        return not session.inline_active()
      end))
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", EXITED }, texts(buf))
      assert.is_false(session.inline_active())
    end)
  end)

  describe("waiting for Claude to finish", function()
    it("holds a request while Claude works, and sends it after the Stop", function()
      turn_ahead()
      ask("add a retry")
      assert.equals(0, #pasted)
      assert.same(
        { "▸ add a retry", "waiting for Claude to finish · :FloatingClaudeInline clear cancels" },
        texts(buf)
      )
      assert.is_true(session.inline_active())

      session.inject({ event = "PreToolUse", at = clock, tool_name = "Read", tool_input = {} })
      session.inject({ event = "MessageDisplay", at = clock, delta = "Looking." })
      assert.equals(0, #pasted)

      session.inject({ event = "Stop", at = clock, message = "Done ahead." })
      assert.equals(1, #pasted)
      assert.equals(
        "@" .. vim.fn.fnamemodify(file, ":.") .. "#L2-4 " .. request.FRAME .. "add a retry",
        prompt_of()
      )
      assert.same({ "▸ add a retry" }, texts(buf))
      assert.is_true(session.inline_active())
    end)

    it("is followed on from there: the turn is its own once its prompt is submitted", function()
      turn_ahead()
      ask("add a retry")
      session.inject({ event = "Stop", at = clock, message = "Done ahead." })
      session.inject(submitted())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      assert.same({ "▸ add a retry", "Claude: Added a retry." }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("is dropped, with the draft's line, if you have typed one by then", function()
      local typed_flag = false
      stub(send, "typed", function()
        return typed_flag
      end)
      turn_ahead()
      ask("add a retry")
      box, typed_flag = "half a thought", true
      session.inject({ event = "Stop", at = clock, message = "Done ahead." })
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", DRAFT }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("goes on waiting while Claude asks you something mid-turn", function()
      turn_ahead()
      ask("add a retry")
      permission()
      assert.equals(0, #pasted)
      assert.same(
        { "▸ add a retry", "waiting for Claude to finish · :FloatingClaudeInline clear cancels" },
        texts(buf)
      )
      session.inject({ event = "PostToolUse", at = clock, tool_name = "Bash", tool_input = {} })
      session.inject({ event = "Stop", at = clock, message = "Done ahead." })
      assert.equals(1, #pasted)
    end)

    it("is dropped when the turn ahead fails, which leaves Claude asking you", function()
      turn_ahead()
      ask("add a retry")
      session.inject({ event = "StopFailure", at = clock, error = "rate_limit" })
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", ASKING }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("ends as failed when Claude's session ends first", function()
      turn_ahead()
      ask("add a retry")
      session.inject({ event = "SessionEnd", at = clock })
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", EXITED }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("sends when the turn ahead settles without a record: an Esc the safety net found", function()
      turn_ahead()
      ask("add a retry")
      session.state().phase = "idle"
      assert.is_true(vim.wait(2000, function()
        return #pasted == 1
      end))
    end)

    it("is let go of by clear, which also takes the lines down", function()
      turn_ahead()
      ask("add a retry")
      inline.clear(buf)
      assert.is_nil(shown(buf))
      assert.is_false(session.inline_active())
      session.inject({ event = "Stop", at = clock, message = "Done ahead." })
      assert.equals(0, #pasted)
      notes = {}
      ask("add a retry again")
      assert.same({}, notes)
    end)
  end)

  describe("when the screen and the session disagree about Claude working", function()
    it("waits when the status line is live though the session says idle", function()
      -- The corner opening can reset the session to idle a moment after a prompt.
      working = true
      ask("add a retry")
      assert.equals(0, #pasted)
      assert.same(
        { "▸ add a retry", "waiting for Claude to finish · :FloatingClaudeInline clear cancels" },
        texts(buf)
      )
      assert.is_true(session.inline_active())
    end)

    it("sends once the status line is gone, with no record to say so", function()
      working = true
      ask("add a retry")
      assert.equals(0, #pasted)
      working = false
      assert.is_true(vim.wait(2000, function()
        return #pasted == 1
      end))
      assert.same({ "▸ add a retry" }, texts(buf))
    end)

    it("goes on waiting past a Stop while the status line is still drawn", function()
      turn_ahead()
      working = true
      ask("add a retry")
      session.inject({ event = "Stop", at = clock, message = "Done ahead." })
      assert.equals(0, #pasted)
      assert.same(
        { "▸ add a retry", "waiting for Claude to finish · :FloatingClaudeInline clear cancels" },
        texts(buf)
      )
      working = false
      assert.is_true(vim.wait(2000, function()
        return #pasted == 1
      end))
    end)

    it("does not look at the screen for when_busy = send", function()
      config.setup({ inline = { when_busy = "send" } })
      working = true
      ask("add a retry")
      assert.equals(1, #pasted)
    end)

    it("still asks about a draft after waiting out the status line", function()
      local typed_flag = true
      stub(send, "typed", function()
        return typed_flag
      end)
      working = true
      box = "half a thought"
      ask("add a retry")
      assert.equals(0, #pasted)
      assert.same({ "▸ add a retry", DRAFT }, texts(buf))
    end)
  end)

  describe("when Claude exits", function()
    local function exits()
      inline.claude_exited()
    end

    it("ends a waiting request as failed, says so, and lets go", function()
      turn_ahead()
      ask("add a retry")
      exits()
      assert.same({ "▸ add a retry", EXITED }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("ends a request that was sent, or is running, the same way", function()
      ask("add a retry")
      exits()
      assert.same({ "▸ add a retry", EXITED }, texts(buf))
      assert.is_false(session.inline_active())

      notes = {}
      ask("add a retry again")
      assert.same({}, notes)
      session.inject(submitted({ prompt = prompt_of(2) }))
      session.inject({
        event = "PreToolUse",
        at = clock,
        tool_name = "Read",
        tool_input = { file_path = "/x/net.lua" },
      })
      exits()
      assert.same({ "▸ add a retry again", EXITED }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("keeps what Claude had said, after the note", function()
      ask("add a retry")
      session.inject(submitted())
      session.inject({ event = "MessageDisplay", at = clock, delta = "Trying." })
      exits()
      assert.same({ "▸ add a retry", EXITED, "Claude: Trying." }, texts(buf))
    end)

    it("takes everything the request set back, and stops looking", function()
      ask("add a retry")
      exits()
      assert.is_false(session.inline_active())
      local seen = ticks
      vim.wait(600)
      assert.equals(seen, ticks)
      session.inject({ event = "Stop", at = clock, message = "Late." })
      assert.same({ "▸ add a retry", EXITED }, texts(buf))
    end)

    it("lets the next request go", function()
      ask("add a retry")
      exits()
      notes = {}
      ask("add a retry again")
      assert.same({}, notes)
      assert.equals(2, #pasted)
    end)

    it("keeps <CR> on the lines, which still open Claude", function()
      ask("add a retry")
      exits()
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
      assert.equals(1, restored)
    end)

    it("is nothing to a Claude with no request in flight", function()
      assert.has_no.errors(exits)
      ask("add a retry")
      session.inject(submitted())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      exits()
      assert.same({ "▸ add a retry", "Claude: Added a retry." }, texts(buf))
    end)
  end)

  describe("a turn", function()
    it("shows the instruction and then what Claude says, once the turn is over", function()
      ask("add a retry")
      session.inject(submitted())
      assert.same({ "▸ add a retry" }, texts(buf))
      session.inject({
        event = "PreToolUse",
        at = clock,
        tool_name = "Read",
        tool_input = { file_path = "/x/net.lua" },
      })
      assert.same({ "▸ add a retry", "Read net.lua" }, texts(buf))
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      assert.same({ "▸ add a retry", "Claude: Added a retry." }, texts(buf))
    end)

    it("lets go of the place when it ends, and the lines stay", function()
      ask("add a retry")
      session.inject(submitted())
      assert.is_true(session.inline_active())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      assert.is_false(session.inline_active())
      assert.same({ "▸ add a retry", "Claude: Added a retry." }, texts(buf))
      notes = {}
      ask("and a timeout")
      assert.same({}, notes)
      assert.equals(2, #pasted)
    end)

    it("shows Claude's question in full view, and not as a request to type", function()
      ask("add a retry")
      session.inject(submitted())
      permission()
      local _, items = shown(buf)
      assert.same({ "▸ add a retry", ASKING }, items)
    end)

    it("keeps the lines where edits moved them, and draws on from there", function()
      ask("add a retry")
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "a new first line" })
      session.inject(submitted())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      local row, items = shown(buf)
      -- Above the range's first row, which the new line moved down.
      assert.equals(2, row)
      assert.same({ "▸ add a retry", "Claude: Added a retry." }, items)
    end)

    it("does not mind the buffer being wiped under it", function()
      ask("add a retry")
      session.inject(submitted())
      vim.api.nvim_buf_delete(buf, { force = true })
      assert.has_no.errors(function()
        session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      end)
      assert.is_false(session.inline_active())
    end)

    it("is not touched by the turns after its own", function()
      ask("add a retry")
      session.inject(submitted())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      turn_ahead()
      session.inject({ event = "MessageDisplay", at = clock, delta = "Something else." })
      assert.same({ "▸ add a retry", "Claude: Added a retry." }, texts(buf))
    end)

    it("ends as failed, saying so, when the session ends", function()
      ask("add a retry")
      session.inject(submitted())
      session.inject({ event = "SessionEnd", at = clock })
      assert.same({ "▸ add a retry", EXITED }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("is let go of by clear, though Claude goes on", function()
      ask("add a retry")
      session.inject(submitted())
      inline.clear(buf)
      assert.is_nil(shown(buf))
      assert.is_false(session.inline_active())
      assert.has_no.errors(function()
        session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      end)
      assert.is_nil(shown(buf))
    end)

    it("is not let go of by clearing another buffer's lines", function()
      ask("add a retry")
      local other = vim.api.nvim_create_buf(false, true)
      inline.clear(other)
      vim.api.nvim_buf_delete(other, { force = true })
      assert.is_true(session.inline_active())
    end)
  end)

  -- With edits allowed without asking (auto, acceptEdits), Claude writes the
  -- file on disk and no diff ever opens: the buffer is brought up to date from
  -- the PostToolUse that says so.
  describe("a file Claude writes during the turn", function()
    local reload = require("floating-claude.inline.reload")
    local ON_DISK =
      "the file changed on disk · :e! loads Claude's edit, dropping your unsaved changes"

    -- Each write a second later than the last, so none looks like the one
    -- before it to :checktime, even at the same size.
    local writes = 0
    local function claude_writes(path, content)
      vim.fn.writefile(content, path)
      writes = writes + 1
      local later = os.time() + 5 + writes * 2
      vim.uv.fs_utime(path, later, later)
    end

    -- Wide enough for the note, which the lines would otherwise cut.
    local columns
    before_each(function()
      columns = vim.o.columns
      vim.o.columns = 120
    end)
    after_each(function()
      vim.o.columns = columns
    end)

    local function wrote(path, tool, input)
      session.inject({
        event = "PostToolUse",
        at = clock,
        tool_name = tool or "Edit",
        tool_input = input or { file_path = path },
      })
    end

    local function content(b)
      return vim.api.nvim_buf_get_lines(b or buf, 0, -1, false)
    end

    local function flashed(b)
      return #vim.api.nvim_buf_get_extmarks(b or buf, reload.ns, 0, -1, {})
    end

    it("is loaded into its buffer at once, the change flashed, the lines above it", function()
      ask("add a comment above these lines")
      session.inject(submitted())
      claude_writes(file, { "one", "-- a comment", "two", "three", "four", "five" })
      wrote(file)
      assert.same({ "one", "-- a comment", "two", "three", "four", "five" }, content())
      assert.is_false(vim.bo[buf].modified)
      assert.equals(1, flashed())
      -- The comment joined the range, and the lines hang above it.
      assert.same({ 1, 4 }, { lines.range(buf) })
      assert.equals(1, (shown(buf)))
      session.inject({ event = "Stop", at = clock, message = "Added a comment." })
      assert.same({ "▸ add a comment above these lines", "Claude: Added a comment." }, texts(buf))
    end)

    it("is loaded for a Write or a MultiEdit too, by a path relative to Claude's cwd", function()
      state.cwd = vim.fn.fnamemodify(file, ":h")
      ask("rewrite it")
      session.inject(submitted())
      claude_writes(file, { "ONE", "two", "three", "four", "five" })
      wrote(nil, "Write", { file_path = "net.lua", content = "ONE…" })
      assert.same({ "ONE", "two", "three", "four", "five" }, content())
      claude_writes(file, { "ONE", "TWO", "three", "four", "five" })
      wrote(file, "MultiEdit")
      assert.same({ "ONE", "TWO", "three", "four", "five" }, content())
      state.cwd = nil
    end)

    it("is loaded into another buffer Claude writes, which has no lines", function()
      local other_file = vim.fn.fnamemodify(file, ":h") .. "/util.lua"
      vim.fn.writefile({ "a" }, other_file)
      vim.cmd("badd " .. vim.fn.fnameescape(other_file))
      local other = vim.fn.bufnr(other_file)
      vim.fn.bufload(other)
      ask("move the helper out")
      session.inject(submitted())
      claude_writes(other_file, { "a", "b" })
      wrote(other_file)
      assert.same({ "a", "b" }, content(other))
      assert.equals(1, flashed(other))
      assert.same({}, vim.api.nvim_buf_get_extmarks(other, lines.ns, 0, -1, {}))
      vim.api.nvim_buf_delete(other, { force = true })
    end)

    it("is left alone in a buffer you changed since, and the lines say so", function()
      ask("add a comment")
      session.inject(submitted())
      vim.api.nvim_buf_set_lines(buf, 4, 5, false, { "FIVE" })
      claude_writes(file, { "one", "-- a comment", "two", "three", "four", "five" })
      wrote(file)
      assert.same({ "one", "two", "three", "four", "FIVE" }, content())
      assert.equals(0, flashed())
      assert.same({ "▸ add a comment", ON_DISK }, texts(buf))
      session.inject({ event = "Stop", at = clock, message = "Added a comment." })
      assert.same({ "▸ add a comment", ON_DISK, "Claude: Added a comment." }, texts(buf))
    end)

    it("names another file you changed, said once however often it is written", function()
      local other_file = vim.fn.fnamemodify(file, ":h") .. "/util.lua"
      vim.fn.writefile({ "a" }, other_file)
      vim.cmd("badd " .. vim.fn.fnameescape(other_file))
      local other = vim.fn.bufnr(other_file)
      vim.fn.bufload(other)
      vim.api.nvim_buf_set_lines(other, 0, 1, false, { "A" })
      ask("move the helper out")
      session.inject(submitted())
      claude_writes(other_file, { "a", "b" })
      wrote(other_file)
      wrote(other_file)
      assert.same({
        "▸ move the helper out",
        "util.lua changed on disk · :e! loads Claude's edit, dropping your unsaved changes",
      }, texts(buf))
      vim.api.nvim_buf_delete(other, { force = true })
    end)

    it("is nothing before the turn is the request's, or for a tool that writes nothing", function()
      ask("add a comment")
      claude_writes(file, { "one", "-- a comment", "two", "three", "four", "five" })
      -- Sent, not yet taken: the turn ahead's write is not this request's.
      wrote(file)
      assert.same({ "one", "two", "three", "four", "five" }, content())
      session.inject(submitted())
      wrote(file, "Read")
      assert.same({ "one", "two", "three", "four", "five" }, content())
      assert.equals(0, flashed())
    end)

    it("still takes the record in when the reload throws, and says so", function()
      stub(reload, "reload", function()
        error("boom")
      end)
      ask("add a comment")
      session.inject(submitted())
      permission()
      assert.same({ "▸ add a comment", ASKING }, texts(buf))
      wrote(file)
      -- The PostToolUse still ended the question, as request.on_record says.
      assert.same({ "▸ add a comment" }, texts(buf))
      assert.equals(1, #notes)
      assert.is_truthy(notes[1][1]:find("boom", 1, true))
      assert.equals(vim.log.levels.WARN, notes[1][2])
    end)

    it("is nothing for a file with no buffer", function()
      ask("add a comment")
      session.inject(submitted())
      assert.has_no.errors(function()
        wrote(vim.fn.fnamemodify(file, ":h") .. "/nowhere.lua")
      end)
      assert.same({}, notes)
    end)

    it("is not taken for a change of yours once the turn is over", function()
      config.setup({ inline = { linger_ms = false } })
      ask("add a comment")
      session.inject(submitted())
      claude_writes(file, { "one", "-- a comment", "two", "three", "four", "five" })
      wrote(file)
      session.inject({ event = "Stop", at = clock, message = "Added a comment." })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_not_nil(shown(buf))
    end)
  end)

  -- Once nothing is left for the lines to show -- the request over, and no
  -- diff of it in your window -- they go after inline.linger_ms, or at your
  -- first change to the buffer.
  describe("the lines, once the request is over", function()
    local diff = require("floating-claude.inline.diff")
    local begun, diff_open, other

    before_each(function()
      begun, diff_open, other = nil, false, nil
      stub(diff, "begin", function(c)
        begun = c
      end)
      stub(diff, "active", function(b)
        return diff_open and (b == nil or b == buf)
      end)
    end)

    after_each(function()
      if other and vim.api.nvim_buf_is_valid(other) then
        pcall(inline.clear, other)
        vim.api.nvim_buf_delete(other, { force = true })
      end
    end)

    local function gone()
      return shown(buf) == nil
    end

    -- The buffer changed, as by you: TextChanged comes from the main loop,
    -- which a spec runs inside of, so it is fired here.
    local function edit()
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    end

    local function over()
      ask("add a retry")
      session.inject(submitted())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
    end

    it("go after inline.linger_ms", function()
      config.setup({ inline = { linger_ms = 30 } })
      over()
      assert.same({ "▸ add a retry", "Claude: Added a retry." }, texts(buf))
      assert.is_true(vim.wait(1000, gone, 10))
    end)

    it("stay with linger_ms = false", function()
      config.setup({ inline = { linger_ms = false } })
      over()
      assert.is_false(vim.wait(150, gone, 10))
    end)

    it("stay while the request is in flight, however long", function()
      config.setup({ inline = { linger_ms = 30 } })
      ask("add a retry")
      session.inject(submitted())
      assert.is_false(vim.wait(150, gone, 10))
      edit()
      assert.is_false(gone())
    end)

    it("stay while a request waits for Claude to finish", function()
      config.setup({ inline = { linger_ms = 30 } })
      turn_ahead()
      ask("add a retry")
      assert.is_false(vim.wait(150, gone, 10))
    end)

    it("go at your first change once the turn is over, and not before", function()
      config.setup({ inline = { linger_ms = false } })
      ask("add a retry")
      session.inject(submitted())
      edit()
      assert.is_false(gone())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      assert.is_false(gone())
      edit()
      assert.is_true(gone())
    end)

    it("go the same way after a request that was dropped", function()
      config.setup({ inline = { linger_ms = false } })
      box = "half a thought"
      stub(send, "typed", function()
        return true
      end)
      ask("add a retry")
      assert.same({ "▸ add a retry", DRAFT }, texts(buf))
      edit()
      assert.is_true(gone())
    end)

    it("stay while the request's diff is open in your window, and go once it closes", function()
      config.setup({ inline = { linger_ms = 30 } })
      ask("add a retry")
      session.inject(submitted())
      assert.is_not_nil(begun)
      diff_open = true
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      assert.is_false(vim.wait(150, gone, 10))
      edit()
      assert.is_false(gone())
      -- Answered: the file is reloaded under the lines, which are hung again.
      diff_open = false
      vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "TWO" })
      begun.on_change()
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_false(gone(), "the reload was taken for a change of yours")
      assert.is_true(vim.wait(1000, gone, 10))
    end)

    it("say so when a diff closes on a buffer you changed, which is not reloaded", function()
      local columns = vim.o.columns
      vim.o.columns = 120
      ask("add a retry")
      session.inject(submitted())
      diff_open = true
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      diff_open = false
      begun.on_change("modified")
      assert.same({
        "▸ add a retry",
        "the file changed on disk · :e! loads Claude's edit, dropping your unsaved changes",
        "Claude: Added a retry.",
      }, texts(buf))
      vim.o.columns = columns
    end)

    it("go once a diff closes after a later request in another buffer has begun", function()
      config.setup({ inline = { linger_ms = false } })
      ask("add a retry")
      session.inject(submitted())
      diff_open = true
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      local first = begun

      local other_file = vim.fn.fnamemodify(file, ":h") .. "/other.lua"
      vim.fn.writefile({ "a", "b" }, other_file)
      vim.cmd("edit " .. vim.fn.fnameescape(other_file))
      other = vim.api.nvim_get_current_buf()
      inline.ask({ line1 = 1, line2 = 1, mode = "session" })
      assert.equals(2, #pasted)

      diff_open = false
      first.on_change()
      edit()
      assert.is_true(gone())
      assert.is_not_nil(vim.api.nvim_buf_get_extmarks(other, lines.ns, 0, -1, {})[1])
    end)

    it("are held again by the next request in the buffer", function()
      config.setup({ inline = { linger_ms = 50 } })
      over()
      turn_ahead()
      ask("and a timeout")
      assert.same({ "▸ and a timeout", WAITING }, texts(buf))
      assert.is_false(vim.wait(200, gone, 10))
      edit()
      assert.is_false(gone())
    end)
  end)

  describe("the <CR> on the lines", function()
    local function press_on(row)
      vim.api.nvim_win_set_cursor(0, { row, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    end

    it("opens Claude, from anywhere in the range", function()
      ask("add a retry")
      press_on(2)
      press_on(4)
      assert.equals(2, restored)
    end)

    it("leaves <CR> alone elsewhere in the buffer", function()
      ask("add a retry")
      press_on(1)
      assert.equals(0, restored)
    end)

    it("still opens Claude once the request is over", function()
      ask("add a retry")
      session.inject(submitted())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      press_on(3)
      assert.equals(1, restored)
    end)

    it("opens Claude from the line of a request that was dropped", function()
      permission()
      ask("add a retry")
      press_on(3)
      assert.equals(1, restored)
    end)
  end)

  describe("the clock and the screen", function()
    it("gives up on a prompt Claude never took, after 5 s, and says so", function()
      ask("add a retry")
      at(clock + 6000)
      assert.is_true(vim.wait(2000, function()
        return texts(buf)[2] ~= nil
      end))
      assert.same(
        { "▸ add a retry", "Claude didn't take the prompt · <CR> to open Claude" },
        texts(buf)
      )
      assert.is_false(session.inline_active())
      assert.same({}, notes)
    end)

    it("calls a turn interrupted once its status line has been seen to go", function()
      ask("add a retry")
      session.inject(submitted())
      working = true
      next_tick()
      at(clock + 3000)
      working = false
      next_tick()
      assert.same({ "▸ add a retry", "interrupted" }, texts(buf))
      assert.is_false(session.inline_active())
    end)

    it("sees the input box come back where a dialog was, once it has been gone", function()
      ask("add a retry")
      session.inject(submitted())
      permission()
      box = nil
      next_tick()
      box = ""
      at(clock + 100)
      next_tick()
      assert.same({ "▸ add a retry", ASKING }, texts(buf))
      at(clock + 2000)
      next_tick()
      assert.same({ "▸ add a retry", "interrupted" }, texts(buf))
    end)

    it("stops looking once the request is over", function()
      ask("add a retry")
      session.inject(submitted())
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      local seen = ticks
      vim.wait(600)
      assert.equals(seen, ticks)
    end)

    it("ends a request as failed when Claude exits without a word", function()
      ask("add a retry")
      session.inject(submitted())
      session.stop()
      state.buf = -1
      assert.is_true(vim.wait(2000, function()
        return not session.inline_active() and texts(buf)[2] ~= nil
      end))
      assert.same({ "▸ add a retry", EXITED }, texts(buf))
      notes = {}
      state.buf = claude
      session.start_scripted()
      ask("add a retry again")
      assert.same({}, notes)
    end)

    it("ends a request as failed when Claude is no longer heard through its hooks", function()
      ask("add a retry")
      session.inject(submitted())
      session.stop()
      assert.is_true(vim.wait(2000, function()
        return texts(buf)[2] ~= nil
      end))
      assert.same({
        "▸ add a retry",
        "Inline mode needs Claude's hooks: this Claude is not heard through them",
      }, texts(buf))
    end)
  end)

  describe("the float", function()
    local calls

    before_each(function()
      calls = { restore = 0 }
      session.attach({
        restore = function()
          calls.restore = calls.restore + 1
        end,
        show = function() end,
        fallback = function() end,
      })
      config.setup({ auto = { restore_idle_ms = 20 } })
      -- Claude minimized to the corner.
      state.mini_win = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, {
        relative = "editor",
        row = 0,
        col = 0,
        width = 10,
        height = 1,
      })
    end)

    after_each(function()
      if state.mini_win ~= -1 and vim.api.nvim_win_is_valid(state.mini_win) then
        vim.api.nvim_win_close(state.mini_win, true)
      end
      state.mini_win = -1
    end)

    it("stays away for an inline turn, and comes back for the next prompt's", function()
      ask("add a retry")
      session.inject(submitted())
      permission()
      session.inject({ event = "Stop", at = clock, message = "Added a retry." })
      vim.wait(100)
      assert.equals(0, calls.restore)
      -- Over: Claude is the float's again.
      turn_ahead()
      session.inject({ event = "Stop", at = clock, message = "Done." })
      assert.is_true(vim.wait(500, function()
        return calls.restore == 1
      end))
    end)
  end)

  describe("headless", function()
    it("is not session mode's to send: a process of its own, no session place", function()
      ask("add a retry", 2, 4, "headless")
      assert.same(
        { "▸ add a retry", "thinking… · :FloatingClaudeInline clear cancels" },
        texts(buf)
      )
      assert.equals(1, started)
      assert.equals(0, #pasted)
      assert.is_false(session.inline_active())
    end)
  end)
end)
