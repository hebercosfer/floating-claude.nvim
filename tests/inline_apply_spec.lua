-- How a headless inline edit lands (apply.review, apply.stream), and the
-- headless request end to end: inline.ask in headless mode, a claude -p stood
-- in for by tests/fixtures/fake_claude.lua (its script is passed in the
-- FAKE_CLAUDE environment variable, see the top of that file).

local apply = require("floating-claude.inline.headless.apply")
local config = require("floating-claude.config")
local inline = require("floating-claude.inline")
local input = require("floating-claude.inline.input")
local lines = require("floating-claude.inline.lines")

local ORIGINAL = { "one", "two", "three", "four", "five" }

local function keys(text)
  vim.api.nvim_feedkeys(vim.keycode(text), "x", false)
end

local function text_of(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

-- A buffer holding the original text, the current one, and no marks.
local function scratch()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, ORIGINAL)
  vim.api.nvim_set_current_buf(buf)
  return buf
end

-- The review's extmarks: the highlight over the old rows, and the new lines.
local function marks(buf)
  return vim.api.nvim_buf_get_extmarks(buf, apply.ns, 0, -1, { details = true })
end

local function highlighted(buf)
  for _, mark in ipairs(marks(buf)) do
    if mark[4].hl_group == "ClaudeCodeInlineDiffDelete" then
      return mark[2], mark[4].end_row
    end
  end
end

-- What the added lines say, and in what highlight.
local function added(buf)
  local out = {}
  for _, mark in ipairs(marks(buf)) do
    for _, virt in ipairs(mark[4].virt_lines or {}) do
      table.insert(out, { (virt[1][1]:gsub("%s+$", "")), virt[1][2] })
    end
  end
  return out
end

local function buffer_maps(buf, lhs)
  return vim.api.nvim_buf_call(buf, function()
    return vim.fn.maparg(lhs, "n", false, true)
  end)
end

