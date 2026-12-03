-- The inline lines: what an inline request shows above the code it is about,
-- as virtual lines on a single extmark per buffer, with a <CR> that acts on
-- them only while the cursor is on that code.

local config = require("floating-claude.config")
local lines = require("floating-claude.inline.lines")

local ENTER = vim.keycode("<CR>")

local function marks(buf)
  return vim.api.nvim_buf_get_extmarks(buf, lines.ns, 0, -1, { details = true })
end

-- The text of each virtual line of an extmark returned by marks().
local function texts(mark)
  return vim.tbl_map(function(chunks)
    return chunks[1][1]
  end, mark[4].virt_lines)
end

local function cursor_to(row)
  vim.api.nvim_win_set_cursor(0, { row + 1, 0 })
end

-- The columns of text a window shows: what a virtual line has to fit in.
local function text_width()
  local info = vim.fn.getwininfo(vim.api.nvim_get_current_win())[1]
  return info.width - info.textoff
end

local function press_enter()
  vim.api.nvim_feedkeys(ENTER, "x", false)
end

describe("inline lines", function()
  local buf

  before_each(function()
    config.setup({})
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three", "four", "five", "six" })
    vim.api.nvim_set_current_buf(buf)
  end)

  after_each(function()
    pcall(lines.clear, buf)
    pcall(vim.keymap.del, "n", "<CR>")
    vim.wo.number = false
    vim.api.nvim_buf_delete(buf, { force = true })
    config.setup({})
  end)

  describe("render", function()
    it("puts the items on one extmark above the row, capped at inline.lines", function()
      config.setup({ inline = { lines = 3 } })
      local id = lines.render(buf, 2, { "a", "b", "c", "d" })
      local found = marks(buf)
      assert.equals(1, #found)
      assert.equals(id, found[1][1])
      assert.equals(2, found[1][2])
      assert.is_true(found[1][4].virt_lines_above)
      assert.same({ "a", "b", "c" }, texts(found[1]))
    end)

    it("hangs them above the first row of a range, which runs to the last", function()
      lines.render(buf, 3, { "a" }, { first_row = 1 })
      local found = marks(buf)
      assert.equals(1, #found)
      assert.equals(1, found[1][2])
      assert.is_true(found[1][4].virt_lines_above)
      assert.equals(3, found[1][4].end_row)
      assert.same({ 1, 3 }, { lines.range(buf) })
    end)

    it("scrolls a window at the top to show them above the first line", function()
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      lines.render(buf, 1, { "a", "b" }, { first_row = 0 })
      assert.equals(2, vim.fn.winsaveview().topfill)
      lines.render(buf, nil, { "a", "b", "c" })
      assert.equals(3, vim.fn.winsaveview().topfill)
    end)

    it("honours a smaller cap", function()
      config.setup({ inline = { lines = 1 } })
      lines.render(buf, 2, { "a", "b" })
      assert.same({ "a" }, texts(marks(buf)[1]))
    end)

    it("replaces the extmark on a second render", function()
      local first = lines.render(buf, 2, { "a", "b" })
      local second = lines.render(buf, 3, { "c" })
      local found = marks(buf)
      assert.equals(1, #found)
      assert.equals(first, second)
      assert.equals(3, found[1][2])
      assert.same({ "c" }, texts(found[1]))
    end)

    it("follows the code when a line above it is deleted", function()
      lines.render(buf, 2, { "a" })
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, {})
      assert.equals(1, marks(buf)[1][2])
    end)

    it("survives its rows being deleted", function()
      lines.render(buf, 2, { "a" }, { first_row = 0 })
      local ok, err = pcall(vim.api.nvim_buf_set_lines, buf, 0, 3, false, {})
      assert.is_true(ok, tostring(err))
      assert.has_no.errors(function()
        lines.at_cursor(buf)
        lines.render(buf, 0, { "b" })
        lines.clear(buf)
      end)
      assert.same({}, marks(buf))
    end)

    it("clamps a row past the end of the buffer", function()
      assert.has_no.errors(function()
        lines.render(buf, 99, { "a" })
      end)
      assert.equals(5, marks(buf)[1][2])
    end)

    it("keeps each item on one line", function()
      lines.render(buf, 2, { "one\ntwo\tthree" })
      assert.same({ "one two three" }, texts(marks(buf)[1]))
    end)

    it("cuts each line to the window's text width, marking the cut", function()
      vim.wo.number = true
      local width = text_width()
      lines.render(buf, 2, { string.rep("x", width + 20), "short" })
      local got = texts(marks(buf)[1])
      assert.equals(width, vim.fn.strdisplaywidth(got[1]))
      assert.equals("…", vim.fn.strcharpart(got[1], vim.fn.strchars(got[1]) - 1))
      assert.equals("short", got[2])
    end)

    it("does not cut a double-width character in half", function()
      local width = text_width()
      lines.render(buf, 2, { string.rep("漢", width) })
      local got = texts(marks(buf)[1])
      assert.is_true(vim.fn.strdisplaywidth(got[1]) <= width)
      assert.equals("…", vim.fn.strcharpart(got[1], vim.fn.strchars(got[1]) - 1))
    end)

    it("leaves a line that fits alone", function()
      local exact = string.rep("x", text_width())
      lines.render(buf, 2, { exact })
      assert.same({ exact }, texts(marks(buf)[1]))
    end)

    it("draws who said what in a group of its own, and an ask item in the asking one", function()
      config.setup({ inline = { lines = 4 } })
      lines.render(buf, 2, {
        "▸ add a retry",
        "Read net.lua",
        "Claude: Added a retry.",
        { text = "Claude is asking you something", ask = true },
      })
      local virt = marks(buf)[1][4].virt_lines
      assert.equals("▸ add a retry", virt[1][1][1])
      assert.equals("FloatingClaudeInlinePrompt", virt[1][1][2])
      assert.equals("FloatingClaudeInlineNote", virt[2][1][2])
      assert.equals("FloatingClaudeInline", virt[3][1][2])
      assert.equals("FloatingClaudeInlineAsk", virt[4][1][2])
    end)

    it("takes the kind an item says it is over what its text looks like", function()
      lines.render(buf, 2, {
        { text = "a", kind = "prompt" },
        { text = "b", kind = "claude" },
        { text = "Claude: c", kind = "note" },
      })
      local virt = marks(buf)[1][4].virt_lines
      assert.equals("FloatingClaudeInlinePrompt", virt[1][1][2])
      assert.equals("FloatingClaudeInline", virt[2][1][2])
      assert.equals("FloatingClaudeInlineNote", virt[3][1][2])
    end)

    it("takes an item as a table without ask, drawn like a string", function()
      lines.render(buf, 2, { { text = "Claude: a" }, { text = "b", ask = false } })
      local virt = marks(buf)[1][4].virt_lines
      assert.same({ "Claude: a", "b" }, texts(marks(buf)[1]))
      assert.equals("FloatingClaudeInline", virt[1][1][2])
      assert.equals("FloatingClaudeInlineNote", virt[2][1][2])
    end)

    it("keeps an ask item the cap would cut, and drops the one before it", function()
      config.setup({ inline = { lines = 2 } })
      lines.render(buf, 2, { "a", "b", { text = "ask", ask = true } })
      local found = marks(buf)[1]
      assert.same({ "a", "ask" }, texts(found))
      assert.equals("FloatingClaudeInlineNote", found[4].virt_lines[1][1][2])
      assert.equals("FloatingClaudeInlineAsk", found[4].virt_lines[2][1][2])
    end)

    it("keeps an ask item the cap would cut, whatever the cap", function()
      config.setup({ inline = { lines = 1 } })
      lines.render(buf, 2, { "a", "b", { text = "ask", ask = true } })
      assert.same({ "ask" }, texts(marks(buf)[1]))
      config.setup({ inline = { lines = 3 } })
      lines.render(buf, 2, { "a", "b", "c", "d", { text = "ask", ask = true } })
      assert.same({ "a", "b", "ask" }, texts(marks(buf)[1]))
    end)

    it("keeps the order of what it keeps, with the ask item in the middle", function()
      config.setup({ inline = { lines = 2 } })
      lines.render(buf, 2, { "a", { text = "ask", ask = true }, "c" })
      assert.same({ "a", "ask" }, texts(marks(buf)[1]))
    end)

    it("keeps the first ask items when there are more of them than room", function()
      config.setup({ inline = { lines = 2 } })
      lines.render(buf, 2, {
        "a",
        { text = "x", ask = true },
        { text = "y", ask = true },
        { text = "z", ask = true },
      })
      assert.same({ "x", "y" }, texts(marks(buf)[1]))
    end)

    it("cuts an ask item to the width like any other", function()
      local width = text_width()
      lines.render(buf, 2, { { text = string.rep("x", width + 10), ask = true } })
      local got = texts(marks(buf)[1])[1]
      assert.equals(width, vim.fn.strdisplaywidth(got))
      assert.equals("…", vim.fn.strcharpart(got, vim.fn.strchars(got) - 1))
    end)

    it("defines the groups as default links, Claude's apart from comments", function()
      lines.render(buf, 2, { "a" })
      local links = {
        FloatingClaudeInline = "DiagnosticVirtualTextInfo",
        FloatingClaudeInlinePrompt = "DiagnosticVirtualTextHint",
        FloatingClaudeInlineNote = "Comment",
        FloatingClaudeInlineAsk = "Question",
        FloatingClaudeInlineChanged = "DiffChange",
      }
      for group, link in pairs(links) do
        local hl = vim.api.nvim_get_hl(0, { name = group })
        assert.equals(link, hl.link, group)
        assert.is_true(hl.default, group)
      end
    end)

    it("draws Claude's words in the group inline.highlight names; the rest keep theirs", function()
      config.setup({ inline = { highlight = "Search", lines = 4 } })
      lines.render(buf, 2, { "▸ x", "Claude: a", "note", { text = "b", ask = true } })
      local virt = marks(buf)[1][4].virt_lines
      assert.equals("FloatingClaudeInlinePrompt", virt[1][1][2])
      assert.equals("Search", virt[2][1][2])
      assert.equals("FloatingClaudeInlineNote", virt[3][1][2])
      assert.equals("FloatingClaudeInlineAsk", virt[4][1][2])
    end)
  end)

  describe("render without a row", function()
    it("keeps the extmark where edits moved it, and the range with it", function()
      local id = lines.render(buf, 2, { "a" }, { first_row = 1 })
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "new", "newer" })
      assert.equals(id, lines.render(buf, nil, { "b", "c" }))
      local found = marks(buf)
      assert.equals(1, #found)
      assert.equals(3, found[1][2])
      assert.is_true(found[1][4].virt_lines_above)
      assert.same({ "b", "c" }, texts(found[1]))
      local first, last = lines.range(buf)
      assert.equals(3, first)
      assert.equals(4, last)
    end)

    it("is what a re-render with the original row is not", function()
      lines.render(buf, 2, { "a" }, { first_row = 1 })
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "new", "newer" })
      lines.render(buf, 2, { "b" }, { first_row = 1 })
      assert.equals(1, marks(buf)[1][2])
    end)

    it("draws nothing and returns nil when there are no lines to keep", function()
      assert.is_nil(lines.render(buf, nil, { "a" }))
      assert.same({}, marks(buf))
      lines.render(buf, 2, { "a" })
      lines.clear(buf)
      assert.is_nil(lines.render(buf, nil, { "a" }))
      assert.same({}, marks(buf))
    end)

    it("draws nothing when the extmark itself is gone", function()
      lines.render(buf, 2, { "a" })
      vim.api.nvim_buf_clear_namespace(buf, lines.ns, 0, -1)
      assert.is_nil(lines.render(buf, nil, { "a" }))
      assert.same({}, marks(buf))
    end)

    it("takes the on_enter it is given, and acts on the moved range", function()
      lines.render(buf, 2, { "a" }, { first_row = 2 })
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "new", "newer" })
      local entered = false
      lines.render(buf, nil, { "a" }, {
        on_enter = function()
          entered = true
        end,
      })
      cursor_to(4)
      press_enter()
      assert.is_true(entered)
      cursor_to(2)
      assert.is_false(lines.at_cursor(buf))
    end)

    it("keeps the highlighting and the cap", function()
      config.setup({ inline = { lines = 2 } })
      lines.render(buf, 2, { "a" })
      lines.render(buf, nil, { "a", "b", { text = "ask", ask = true } })
      local found = marks(buf)[1]
      assert.same({ "a", "ask" }, texts(found))
      assert.equals("FloatingClaudeInlineAsk", found[4].virt_lines[2][1][2])
    end)
  end)

  describe("move", function()
    it("hangs the same lines over another range", function()
      lines.render(buf, 2, { "▸ a", "Claude: b" }, { first_row = 1 })
      lines.move(buf, 0, 3)
      local found = marks(buf)
      assert.equals(1, #found)
      assert.equals(0, found[1][2])
      assert.is_true(found[1][4].virt_lines_above)
      assert.same({ "▸ a", "Claude: b" }, texts(found[1]))
      assert.same({ 0, 3 }, { lines.range(buf) })
    end)

    it("clamps to the buffer, and does nothing with no lines shown", function()
      lines.render(buf, 2, { "a" })
      lines.move(buf, 4, 99)
      assert.same({ 4, 5 }, { lines.range(buf) })
      lines.clear(buf)
      assert.has_no.errors(function()
        lines.move(buf, 0, 1)
      end)
      assert.same({}, marks(buf))
    end)
  end)

  describe("range", function()
    it("is nil with nothing shown", function()
      assert.is_nil(lines.range(buf))
      lines.render(buf, 2, { "a" })
      lines.clear(buf)
      assert.is_nil(lines.range(buf))
    end)

    it("is the row alone without a first_row, and the whole range with one", function()
      lines.render(buf, 3, { "a" })
      assert.same({ 3, 3 }, { lines.range(buf) })
      lines.render(buf, 3, { "a" }, { first_row = 1 })
      assert.same({ 1, 3 }, { lines.range(buf) })
    end)

    it("follows the code", function()
      lines.render(buf, 3, { "a" }, { first_row = 1 })
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, {})
      assert.same({ 0, 2 }, { lines.range(buf) })
    end)

    it("grows with a line put inside it, and not with one put just after it", function()
      lines.render(buf, 3, { "a" }, { first_row = 1 })
      vim.api.nvim_buf_set_lines(buf, 3, 3, false, { "inside" })
      assert.same({ 1, 4 }, { lines.range(buf) })
      vim.api.nvim_buf_set_lines(buf, 5, 5, false, { "after" })
      assert.same({ 1, 4 }, { lines.range(buf) })
    end)

    it("never starts above the first row", function()
      lines.render(buf, 3, { "a" }, { first_row = 0 })
      vim.api.nvim_buf_set_lines(buf, 0, 2, false, {})
      local first, last = lines.range(buf)
      assert.equals(0, first)
      assert.is_true(last >= first)
    end)

    it("is nil on a buffer that is gone", function()
      assert.is_nil(lines.range(99999))
    end)
  end)

  describe("clear", function()
    it("removes the extmark", function()
      lines.render(buf, 2, { "a" })
      lines.clear(buf)
      assert.same({}, marks(buf))
    end)

    it("is harmless with nothing shown, or on a buffer that is gone", function()
      assert.has_no.errors(function()
        lines.clear(buf)
        lines.clear(buf)
        lines.clear(99999)
      end)
    end)
  end)

  -- Once nothing is left for the lines to show, they go: after inline.linger_ms,
  -- or at your first change to the buffer.
  describe("release", function()
    -- The timers made during the spec that are running: the fading clock is
    -- one. Counted from vim.uv.new_timer rather than vim.uv.walk, which never
    -- calls its callback inside a coroutine on Neovim 0.11 -- and every spec
    -- runs in one.
    local new_timer, made

    before_each(function()
      new_timer, made = vim.uv.new_timer, {}
      vim.uv.new_timer = function(...)
        local timer = new_timer(...)
        table.insert(made, timer)
        return timer
      end
    end)

    after_each(function()
      vim.uv.new_timer = new_timer
    end)

    local function timers()
      local n = 0
      for _, timer in ipairs(made) do
        local ok, active = pcall(function()
          return not timer:is_closing() and timer:is_active()
        end)
        if ok and active then
          n = n + 1
        end
      end
      return n
    end

    -- The autocmds that take the lines down at a change.
    local function on_change()
      return #vim.api.nvim_get_autocmds({ event = { "TextChanged", "TextChangedI" }, buffer = buf })
    end

    local function gone()
      return #marks(buf) == 0
    end

    it("takes the lines down, and the <CR> with them, once inline.linger_ms has passed", function()
      config.setup({ inline = { linger_ms = 30 } })
      lines.render(buf, 2, { "a" }, { on_enter = function() end })
      lines.release(buf)
      assert.is_false(gone())
      assert.is_true(vim.wait(1000, gone, 10))
      assert.same({}, vim.api.nvim_buf_get_keymap(buf, "n"))
      assert.is_nil(lines.range(buf))
    end)

    it("leaves them up with linger_ms = false", function()
      config.setup({ inline = { linger_ms = false } })
      local before = timers()
      lines.render(buf, 2, { "a" })
      lines.release(buf)
      assert.equals(before, timers())
      assert.is_false(vim.wait(100, gone, 10))
    end)

    it("starts the clock once, however often it is called", function()
      config.setup({ inline = { linger_ms = 60000 } })
      local before = timers()
      lines.render(buf, 2, { "a" })
      lines.release(buf)
      local listening = on_change()
      assert.is_true(listening > 0)
      lines.release(buf)
      assert.equals(before + 1, timers())
      assert.equals(listening, on_change())
    end)

    it("is nothing with no lines shown", function()
      local before = timers()
      lines.release(buf)
      lines.release(99999)
      assert.equals(before, timers())
      assert.equals(0, on_change())
    end)

    it("is undone by hold: the clock stopped, the change ignored", function()
      config.setup({ inline = { linger_ms = 30 } })
      local before = timers()
      lines.render(buf, 2, { "a" })
      lines.release(buf)
      lines.hold(buf)
      assert.equals(before, timers())
      assert.equals(0, on_change())
      assert.is_false(vim.wait(150, gone, 10))
    end)

    it("is undone by clear, so a later render is not taken down by it", function()
      config.setup({ inline = { linger_ms = 30 } })
      local before = timers()
      lines.render(buf, 2, { "a" })
      lines.release(buf)
      lines.clear(buf)
      assert.equals(before, timers())
      assert.equals(0, on_change())
      lines.render(buf, 2, { "b" })
      assert.is_false(vim.wait(150, gone, 10))
    end)

    it("stops the clock when the buffer is unloaded, or wiped", function()
      config.setup({ inline = { linger_ms = 60000 } })
      local before = timers()
      vim.bo[buf].bufhidden = "hide"
      lines.render(buf, 2, { "a" })
      lines.release(buf)
      assert.equals(before + 1, timers())
      vim.cmd("enew")
      vim.cmd("bunload! " .. buf)
      assert.equals(before, timers())

      local other = vim.api.nvim_create_buf(false, true)
      lines.render(other, 0, { "a" })
      lines.release(other)
      assert.equals(before + 1, timers())
      vim.api.nvim_buf_delete(other, { force = true })
      assert.equals(before, timers())
    end)

    it("takes the lines down at the first change to the buffer from then on", function()
      config.setup({ inline = { linger_ms = false } })
      lines.render(buf, 2, { "a" }, { on_enter = function() end })
      lines.release(buf)
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_true(gone())
      assert.same({}, vim.api.nvim_buf_get_keymap(buf, "n"))
      assert.equals(0, on_change())
    end)

    it("and in insert mode", function()
      config.setup({ inline = { linger_ms = false } })
      lines.render(buf, 2, { "a" })
      lines.release(buf)
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
      vim.api.nvim_exec_autocmds("TextChangedI", { buffer = buf })
      assert.is_true(gone())
    end)

    it("does not take a change made before it for yours", function()
      config.setup({ inline = { linger_ms = false } })
      lines.render(buf, 2, { "a" })
      -- The plugin's own write -- an edit accepted, a diff reloaded -- whose
      -- TextChanged comes after the release.
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
      lines.release(buf)
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_false(gone())
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "One" })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_true(gone())
    end)

    it("does not take the file reloaded from disk for a change of yours", function()
      config.setup({ inline = { linger_ms = false } })
      local file = vim.fn.tempname() .. ".txt"
      vim.fn.writefile({ "one", "two", "three" }, file)
      vim.cmd("edit " .. vim.fn.fnameescape(file))
      local fbuf = vim.api.nvim_get_current_buf()
      lines.render(fbuf, 2, { "a" })
      lines.release(fbuf)
      vim.api.nvim_buf_set_lines(fbuf, 0, 1, false, { "ONE" })
      vim.api.nvim_exec_autocmds("FileChangedShellPost", { buffer = fbuf })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = fbuf })
      assert.equals(1, #vim.api.nvim_buf_get_extmarks(fbuf, lines.ns, 0, -1, {}))
      lines.clear(fbuf)
      vim.api.nvim_buf_delete(fbuf, { force = true })
      vim.fn.delete(file)
    end)

    it("does nothing to the lines of another buffer", function()
      config.setup({ inline = { linger_ms = false } })
      local other = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(other, 0, -1, false, { "x", "y" })
      lines.render(buf, 2, { "a" })
      lines.render(other, 1, { "b" })
      lines.release(other)
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_false(gone())
      vim.api.nvim_buf_delete(other, { force = true })
    end)

    -- TextChanged comes from the main loop, which a spec runs inside of, so this
    -- runs a Neovim of its own, and reads what it found.
    it("is taken down by keys you type, and not by a write before it", function()
      local dir = vim.fn.tempname()
      vim.fn.mkdir(dir, "p")
      local out, script = dir .. "/out.json", dir .. "/script.lua"
      vim.fn.writefile(
        vim.split(
          ([[
          local config = require("floating-claude.config")
          local lines = require("floating-claude.inline.lines")
          config.setup({ inline = { linger_ms = false } })
          local buf = vim.api.nvim_get_current_buf()
          vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three" })
          local seen = {}
          local function note(label)
            seen[label] = #vim.api.nvim_buf_get_extmarks(buf, lines.ns, 0, -1, {}) > 0
          end
          local steps = {
            function()
              lines.render(buf, 1, { "a" })
              vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "THREE" })
              lines.release(buf)
            end,
            function() note("after the write"); vim.api.nvim_feedkeys("x", "t", false) end,
            function() note("after x") end,
            function()
              lines.render(buf, 1, { "a" })
              lines.release(buf)
              vim.api.nvim_feedkeys("iy", "t", false)
            end,
            function() note("after iy"); vim.cmd("stopinsert") end,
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
          vim.defer_fn(step, 100)
        ]]):gsub("OUT", vim.inspect(out)),
          "\n"
        ),
        script
      )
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
          "luafile " .. script,
        }, { text = true })
        :wait(30000)
      assert.equals(0, done.code, done.stderr)
      local seen = vim.json.decode(table.concat(vim.fn.readfile(out), "\n"))
      vim.fn.delete(dir, "rf")
      assert.is_true(seen["after the write"])
      assert.is_false(seen["after x"])
      assert.is_false(seen["after iy"])
    end)
  end)

  describe("at_cursor", function()
    it("is false with nothing shown", function()
      assert.is_false(lines.at_cursor(buf))
    end)

    it("is true on the row the lines hang from, and nowhere else, without a range", function()
      lines.render(buf, 3, { "a" })
      cursor_to(3)
      assert.is_true(lines.at_cursor(buf))
      cursor_to(2)
      assert.is_false(lines.at_cursor(buf))
      cursor_to(4)
      assert.is_false(lines.at_cursor(buf))
    end)

    it("is true anywhere in the range it annotates", function()
      lines.render(buf, 4, { "a" }, { first_row = 2 })
      for row = 2, 4 do
        cursor_to(row)
        assert.is_true(lines.at_cursor(buf), "row " .. row)
      end
      cursor_to(1)
      assert.is_false(lines.at_cursor(buf))
      cursor_to(5)
      assert.is_false(lines.at_cursor(buf))
    end)

    it("moves with the range when lines are added above it", function()
      lines.render(buf, 4, { "a" }, { first_row = 2 })
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "new", "newer" })
      cursor_to(6)
      assert.is_true(lines.at_cursor(buf))
      cursor_to(4)
      assert.is_true(lines.at_cursor(buf))
      cursor_to(3)
      assert.is_false(lines.at_cursor(buf))
    end)

    it("is false when the buffer is not the one in front of you", function()
      lines.render(buf, 3, { "a" })
      cursor_to(3)
      local other = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_set_current_buf(other)
      assert.is_false(lines.at_cursor(buf))
      vim.api.nvim_set_current_buf(buf)
      vim.api.nvim_buf_delete(other, { force = true })
    end)
  end)

  describe("<CR>", function()
    local function enter_map()
      return vim.api.nvim_buf_call(buf, function()
        return vim.fn.maparg("<CR>", "n", false, true)
      end)
    end

    it("is mapped in the buffer only while lines are shown", function()
      assert.equals(0, vim.tbl_count(enter_map()))
      lines.render(buf, 3, { "a" }, { on_enter = function() end })
      assert.equals(1, enter_map().buffer)
      lines.clear(buf)
      assert.equals(0, vim.tbl_count(enter_map()))
    end)

    it("is not mapped at all when there is nothing for it to do", function()
      lines.render(buf, 3, { "a" })
      assert.equals(0, vim.tbl_count(enter_map()))
      lines.render(buf, 3, { "a" }, { on_enter = function() end })
      assert.equals(1, enter_map().buffer)
      lines.render(buf, 3, { "a" })
      assert.equals(0, vim.tbl_count(enter_map()))
    end)

    it("keeps your count", function()
      lines.render(buf, 5, { "a" }, { first_row = 5, on_enter = function() end })
      cursor_to(0)
      vim.api.nvim_feedkeys("3" .. ENTER, "x", false)
      assert.equals(4, vim.api.nvim_win_get_cursor(0)[1])
    end)

    it("runs on_enter with the cursor on the lines", function()
      local entered = 0
      lines.render(buf, 4, { "a" }, {
        first_row = 3,
        on_enter = function()
          entered = entered + 1
        end,
      })
      cursor_to(3)
      press_enter()
      cursor_to(4)
      press_enter()
      assert.equals(2, entered)
    end)

    it("is the plain <CR> anywhere else", function()
      local entered = false
      lines.render(buf, 4, { "a" }, {
        first_row = 3,
        on_enter = function()
          entered = true
        end,
      })
      cursor_to(0)
      press_enter()
      assert.is_false(entered)
      assert.equals(2, vim.api.nvim_win_get_cursor(0)[1], "<CR> did not move down a line")
    end)

    it("is the plain <CR> on the lines when there is no on_enter", function()
      lines.render(buf, 4, { "a" })
      cursor_to(4)
      assert.has_no.errors(press_enter)
      assert.equals(6, vim.api.nvim_win_get_cursor(0)[1])
    end)

    it("uses the on_enter of the latest render", function()
      local which
      lines.render(buf, 3, { "a" }, {
        on_enter = function()
          which = "first"
        end,
      })
      lines.render(buf, 3, { "b" }, {
        on_enter = function()
          which = "second"
        end,
      })
      cursor_to(3)
      press_enter()
      assert.equals("second", which)
    end)

    it("falls through to a global <CR> mapping of your own", function()
      local mine = 0
      vim.keymap.set("n", "<CR>", function()
        mine = mine + 1
      end)
      lines.render(buf, 4, { "a" }, { first_row = 3, on_enter = function() end })
      cursor_to(0)
      press_enter()
      assert.equals(1, mine)
      lines.clear(buf)
      press_enter()
      assert.equals(2, mine)
    end)

    it("falls through to a global <CR> mapping that has an rhs", function()
      vim.keymap.set("n", "<CR>", "G")
      lines.render(buf, 1, { "a" }, { on_enter = function() end })
      cursor_to(0)
      press_enter()
      assert.equals(6, vim.api.nvim_win_get_cursor(0)[1])
    end)

    it("falls through to an expr <CR> mapping of your own", function()
      vim.keymap.set("n", "<CR>", "'G'", { expr = true })
      lines.render(buf, 1, { "a" }, { on_enter = function() end })
      cursor_to(0)
      press_enter()
      assert.equals(6, vim.api.nvim_win_get_cursor(0)[1])
    end)

    it("covers a buffer-local <CR> of your own, and gives it back on clear", function()
      local mine = 0
      vim.keymap.set("n", "<CR>", function()
        mine = mine + 1
      end, { buffer = buf })
      local entered = false
      lines.render(buf, 4, { "a" }, {
        first_row = 3,
        on_enter = function()
          entered = true
        end,
      })
      cursor_to(3)
      press_enter()
      assert.is_true(entered)
      assert.equals(0, mine)
      cursor_to(0)
      press_enter()
      assert.equals(1, mine, "the buffer's own <CR> was not the fallback")
      lines.clear(buf)
      press_enter()
      assert.equals(2, mine, "the buffer's own <CR> was not put back")
    end)
  end)
end)