describe("inline apply", function()
  local buf, origin

  before_each(function()
    config.setup({})
    origin = vim.api.nvim_get_current_buf()
    buf = scratch()
  end)

  after_each(function()
    pcall(apply.clear, buf)
    vim.api.nvim_set_current_buf(origin)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  describe("review", function()
    it("shows the new lines under the range and leaves the buffer alone", function()
      local review = apply.review(buf, 2, 3)
      review.update({ "x", "y" })
      assert.same(ORIGINAL, text_of(buf))
      assert.same({
        { "x", "ClaudeCodeInlineDiffAdd" },
        { "y", "ClaudeCodeInlineDiffAdd" },
      }, added(buf))
    end)

    it("hangs the new lines from the last row of the range", function()
      local review = apply.review(buf, 2, 3)
      review.update({ "x" })
      local anchored
      for _, mark in ipairs(marks(buf)) do
        if mark[4].virt_lines then
          anchored = mark[2]
        end
      end
      assert.equals(2, anchored)
    end)

    it("highlights the old rows as removed", function()
      apply.review(buf, 2, 3)
      local first, last = highlighted(buf)
      assert.equals(1, first)
      assert.equals(2, last)
    end)

    it("defines its highlights only where the colourscheme has none", function()
      vim.api.nvim_set_hl(0, "ClaudeCodeInlineDiffAdd", { bg = "#123456" })
      vim.api.nvim_set_hl(0, "ClaudeCodeInlineDiffDelete", {})
      apply.review(buf, 2, 3).reject()
      assert.equals(0x123456, vim.api.nvim_get_hl(0, { name = "ClaudeCodeInlineDiffAdd" }).bg)
      -- Emptied, not absent: that is a colourscheme's say too.
      vim.cmd("hi clear ClaudeCodeInlineDiffAdd")
      vim.cmd("hi clear ClaudeCodeInlineDiffDelete")
      require("floating-claude.highlights").ensure()
      vim.api.nvim_exec_autocmds("ColorScheme", {})
      local delete = vim.api.nvim_get_hl(0, { name = "ClaudeCodeInlineDiffDelete" })
      assert.is_true(delete.strikethrough)
      assert.truthy(delete.bg)
    end)

    it("redraws the new lines on every update, never adding to them", function()
      local review = apply.review(buf, 2, 3)
      review.update({ "a", "b", "c" })
      review.update({ "a" })
      assert.same({ { "a", "ClaudeCodeInlineDiffAdd" } }, added(buf))
      review.update({})
      assert.same({}, added(buf))
    end)

    it("shows a tab as the spaces it would be", function()
      vim.bo[buf].tabstop = 4
      local review = apply.review(buf, 2, 3)
      review.update({ "\tx", "a\tb" })
      local shown = added(buf)
      assert.equals("    x", shown[1][1])
      assert.equals("a   b", shown[2][1])
    end)

    it("fills a line to the window's width, so the colour is a bar", function()
      local review = apply.review(buf, 2, 3)
      review.update({ "x" })
      local width = vim.api.nvim_win_get_width(0)
        - vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].textoff
      for _, mark in ipairs(marks(buf)) do
        if mark[4].virt_lines then
          assert.equals(width, vim.fn.strdisplaywidth(mark[4].virt_lines[1][1][1]))
        end
      end
    end)

    describe("accept", function()
      it("replaces the range in one undo block", function()
        local review = apply.review(buf, 2, 3)
        review.update({ "x", "y", "z" })
        review.accept()
        assert.same({ "one", "x", "y", "z", "four", "five" }, text_of(buf))
        vim.cmd("normal! u")
        assert.same(ORIGINAL, text_of(buf))
      end)

      it("starts its own undo block, apart from what you typed before", function()
        vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
        local review = apply.review(buf, 2, 3)
        review.update({ "x" })
        review.accept()
        vim.cmd("normal! u")
        assert.same({ "ONE", "two", "three", "four", "five" }, text_of(buf))
      end)

      it("takes the marks down", function()
        local review = apply.review(buf, 2, 3)
        review.update({ "x" })
        review.accept()
        assert.same({}, marks(buf))
      end)

      it("deletes the range when the replacement is nothing", function()
        local review = apply.review(buf, 2, 3)
        review.update({})
        review.accept()
        assert.same({ "one", "four", "five" }, text_of(buf))
      end)

      it("follows the code when lines come in above the range", function()
        local review = apply.review(buf, 2, 3)
        review.update({ "x" })
        vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "top", "top2" })
        review.accept()
        assert.same({ "top", "top2", "one", "x", "four", "five" }, text_of(buf))
      end)

      it("writes nothing, and says so, when the lines changed under it", function()
        local ended, said
        local review = apply.review(buf, 2, 3, {
          on_end = function(how)
            ended = how
          end,
        })
        review.update({ "x" })
        vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "TWO" })
        local notify = vim.notify
        vim.notify = function(msg)
          said = msg
        end
        review.accept()
        vim.notify = notify
        assert.same({ "one", "TWO", "three", "four", "five" }, text_of(buf))
        assert.equals("stale", ended)
        assert.truthy(said and said:find("changed", 1, true))
        assert.same({}, marks(buf))
      end)

      it("waits while the caller says the edit is not whole yet", function()
        local whole, said = false, nil
        local review = apply.review(buf, 2, 3, {
          can_accept = function()
            return whole
          end,
        })
        review.update({ "x" })
        local notify = vim.notify
        vim.notify = function(msg)
          said = msg
        end
        review.accept()
        vim.notify = notify
        assert.same(ORIGINAL, text_of(buf))
        assert.truthy(said)
        assert.is_true(#marks(buf) > 0)
        whole = true
        review.accept()
        assert.same({ "one", "x", "four", "five" }, text_of(buf))
      end)

      it("stays pending, saying why, in a buffer that cannot be written", function()
        local ended
        local review = apply.review(buf, 2, 3, {
          on_end = function(how)
            ended = how
          end,
        })
        review.update({ "x" })
        vim.bo[buf].modifiable = false
        local said
        local notify = vim.notify
        vim.notify = function(msg)
          said = msg
        end
        review.accept()
        vim.notify = notify
        assert.truthy(said)
        assert.is_nil(ended)
        assert.same(ORIGINAL, text_of(buf))
        vim.bo[buf].modifiable = true
        review.accept()
        assert.equals("accepted", ended)
      end)
    end)

    describe("reject", function()
      it("leaves the buffer as it was, with no marks", function()
        local review = apply.review(buf, 2, 3)
        review.update({ "x", "y" })
        review.reject()
        assert.same(ORIGINAL, text_of(buf))
        assert.same({}, marks(buf))
      end)
    end)

    describe("once it is over", function()
      it("does nothing on a later update, accept or reject", function()
        local review = apply.review(buf, 2, 3)
        review.update({ "x" })
        review.reject()
        review.update({ "y" })
        review.accept()
        review.reject()
        assert.same(ORIGINAL, text_of(buf))
        assert.same({}, marks(buf))
      end)

      it("tells the caller how it ended, once", function()
        local ended = {}
        local review = apply.review(buf, 2, 3, {
          on_end = function(how)
            table.insert(ended, how)
          end,
        })
        review.accept()
        review.reject()
        assert.same({ "accepted" }, ended)
        local again = apply.review(buf, 2, 3, {
          on_end = function(how)
            table.insert(ended, how)
          end,
        })
        again.reject()
        assert.same({ "accepted", "rejected" }, ended)
      end)
    end)

    describe("the keys", function()
      it("are buffer-local, and only while a review is pending", function()
        assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>aa")))
        assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>ad")))
        local review = apply.review(buf, 2, 3)
        assert.equals(1, buffer_maps(buf, "<leader>aa").buffer)
        assert.equals(1, buffer_maps(buf, "<leader>ad").buffer)
        review.reject()
        assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>aa")))
        assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>ad")))
        apply.review(buf, 2, 3).accept()
        assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>aa")))
        assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>ad")))
      end)

      it("accept and reject, when pressed", function()
        local review = apply.review(buf, 2, 3)
        review.update({ "x" })
        keys("<leader>aa")
        assert.same({ "one", "x", "four", "five" }, text_of(buf))
        vim.cmd("normal! u")
        local again = apply.review(buf, 2, 3)
        again.update({ "y" })
        keys("<leader>ad")
        assert.same(ORIGINAL, text_of(buf))
        assert.same({}, marks(buf))
      end)

      it("leave other buffers' maps alone", function()
        local other = vim.api.nvim_create_buf(false, true)
        apply.review(buf, 2, 3)
        assert.equals(0, vim.tbl_count(buffer_maps(other, "<leader>aa")))
        vim.api.nvim_buf_delete(other, { force = true })
      end)

      it("give back the buffer-local maps you had on them", function()
        local mine = 0
        vim.keymap.set("n", "<leader>aa", function()
          mine = mine + 1
        end, { buffer = buf, desc = "mine" })
        local review = apply.review(buf, 2, 3)
        assert.is_not.equals("mine", buffer_maps(buf, "<leader>aa").desc)
        review.reject()
        assert.equals("mine", buffer_maps(buf, "<leader>aa").desc)
        keys("<leader>aa")
        assert.equals(1, mine)
        vim.keymap.del("n", "<leader>aa", { buffer = buf })
      end)

      it("cover a global map while pending, and uncover it after", function()
        local global = 0
        vim.keymap.set("n", "<leader>ad", function()
          global = global + 1
        end, { desc = "global" })
        local review = apply.review(buf, 2, 3)
        keys("<leader>ad")
        assert.equals(0, global)
        review.reject()
        assert.equals("global", vim.fn.maparg("<leader>ad", "n", false, true).desc)
        keys("<leader>ad")
        assert.equals(1, global)
        vim.keymap.del("n", "<leader>ad")
      end)

      it("give back your maps when a second review replaces the first", function()
        vim.keymap.set("n", "<leader>ad", "<Nop>", { buffer = buf, desc = "mine" })
        local first = apply.review(buf, 2, 3)
        local second = apply.review(buf, 3, 4)
        first.update({ "late" })
        assert.same({}, added(buf))
        second.reject()
        assert.equals("mine", buffer_maps(buf, "<leader>ad").desc)
        vim.keymap.del("n", "<leader>ad", { buffer = buf })
      end)
    end)

    describe("clear", function()
      it("rejects the review a buffer has", function()
        local ended
        apply.review(buf, 2, 3, {
          on_end = function(how)
            ended = how
          end,
        })
        apply.clear(buf)
        assert.equals("rejected", ended)
        assert.same({}, marks(buf))
        assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>aa")))
      end)

      it("does nothing for a buffer with none", function()
        apply.clear(buf)
        assert.same(ORIGINAL, text_of(buf))
      end)
    end)

    describe("waiting", function()
      it("is true while a review is pending in the buffer, and not after", function()
        assert.is_false(apply.waiting(buf))
        local review = apply.review(buf, 2, 3)
        assert.is_true(apply.waiting(buf))
        local other = scratch()
        assert.is_false(apply.waiting(other))
        vim.api.nvim_buf_delete(other, { force = true })
        review.reject()
        assert.is_false(apply.waiting(buf))
      end)
    end)

    it("lets go of a buffer that is wiped", function()
      local other = scratch()
      apply.review(other, 2, 3).update({ "x" })
      vim.api.nvim_buf_delete(other, { force = true })
      assert.has_no.errors(function()
        apply.clear(other)
      end)
    end)
  end)

  describe("stream", function()
    it("writes the complete lines into the range on every update", function()
      local stream = apply.stream(buf, 2, 3)
      stream.update({ "x" })
      assert.same({ "one", "x", "four", "five" }, text_of(buf))
      stream.update({ "x", "y", "z" })
      assert.same({ "one", "x", "y", "z", "four", "five" }, text_of(buf))
      stream.update({ "x", "y", "z", "w" })
      assert.same({ "one", "x", "y", "z", "w", "four", "five" }, text_of(buf))
      stream.finish()
    end)

    it("is one undo block for the whole edit", function()
      local stream = apply.stream(buf, 2, 3)
      stream.update({ "a" })
      stream.update({ "a", "b" })
      stream.update({ "a", "b", "c" })
      stream.finish()
      assert.same({ "one", "a", "b", "c", "four", "five" }, text_of(buf))
      vim.cmd("normal! u")
      assert.same(ORIGINAL, text_of(buf))
    end)

    it("is apart from what you did before it", function()
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
      local stream = apply.stream(buf, 2, 3)
      stream.update({ "a" })
      stream.update({ "a", "b" })
      stream.finish()
      vim.cmd("normal! u")
      assert.same({ "ONE", "two", "three", "four", "five" }, text_of(buf))
    end)

    it("locks the buffer between writes, and gives it back at the end", function()
      local stream = apply.stream(buf, 2, 3)
      assert.is_true(vim.bo[buf].modifiable)
      stream.update({ "a" })
      assert.is_false(vim.bo[buf].modifiable)
      stream.update({ "a", "b" })
      assert.is_false(vim.bo[buf].modifiable)
      stream.finish()
      assert.is_true(vim.bo[buf].modifiable)
      assert.is_false(stream.stopped)
    end)

    it("can be finished without having written, and twice", function()
      local stream = apply.stream(buf, 2, 3)
      stream.finish()
      stream.finish()
      assert.same(ORIGINAL, text_of(buf))
      assert.is_true(vim.bo[buf].modifiable)
    end)

    it("writes nothing more after finish", function()
      local stream = apply.stream(buf, 2, 3)
      stream.update({ "a" })
      stream.finish()
      stream.update({ "late" })
      assert.same({ "one", "a", "four", "five" }, text_of(buf))
    end)

    it("stops, and writes no more, when something else changed the buffer", function()
      local stream = apply.stream(buf, 2, 3)
      stream.update({ "a" })
      stream.update({ "a", "b" })
      assert.is_false(stream.stopped)
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "elsewhere" })
      vim.bo[buf].modifiable = false
      stream.update({ "a", "b", "c" })
      assert.is_true(stream.stopped)
      assert.same({ "elsewhere", "a", "b", "four", "five" }, text_of(buf))
      stream.update({ "a", "b", "c", "d" })
      assert.same({ "elsewhere", "a", "b", "four", "five" }, text_of(buf))
      stream.finish()
      assert.is_true(vim.bo[buf].modifiable)
    end)

    it("stops when something changed the buffer before its first write", function()
      local stream = apply.stream(buf, 2, 3)
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "elsewhere" })
      stream.update({ "a" })
      assert.is_true(stream.stopped)
      assert.same({ "elsewhere", "two", "three", "four", "five" }, text_of(buf))
    end)

    it("does not write into a buffer that cannot be written", function()
      vim.bo[buf].modifiable = false
      local stream = apply.stream(buf, 2, 3)
      stream.update({ "a" })
      assert.is_true(stream.stopped)
      assert.same(ORIGINAL, text_of(buf))
      stream.finish()
      assert.is_false(vim.bo[buf].modifiable)
    end)

    it("tells where the rows it holds are, for the lines hung under them", function()
      local stream = apply.stream(buf, 2, 3)
      assert.same({ 1, 2 }, { stream.range() })
      stream.update({ "a", "b", "c" })
      assert.same({ 1, 3 }, { stream.range() })
      stream.update({})
      assert.same({ 1, 1 }, { stream.range() })
      stream.finish()
    end)

    it("takes a range that runs to the end of the buffer", function()
      local stream = apply.stream(buf, 4, 5)
      stream.update({ "a" })
      stream.update({ "a", "b", "c" })
      stream.finish()
      assert.same({ "one", "two", "three", "a", "b", "c" }, text_of(buf))
    end)
  end)
end)

describe("inline headless request", function()
  local FIXTURE = vim.fn.fnamemodify("tests/fixtures/fake_claude.lua", ":p")
  local FAKE = { vim.v.progpath, "-l", FIXTURE }
  local KEYS_HINT = "accept <leader>aa · reject <leader>ad"

  local file, buf, record_file
  local opened, submit_text, notes
  local saved = {}

  local function stub(tbl, name, fn)
    table.insert(saved, { tbl, name, tbl[name] })
    tbl[name] = fn
  end

  -- The text under the code: the extmark's row, and what the lines say.
  local function shown()
    local found = vim.api.nvim_buf_get_extmarks(buf, lines.ns, 0, -1, { details = true })
    if #found == 0 then
      return nil
    end
    return found[1][2],
      vim.tbl_map(function(chunks)
        return chunks[1][1]
      end, found[1][4].virt_lines)
  end

  local function texts()
    local _, items = shown()
    return items
  end

  local function has(text)
    return vim.tbl_contains(texts() or {}, text)
  end

  local function wait_for(what, check)
    assert.is_true(
      vim.wait(5000, check, 10),
      what .. " never came; the lines say " .. vim.inspect(texts())
    )
  end

  local function wait_line(text)
    wait_for(text, function()
      return has(text)
    end)
  end

  -- Run the fake claude with `script`, and ask about lines 2-4.
  local function ask(text, script, line1, line2, mode)
    script = vim.tbl_extend("force", { record = record_file }, script or {})
    vim.fn.setenv("FAKE_CLAUDE", vim.json.encode(script))
    submit_text = text
    inline.ask({ line1 = line1 or 2, line2 = line2 or 4, mode = mode or "headless" })
  end

  -- Whether a request could be asked for now: the input opens, or it does not.
  local function free()
    local before = opened
    submit_text = nil
    inline.ask({ line1 = 1, line2 = 1, mode = "headless" })
    return opened > before
  end

  -- Wait for the request to be over. A line drawn from Claude's text is not
  -- that: the text arrives before the result, sometimes in a read of its own.
  local function wait_free()
    assert.is_true(vim.wait(3000, free, 10), "the request never let go")
  end

  local function recorded()
    assert.is_true(vim.wait(3000, function()
      return vim.uv.fs_stat(record_file) ~= nil
    end))
    return vim.json.decode(table.concat(vim.fn.readfile(record_file), "\n"))
  end

  local function prompt_sent()
    return vim.json.decode(recorded().stdin).message.content
  end

  before_each(function()
    config.setup({ inline = { headless = { cmd = FAKE } } })
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    file = dir .. "/net.lua"
    vim.fn.writefile(ORIGINAL, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    buf = vim.api.nvim_get_current_buf()
    record_file = vim.fn.tempname()
    opened, submit_text, notes = 0, nil, {}
    stub(input, "open", function(opts)
      opened = opened + 1
      if submit_text then
        opts.on_submit(submit_text)
      end
    end)
    stub(vim, "notify", function(msg, level)
      if not msg:find("^Attached to LSP") then
        table.insert(notes, { msg, level })
      end
    end)
  end)

  after_each(function()
    pcall(inline.clear, buf)
    for i = #saved, 1, -1 do
      local tbl, name, original = unpack(saved[i])
      tbl[name] = original
    end
    saved = {}
    vim.fn.setenv("FAKE_CLAUDE", vim.NIL)
    vim.diagnostic.reset()
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    vim.fn.delete(record_file)
    vim.fn.delete(vim.fn.fnamemodify(file, ":h"), "rf")
    config.setup({})
  end)

  describe("a review", function()
    it("leaves the buffer alone until you accept", function()
      ask("make it new", { events = { "EDIT\nnew line" } })
      wait_line(KEYS_HINT)
      assert.same(ORIGINAL, text_of(buf))
      assert.same({ { "new line", "ClaudeCodeInlineDiffAdd" } }, added(buf))
      assert.equals("▸ make it new", texts()[1])
      keys("<leader>aa")
      assert.same({ "one", "new line", "five" }, text_of(buf))
      vim.cmd("normal! u")
      assert.same(ORIGINAL, text_of(buf))
    end)

    it("is the default way an edit lands", function()
      assert.equals("review", config.options.inline.headless.apply)
    end)

    it("shows the new lines as they arrive, whole lines only", function()
      ask("make it new", { events = { "EDIT\nfir", "st\nsec" }, result = false, hang = true })
      wait_for("the first line", function()
        return #added(buf) == 1
      end)
      assert.same({ { "first", "ClaudeCodeInlineDiffAdd" } }, added(buf))
      assert.is_true(has("editing…"))
      assert.is_false(has(KEYS_HINT))
    end)

    it("draws the last line once the reply is whole, minus a trailing blank one", function()
      ask("make it new", { events = { "EDIT\nfirst\nsecond\n" } })
      wait_line(KEYS_HINT)
      assert.same({
        { "first", "ClaudeCodeInlineDiffAdd" },
        { "second", "ClaudeCodeInlineDiffAdd" },
      }, added(buf))
    end)

    it("shows a fenced edit without its fence", function()
      ask("make it new", { events = { "EDIT\n```lua\nfirst\n```" } })
      wait_line(KEYS_HINT)
      assert.same({ { "first", "ClaudeCodeInlineDiffAdd" } }, added(buf))
    end)

    it("does not accept an edit that is still arriving", function()
      ask("make it new", { events = { "EDIT\nfirst\nsec" }, result = false, hang = true })
      wait_for("the first line", function()
        return #added(buf) == 1
      end)
      keys("<leader>aa")
      assert.same(ORIGINAL, text_of(buf))
      assert.is_true(#notes > 0)
    end)

    it("is over when you reject it, and the request with it", function()
      ask("make it new", { events = { "EDIT\nfirst\nsecond\n" } })
      wait_line(KEYS_HINT)
      keys("<leader>ad")
      assert.same(ORIGINAL, text_of(buf))
      assert.same({}, marks(buf))
      assert.is_true(has("rejected"))
    end)

    it("says it was written, once accepted", function()
      ask("make it new", { events = { "EDIT\nfirst" } })
      wait_line(KEYS_HINT)
      keys("<leader>aa")
      assert.is_true(has("edited · u undoes it"))
    end)

    it("stops the request when you reject while it is still arriving", function()
      ask("make it new", { events = { "EDIT\nfirst\nsec" }, result = false, hang = true })
      wait_for("the first line", function()
        return #added(buf) == 1
      end)
      assert.is_false(free())
      keys("<leader>ad")
      assert.is_true(free())
    end)

    it("is replaced by the next request in the buffer, which rejects it", function()
      ask("make it new", { events = { "EDIT\nfirst" } })
      wait_line(KEYS_HINT)
      ask("something else", { events = { "ANSWER\nfine" }, result = false, hang = true })
      assert.same({}, marks(buf))
      assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>aa")))
    end)

    -- The review is over the lines Claude was sent, and only those: changed
    -- before the reply came, what it shows as replaced is not what Claude saw.
    it("is not made over lines you changed while Claude was thinking", function()
      ask("make it new", { events = { { pause = 600 }, "EDIT\nnew line\n" } })
      vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "three, mine" })
      wait_line("the lines changed since Claude was asked · nothing written")
      assert.same({ "one", "two", "three, mine", "four", "five" }, text_of(buf))
      assert.same({}, marks(buf))
      assert.equals(0, vim.tbl_count(buffer_maps(buf, "<leader>aa")))
      assert.is_true(free())
    end)

    it("is not made either when a line went in inside the range", function()
      ask("make it new", { events = { { pause = 600 }, "EDIT\nnew line\n" } })
      vim.api.nvim_buf_set_lines(buf, 2, 2, false, { "mine" })
      wait_line("the lines changed since Claude was asked · nothing written")
      assert.same({ "one", "two", "mine", "three", "four", "five" }, text_of(buf))
      assert.same({}, marks(buf))
      assert.is_true(free())
    end)

    it("marks the lines where the code is by then, not where it was asked about", function()
      ask("make it new", { events = { "EDIT\nfirst\n" } })
      -- Before the reply can come: the code has moved down a line.
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "top" })
      wait_line(KEYS_HINT)
      local first, last = highlighted(buf)
      assert.equals(2, first)
      assert.equals(4, last)
      keys("<leader>aa")
      assert.same({ "top", "one", "first", "five" }, text_of(buf))
    end)
  end)

  describe("a stream", function()
    before_each(function()
      config.setup({ inline = { headless = { cmd = FAKE, apply = "stream" } } })
    end)

    it("writes the line in, as one edit", function()
      ask("make it new", { events = { "EDIT\nnew line" } })
      wait_line("edited · u undoes it")
      assert.same({ "one", "new line", "five" }, text_of(buf))
      assert.same({}, marks(buf))
      vim.cmd("normal! u")
      assert.same(ORIGINAL, text_of(buf))
    end)

    it("writes whole lines while the reply arrives", function()
      ask("make it new", { events = { "EDIT\nfir", "st\nsec" }, result = false, hang = true })
      wait_for("the first line", function()
        return text_of(buf)[2] == "first"
      end)
      assert.same({ "one", "first", "five" }, text_of(buf))
      assert.is_true(has("editing…"))
      assert.is_false(vim.bo[buf].modifiable)
    end)

    it("keeps the lines under the code it writes", function()
      ask("make it new", { events = { "EDIT\na\nb\nc\nd\n" } })
      wait_line("edited · u undoes it")
      assert.same({ "one", "a", "b", "c", "d", "five" }, text_of(buf))
      assert.equals(4, (shown()))
      assert.same({ 1, 4 }, { lines.range(buf) })
    end)

    it("gives the buffer back when it is over", function()
      ask("make it new", { events = { "EDIT\nnew line" } })
      wait_line("edited · u undoes it")
      assert.is_true(vim.bo[buf].modifiable)
    end)

    it("stops, and says so, when the buffer is changed under it", function()
      ask("make it new", { events = { "EDIT\na\nb\n", { pause = 800 }, "c\nd\n" } })
      wait_for("the first lines", function()
        return text_of(buf)[2] == "a"
      end)
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "elsewhere" })
      wait_line("stopped: the buffer changed under the edit · u undoes what was written")
      assert.same({ "elsewhere", "a", "b", "five" }, text_of(buf))
      assert.is_true(vim.bo[buf].modifiable)
      assert.is_true(free())
    end)

    it("does not write over lines you changed while Claude was thinking", function()
      ask("make it new", { events = { "EDIT\n", { pause = 800 }, "new line\n" } })
      wait_line("editing…")
      vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "three, mine" })
      wait_line("the lines changed since Claude was asked · nothing written")
      assert.same({ "one", "two", "three, mine", "four", "five" }, text_of(buf))
      assert.is_true(vim.bo[buf].modifiable)
      assert.same({}, marks(buf))
      assert.is_true(free())
    end)

    it("says so as well when the reply is whole before the change is looked at", function()
      ask("make it new", { events = { "EDIT\n", { pause = 800 }, "new line" } })
      wait_line("editing…")
      vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "two, mine" })
      wait_line("the lines changed since Claude was asked · nothing written")
      assert.same({ "one", "two, mine", "three", "four", "five" }, text_of(buf))
      assert.is_true(free())
    end)

    it("goes on when only the code around the lines changed", function()
      ask("make it new", { events = { "EDIT\n", { pause = 800 }, "new line\n" } })
      wait_line("editing…")
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "top" })
      vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "bottom" })
      wait_line("edited · u undoes it")
      assert.same({ "top", "one", "new line", "five", "bottom" }, text_of(buf))
    end)

    it("shows what Claude did when its reply was an answer all along", function()
      ask("what is this", { events = { "ANSWER\nIt is fine." } })
      wait_line("Claude: It is fine.")
      assert.same(ORIGINAL, text_of(buf))
    end)

    it("is not made while the buffer is read-only, and says so", function()
      vim.bo[buf].modifiable = false
      ask("make it new", { events = { "EDIT\nnew line" } })
      wait_for("a word on it", function()
        for _, text in ipairs(texts() or {}) do
          if text:find("modifiable", 1, true) then
            return true
          end
        end
      end)
      assert.same(ORIGINAL, text_of(buf))
      assert.is_false(vim.bo[buf].modifiable)
    end)
  end)

  describe("an answer", function()
    it("shows the latest paragraph, on one line", function()
      ask("what is this", {
        events = { "ANSWER\nFirst one.\n\nSecond", " one,\nwrapped." },
        result = false,
        hang = true,
      })
      wait_line("Claude: Second one, wrapped.")
      assert.equals("▸ what is this", texts()[1])
    end)

    it("opens the whole answer in a float on <CR>, which q closes", function()
      ask("what is this", { events = { "ANSWER\nFirst one.\n\nSecond one." } })
      wait_line("Claude: Second one.")
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      local before = vim.api.nvim_list_wins()
      keys("<CR>")
      local float
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(win).relative ~= "" then
          float = win
        end
      end
      assert.truthy(float)
      assert.is_false(vim.tbl_contains(before, float))
      assert.same(
        { "First one.", "", "Second one." },
        vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(float), 0, -1, false)
      )
      assert.equals(float, vim.api.nvim_get_current_win())
      keys("q")
      assert.is_false(vim.api.nvim_win_is_valid(float))
    end)

    it("does not take <CR> from the code when there is no answer to open", function()
      ask("make it new", { events = { "EDIT\nfirst" } })
      wait_line(KEYS_HINT)
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      keys("<CR>")
      assert.equals(4, vim.api.nvim_win_get_cursor(0)[1])
    end)

    it("is the reply, whole, when it starts with neither word", function()
      ask("what is this", { events = { "It is fine." } })
      wait_line("Claude: It is fine.")
    end)

    it("is the raw text when the reply never got past its first word", function()
      ask("what is this", { events = { "EDIT" } })
      wait_line("Claude: EDIT")
      assert.same(ORIGINAL, text_of(buf))
    end)

    it("says there was no reply when there was nothing in it", function()
      ask("what is this", { events = {} })
      wait_line("no reply")
    end)
  end)

  describe("the request", function()
    it("shows the instruction at once, and that it is waiting", function()
      ask("add a retry", { result = false, hang = true })
      assert.same(
        { "▸ add a retry", "thinking… · :FloatingClaudeInline clear cancels" },
        texts()
      )
      assert.equals(3, (shown()))
    end)

    it("annotates the whole range, so <CR> acts anywhere in it", function()
      ask("add a retry", { result = false, hang = true })
      vim.api.nvim_win_set_cursor(0, { 2, 0 })
      assert.is_true(lines.at_cursor(buf))
    end)

    it("sends the selection, its surroundings and the instruction", function()
      config.setup({ inline = { headless = { cmd = FAKE, context_lines = 1 } } })
      ask("add a retry", { events = { "ANSWER\nok" } }, 3, 3)
      wait_line("Claude: ok")
      local prompt = prompt_sent()
      assert.truthy(prompt:find("Selection: lines 3-3", 1, true))
      assert.truthy(prompt:find("<selection>\nthree\n</selection>", 1, true))
      assert.truthy(
        prompt:find("<context>\ntwo\n[the selection goes here]\nfour\n</context>", 1, true)
      )
      assert.truthy(prompt:find("Instruction:\nadd a retry", 1, true))
      assert.truthy(prompt:find("Filetype: lua", 1, true))
      assert.truthy(prompt:find(vim.fn.fnamemodify(file, ":."), 1, true))
    end)

    it("sends forty lines either side by default", function()
      local many = {}
      for i = 1, 200 do
        many[i] = "line " .. i
      end
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, many)
      ask("add a retry", { events = { "ANSWER\nok" } }, 100, 100)
      wait_line("Claude: ok")
      local prompt = prompt_sent()
      assert.truthy(prompt:find("line 99\n[the selection goes here]\nline 101", 1, true))
      assert.truthy(prompt:find("<context>\nline 60\n", 1, true))
      assert.falsy(prompt:find("line 59\n", 1, true))
      assert.truthy(prompt:find("line 140\n</context>", 1, true))
      assert.falsy(prompt:find("line 141", 1, true))
    end)

    it("sends the diagnostics in the range, and only those", function()
      local ns = vim.api.nvim_create_namespace("task9-diagnostics")
      vim.diagnostic.set(ns, buf, {
        {
          lnum = 2,
          col = 4,
          message = "bad thing\nsecond line",
          severity = vim.diagnostic.severity.ERROR,
        },
        { lnum = 0, col = 0, message = "outside", severity = vim.diagnostic.severity.WARN },
      })
      ask("fix it", { events = { "ANSWER\nok" } })
      wait_line("Claude: ok")
      local prompt = prompt_sent()
      assert.truthy(
        prompt:find("Diagnostics in the selection:\n- 3:5 error: bad thing second line", 1, true)
      )
      assert.falsy(prompt:find("outside", 1, true))
    end)

    it("sends the buffer as it is, saved or not", function()
      vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "unsaved three" })
      ask("add a retry", { events = { "ANSWER\nok" } })
      wait_line("Claude: ok")
      assert.truthy(prompt_sent():find("unsaved three", 1, true))
      assert.is_true(vim.bo[buf].modified)
    end)

    it("goes by the range given backwards, and the cursor line", function()
      ask("add a retry", { events = { "ANSWER\nok" } }, 4, 2)
      wait_line("Claude: ok")
      assert.truthy(prompt_sent():find("Selection: lines 2-4", 1, true))
    end)

    it("runs claude with the model asked for", function()
      config.setup({ inline = { headless = { cmd = FAKE, model = "haiku" } } })
      ask("add a retry", { events = { "ANSWER\nok" } })
      wait_line("Claude: ok")
      local argv = recorded().argv
      local at
      for i, arg in ipairs(argv) do
        if arg == "--model" then
          at = i
        end
      end
      assert.truthy(at)
      assert.equals("haiku", argv[at + 1])
    end)
  end)

  -- Once nothing is pending -- the request over, no review waiting -- the
  -- lines go after inline.linger_ms, or at your first change to the buffer.
  describe("the lines, once nothing is pending", function()
    local function gone()
      return shown() == nil
    end

    -- A change of yours: TextChanged comes from the main loop, which a spec
    -- runs inside of, so it is fired here.
    local function edit()
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    end

    it("go after inline.linger_ms once an answer is in", function()
      config.setup({ inline = { linger_ms = 30, headless = { cmd = FAKE } } })
      ask("what is this?", { events = { "ANSWER\nA list." } })
      wait_line("Claude: A list.")
      assert.is_true(vim.wait(1000, gone, 10))
    end)

    it("stay while Claude is thinking, however long", function()
      config.setup({ inline = { linger_ms = 30, headless = { cmd = FAKE } } })
      ask("what is this?", { result = false, hang = true })
      assert.is_false(vim.wait(200, gone, 10))
      edit()
      assert.is_false(gone())
    end)

    it("stay while a review waits for you, and go once it is answered", function()
      config.setup({ inline = { linger_ms = 30, headless = { cmd = FAKE } } })
      ask("make it new", { events = { "EDIT\nnew line" } })
      wait_line(KEYS_HINT)
      assert.is_false(vim.wait(200, gone, 10))
      keys("<leader>aa")
      assert.is_true(has("edited · u undoes it"))
      assert.is_true(vim.wait(1000, gone, 10))
    end)

    it("are not taken down by the accept's own write, but by your next change", function()
      config.setup({ inline = { linger_ms = false, headless = { cmd = FAKE } } })
      ask("make it new", { events = { "EDIT\nnew line" } })
      wait_line(KEYS_HINT)
      keys("<leader>aa")
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_false(gone())
      edit()
      assert.is_true(gone())
    end)

    it("are not taken down by a stream's own writes, but by your next change", function()
      config.setup({
        inline = { linger_ms = false, headless = { cmd = FAKE, apply = "stream" } },
      })
      ask("make it new", { events = { "EDIT\na\nb\n" } })
      wait_line("edited · u undoes it")
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_false(gone())
      edit()
      assert.is_true(gone())
    end)

    it("are held again by the next request, which replaces a review", function()
      config.setup({ inline = { linger_ms = 50, headless = { cmd = FAKE } } })
      ask("what is this?", { events = { "ANSWER\nA list." } })
      wait_line("Claude: A list.")
      wait_free()
      ask("and this?", { result = false, hang = true })
      assert.is_false(vim.wait(250, gone, 10))
    end)
  end)

  describe("the lock", function()
    it("is held while the request runs, for either mode", function()
      ask("add a retry", { result = false, hang = true })
      notes, opened = {}, 0
      ask("and a timeout", { result = false, hang = true })
      assert.same({
        {
          "An inline request is already running · :FloatingClaudeInline clear cancels it",
          vim.log.levels.WARN,
        },
      }, notes)
      assert.equals(0, opened)
      notes = {}
      ask("and a timeout", nil, nil, nil, "session")
      assert.same({
        {
          "An inline request is already running · :FloatingClaudeInline clear cancels it",
          vim.log.levels.WARN,
        },
      }, notes)
    end)

    it("is let go of when the reply is done", function()
      ask("what is this", { events = { "ANSWER\nfine" } })
      wait_line("Claude: fine")
      wait_free()
    end)

    it("is let go of when the request fails, and the lines say why", function()
      ask("what is this", { result = false, stderr = "API Error: nope", exit = 1 })
      wait_line("Claude: API Error: nope")
      assert.is_true(free())
    end)

    it("is let go of when claude cannot be run, and the lines say so", function()
      config.setup({ inline = { headless = { cmd = { "/nonexistent/claude" } } } })
      ask("what is this", {})
      wait_line("Claude: cannot run /nonexistent/claude")
      assert.is_true(free())
    end)

    it("is let go of when the command cannot even be started", function()
      -- A string, not a list: the process module throws on it.
      config.options.inline.headless.cmd = "claude"
      ask("what is this", {})
      local text
      wait_for("a word on it", function()
        for _, line in ipairs(texts() or {}) do
          if line:find("^Claude: cannot start the request") then
            text = line
            return true
          end
        end
      end)
      assert.truthy(text)
      assert.is_true(free())
    end)

    it("is let go of with a review still waiting for you", function()
      ask("make it new", { events = { "EDIT\nfirst" } })
      wait_line(KEYS_HINT)
      assert.is_true(free())
    end)

    it("is let go of when the lines are cleared, which stops the request", function()
      ask("add a retry", { result = false, hang = true })
      assert.is_false(free())
      inline.clear(buf)
      assert.is_nil(shown())
      assert.is_true(free())
    end)

    it("is let go of for good: a request cleared does not come back to the lines", function()
      ask("add a retry", { events = { "ANSWER\nlate" }, result = false, hang = true })
      inline.clear(buf)
      vim.wait(300)
      assert.is_nil(shown())
    end)

    it("is let go of at VimLeavePre, which stops the request", function()
      ask("add a retry", { result = false, hang = true })
      assert.is_false(free())
      vim.api.nvim_exec_autocmds("VimLeavePre", {})
      assert.is_true(free())
    end)

    it("is let go of when the buffer is wiped", function()
      ask("add a retry", { events = { "ANSWER\nlate" }, result = false, hang = true })
      local other = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_set_current_buf(other)
      vim.api.nvim_buf_delete(buf, { force = true })
      vim.wait(300)
      assert.is_true(free())
      vim.api.nvim_buf_delete(other, { force = true })
    end)

    it("is not let go of when Claude's job exits", function()
      ask("add a retry", { result = false, hang = true })
      inline.claude_exited()
      assert.is_false(free())
      assert.equals("thinking… · :FloatingClaudeInline clear cancels", texts()[2])
    end)
  end)

  describe("the mode", function()
    it("is inline.mode when none is asked for", function()
      config.setup({ inline = { mode = "headless", headless = { cmd = FAKE } } })
      vim.fn.setenv("FAKE_CLAUDE", vim.json.encode({ events = { "ANSWER\nheadless" } }))
      submit_text = "what is this"
      inline.ask({ line1 = 2, line2 = 4 })
      wait_line("Claude: headless")
    end)

    it("is overridden for one request", function()
      config.setup({ inline = { mode = "session", headless = { cmd = FAKE } } })
      ask("what is this", { events = { "ANSWER\nheadless" } })
      wait_line("Claude: headless")
    end)

    describe("with no session to take it (inline.fallback)", function()
      local NO_SESSION = "no Claude session · asked a separate claude -p"

      before_each(function()
        config.setup({ inline = { mode = "session", headless = { cmd = FAKE } } })
      end)

      it("goes to a claude -p when asked on the key, and says why", function()
        vim.fn.setenv("FAKE_CLAUDE", vim.json.encode({ events = { "ANSWER\nfell back" } }))
        submit_text = "what is this"
        inline.ask({ line1 = 2, line2 = 4 })
        wait_line("Claude: fell back")
        assert.same({ "▸ what is this", "Claude: fell back", NO_SESSION }, texts())
        assert.same({}, notes)
      end)

      it("lands an edit as a review, as :FloatingClaudeInline headless does", function()
        vim.fn.setenv("FAKE_CLAUDE", vim.json.encode({ events = { "EDIT\nnew line" } }))
        submit_text = "make it new"
        inline.ask({ line1 = 2, line2 = 4 })
        wait_line(KEYS_HINT)
        assert.same(ORIGINAL, text_of(buf))
        assert.same({ "▸ make it new", KEYS_HINT, NO_SESSION }, texts())
        keys("<leader>aa")
        assert.same({ "one", "new line", "five" }, text_of(buf))
        vim.cmd("normal! u")
      end)

      it("goes all the same when the command cannot run, and fails on the lines", function()
        -- What :checkhealth warns of: the request is not refused, it fails.
        config.setup({
          inline = { mode = "session", headless = { cmd = { "/nonexistent/claude" } } },
        })
        submit_text = "what is this"
        inline.ask({ line1 = 2, line2 = 4 })
        wait_line("Claude: cannot run /nonexistent/claude")
        assert.same(
          { "▸ what is this", "Claude: cannot run /nonexistent/claude", NO_SESSION },
          texts()
        )
        assert.same({}, notes)
      end)

      it("is refused, with the reason, when session mode was asked for", function()
        submit_text = "what is this"
        inline.ask({ line1 = 2, line2 = 4, mode = "session" })
        assert.same(
          { { "Claude isn't running · start it with :ClaudeCode", vim.log.levels.WARN } },
          notes
        )
        assert.equals(0, opened)
        assert.is_nil(shown())
      end)

      it("is refused, with the reason, with fallback = false", function()
        config.setup({ inline = { fallback = false, headless = { cmd = FAKE } } })
        submit_text = "what is this"
        inline.ask({ line1 = 2, line2 = 4 })
        assert.same(
          { { "Claude isn't running · start it with :ClaudeCode", vim.log.levels.WARN } },
          notes
        )
        assert.equals(0, opened)
        assert.is_nil(shown())
      end)
    end)

    it("needs no Claude in the float, no hooks and no claudecode.nvim", function()
      assert.is_false(require("floating-claude").is_running())
      ask("what is this", { events = { "ANSWER\nfine" } })
      wait_line("Claude: fine")
      assert.same({}, notes)
    end)
  end)
end)
