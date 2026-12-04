-- The input under the code: a float anchored to a buffer row that takes an
-- instruction, grows with it, and hands it back on <CR>.

local config = require("floating-claude.config")
local input = require("floating-claude.inline.input")

local function keys(text)
  vim.api.nvim_feedkeys(vim.keycode(text), "x", false)
end

-- `startinsert` takes hold once the command that ran it is over, and the keys
-- fed in one call are one long command: the first would be read in normal
-- mode. An empty `:` command first ends one, and insert mode starts for the
-- rest. (feedkeys() ends insert mode again when its keys run out, so each
-- call types in its own session: later ones begin with `A`.)
local function typed(text)
  vim.api.nvim_feedkeys(vim.keycode(":<CR>" .. text), "x", false)
end

-- What typing would have fired by the time you see the result: feedkeys() runs
-- its keys as one command and never gets to the redraw that triggers it.
local function changed()
  vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
end

local function floats()
  return vim.tbl_filter(function(win)
    return vim.api.nvim_win_get_config(win).relative ~= ""
  end, vim.api.nvim_list_wins())
end

local function closed(win)
  return vim.wait(500, function()
    return not vim.api.nvim_win_is_valid(win)
  end)
end

describe("inline input", function()
  local origin, buf, calls

  local function open(opts)
    -- This test's own record: an input an earlier test left to be closed
    -- reports to its test's, not this one's.
    local mine = calls
    return input.open(vim.tbl_extend("force", {
      win = origin,
      row = 2,
      on_submit = function(text)
        table.insert(mine.submitted, text)
      end,
      on_cancel = function()
        mine.cancelled = mine.cancelled + 1
      end,
    }, opts or {}))
  end

  before_each(function()
    config.setup({})
    calls = { submitted = {}, cancelled = 0 }
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three", "four" })
    vim.api.nvim_set_current_buf(buf)
    origin = vim.api.nvim_get_current_win()
  end)

  after_each(function()
    vim.cmd("stopinsert")
    for _, win in ipairs(floats()) do
      pcall(vim.api.nvim_win_close, win, true)
    end
    vim.api.nvim_set_current_win(origin)
    vim.api.nvim_buf_delete(buf, { force = true })
    config.setup({})
  end)

  it("opens a float anchored under the row, as wide as the text area", function()
    local win = open()
    local cfg = vim.api.nvim_win_get_config(win)
    assert.equals("win", cfg.relative)
    assert.equals(origin, cfg.win)
    assert.same({ 2, 0 }, cfg.bufpos)
    assert.equals(win, vim.api.nvim_get_current_win())
    local info = vim.fn.getwininfo(origin)[1]
    -- The border is part of what has to fit.
    assert.equals(info.width - info.textoff, cfg.width + 2)
    assert.equals(1, cfg.height)
  end)

  it("is narrower when the text area is", function()
    vim.wo[origin].number = true
    local win = open()
    local info = vim.fn.getwininfo(origin)[1]
    assert.equals(info.width - info.textoff, vim.api.nvim_win_get_config(win).width + 2)
    vim.wo[origin].number = false
  end)

  it("sits right under a line that wraps over several rows", function()
    local long = string.rep("word ", 50)
    vim.api.nvim_buf_set_lines(buf, 2, 3, false, { long })
    local rows = vim.api.nvim_win_text_height(origin, { start_row = 2, end_row = 2 }).all
    assert.is_true(rows > 1, "the fixture line does not wrap")
    local win = open()
    assert.equals(rows, vim.api.nvim_win_get_config(win).row)
  end)

  it("hands back what you type on <CR>, and closes", function()
    local win = open()
    typed("hello<CR>")
    assert.same({ "hello" }, calls.submitted)
    assert.equals(0, calls.cancelled)
    assert.is_true(closed(win))
    assert.equals(origin, vim.api.nvim_get_current_win())
    assert.equals("n", vim.api.nvim_get_mode().mode)
  end)

  it("trims what it hands back", function()
    open()
    typed("  hello there  <CR>")
    assert.same({ "hello there" }, calls.submitted)
  end)

  it("takes <CR> in normal mode too", function()
    open()
    typed("hello<Esc><CR>")
    assert.same({ "hello" }, calls.submitted)
  end)

  it("makes a new line on <C-j>, and on <S-CR>", function()
    local win = open()
    typed("one<C-j>two<S-CR>three")
    changed()
    assert.same({ "one", "two", "three" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    assert.equals(3, vim.api.nvim_win_get_height(win))
    keys("<CR>")
    assert.same({ "one\ntwo\nthree" }, calls.submitted)
  end)

  it("grows to the text, up to max_input_height", function()
    config.setup({ inline = { max_input_height = 6 } })
    local win = open()
    typed("a<C-j>b")
    changed()
    assert.equals(2, vim.api.nvim_win_get_height(win))
    keys("A<C-j>c")
    changed()
    assert.equals(3, vim.api.nvim_win_get_height(win))
    for _ = 1, 10 do
      keys("A<C-j>x")
    end
    changed()
    assert.equals(6, vim.api.nvim_win_get_height(win))
  end)

  it("honours another max_input_height", function()
    config.setup({ inline = { max_input_height = 2 } })
    local win = open()
    typed("a<C-j>b<C-j>c<C-j>d")
    changed()
    assert.equals(2, vim.api.nvim_win_get_height(win))
  end)

  it("grows for text that wraps, and shrinks back", function()
    local win = open()
    local width = vim.api.nvim_win_get_width(win)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { string.rep("x", width * 2 + 1) })
    vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
    assert.equals(3, vim.api.nvim_win_get_height(win))
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x" })
    vim.api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
    assert.equals(1, vim.api.nvim_win_get_height(win))
  end)

  it("cancels on an empty <CR>", function()
    local win = open()
    typed("<CR>")
    assert.same({}, calls.submitted)
    assert.equals(1, calls.cancelled)
    assert.is_true(closed(win))
  end)

  it("cancels on a <CR> with only blanks", function()
    open()
    typed("   <C-j>  <CR>")
    assert.same({}, calls.submitted)
    assert.equals(1, calls.cancelled)
  end)

  it("cancels on <Esc> in normal mode", function()
    local win = open()
    typed("draft<Esc>")
    assert.equals(0, calls.cancelled, "the first <Esc> only leaves insert mode")
    assert.is_true(vim.api.nvim_win_is_valid(win))
    keys("<Esc>")
    assert.same({}, calls.submitted)
    assert.equals(1, calls.cancelled)
    assert.is_true(closed(win))
  end)

  it("cancels on q in normal mode", function()
    local win = open()
    typed("draft<Esc>q")
    assert.same({}, calls.submitted)
    assert.equals(1, calls.cancelled)
    assert.is_true(closed(win))
  end)

  it("types q as q in insert mode", function()
    open()
    typed("quick")
    assert.same({ "quick" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
    assert.equals(0, calls.cancelled)
  end)

  it("closes, and cancels, when you leave it", function()
    local win = open()
    typed("draft")
    vim.api.nvim_set_current_win(origin)
    assert.is_true(closed(win))
    assert.same({}, calls.submitted)
    assert.equals(1, calls.cancelled)
  end)

  it("reports the end of one input once", function()
    local win = open()
    typed("hello<CR>")
    assert.is_true(closed(win))
    vim.wait(50)
    assert.equals(1, #calls.submitted)
    assert.equals(0, calls.cancelled)
  end)

  it("works without an on_cancel", function()
    local win = input.open({ win = origin, row = 2, on_submit = function() end })
    assert.has_no.errors(function()
      typed("<CR>")
    end)
    assert.is_true(closed(win))
  end)

  describe("the title", function()
    local function title_of(win)
      local title = vim.api.nvim_win_get_config(win).title
      return title and title[1][1]
    end

    it("is the one it was given, centred, on the border it has always had", function()
      local win = open({ title = " Claude Code - Inline (Session) " })
      local cfg = vim.api.nvim_win_get_config(win)
      assert.equals(" Claude Code - Inline (Session) ", title_of(win))
      assert.equals("center", cfg.title_pos)
      -- The look is the same apart from the title: a rounded border.
      assert.equals("╭", cfg.border[1])
      assert.equals(1, cfg.height)
    end)

    it("has none when it is given none", function()
      local win = open()
      assert.is_nil(title_of(win))
      assert.equals("╭", vim.api.nvim_win_get_config(win).border[1])
    end)

    it("is drawn in FloatTitle, as the float's is: no group of its own", function()
      local win = open({ title = " Claude Code - Inline (Session) " })
      -- A chunk without a group is drawn in the border's title group.
      assert.is_nil(vim.api.nvim_win_get_config(win).title[1][2])
    end)

    it("asks a function for it when it opens", function()
      local win = open({
        title = function()
          return " from a function "
        end,
      })
      assert.equals(" from a function ", title_of(win))
    end)

    it("follows the function while the input is open, on each change to the text", function()
      local now = " one "
      local win = open({
        title = function()
          return now
        end,
      })
      typed("a")
      now = " two "
      assert.equals(" one ", title_of(win), "the title changed without a reason to look")
      changed()
      assert.equals(" two ", title_of(win))
      now = " three "
      changed()
      assert.equals(" three ", title_of(win))
    end)

    it("moves nothing else when it follows", function()
      local now = " one "
      local win = open({
        title = function()
          return now
        end,
      })
      local before = vim.api.nvim_win_get_config(win)
      typed("a<C-j>b")
      now = " two "
      changed()
      local after = vim.api.nvim_win_get_config(win)
      assert.same(before.bufpos, after.bufpos)
      assert.equals(before.row, after.row)
      assert.equals(before.width, after.width)
      assert.equals("center", after.title_pos)
      assert.equals(2, after.height, "the height follows the text, not the title")
    end)

    it("leaves it alone when the function says the same", function()
      local win = open({
        title = function()
          return " same "
        end,
      })
      local set = vim.api.nvim_win_set_config
      local calls = 0
      vim.api.nvim_win_set_config = function(...)
        calls = calls + 1
        return set(...)
      end
      typed("a")
      changed()
      changed()
      vim.api.nvim_win_set_config = set
      -- The height is not set through set_config, and the title did not change:
      -- nothing to set.
      assert.equals(0, calls)
      assert.equals(" same ", title_of(win))
    end)

    it("is not looked for once the input is over", function()
      local asked = 0
      local win = open({
        title = function()
          asked = asked + 1
          return " x "
        end,
      })
      local at = vim.api.nvim_win_get_buf(win)
      typed("hello<CR>")
      assert.is_true(closed(win))
      -- The input's buffer is wiped with its window, and its autocmds with it:
      -- there is nothing left to fire a TextChangedI on, or to ask for a title.
      assert.is_false(vim.api.nvim_buf_is_valid(at))
      assert.same(
        {},
        vim.tbl_filter(function(autocmd)
          return autocmd.buffer == at
        end, vim.api.nvim_get_autocmds({ group = "FloatingClaudeInlineInput" }))
      )
      local before = asked
      assert.has_no.errors(function()
        vim.api.nvim_exec_autocmds("TextChangedI", { buffer = buf })
      end)
      assert.equals(before, asked)
    end)

    it("is placed where the float's title is: float.title_pos", function()
      config.setup({ float = { title_pos = "left" } })
      local now = " one "
      local win = open({
        title = function()
          return now
        end,
      })
      assert.equals("left", vim.api.nvim_win_get_config(win).title_pos)
      now = " two "
      changed()
      assert.equals(" two ", title_of(win))
      assert.equals("left", vim.api.nvim_win_get_config(win).title_pos)
    end)

    it("is centred, as the float's is by default", function()
      local win = open({ title = " x " })
      assert.equals("center", vim.api.nvim_win_get_config(win).title_pos)
    end)
  end)

  describe("the prompt", function()
    local GLYPH = "❯ "

    local function marks(win)
      local at = vim.api.nvim_win_get_buf(win)
      return vim.tbl_map(
        function(mark)
          return {
            row = mark[2],
            col = mark[3],
            text = mark[4].virt_text[1][1],
            hl = mark[4].virt_text[1][2],
            pos = mark[4].virt_text_pos,
          }
        end,
        vim.api.nvim_buf_get_extmarks(
          at,
          vim.api.nvim_create_namespace("FloatingClaudeInlineInput"),
          0,
          -1,
          { details = true }
        )
      )
    end

    it("starts the input, as virtual text in the first row", function()
      local win = open()
      assert.same(
        { { row = 0, col = 0, text = GLYPH, hl = "FloatingClaudeInputPrompt", pos = "inline" } },
        marks(win)
      )
      -- Display only: the buffer is empty.
      assert.same({ "" }, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false))
    end)

    it("is drawn in a group of its own, linked to Comment unless a colourscheme says", function()
      open()
      local hl = vim.api.nvim_get_hl(0, { name = "FloatingClaudeInputPrompt", link = true })
      assert.equals("Comment", hl.link)
    end)

    it("is never part of what is submitted", function()
      local win = open()
      typed("hello<C-j>there<CR>")
      assert.same({ "hello\nthere" }, calls.submitted)
      assert.is_nil(calls.submitted[1]:find("❯", 1, true))
      assert.is_true(closed(win))
    end)

    it("is not in the buffer either, so a motion over the first line never meets it", function()
      local win = open()
      typed("hello")
      local text = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
      assert.same({ "hello" }, text)
    end)

    it("stays at the start of the line when you type at the start of it", function()
      local win = open()
      typed("world")
      keys("0ihello ")
      changed()
      assert.same(
        { { row = 0, col = 0, text = GLYPH } },
        vim.tbl_map(function(mark)
          return { row = mark.row, col = mark.col, text = mark.text }
        end, marks(win))
      )
    end)

    it("pads the lines after it as wide, so they sit under the text", function()
      local win = open()
      typed("one<C-j>two<C-j>three")
      changed()
      assert.same(
        { GLYPH, "  ", "  " },
        vim.tbl_map(function(mark)
          return mark.text
        end, marks(win))
      )
      assert.same(
        { 0, 1, 2 },
        vim.tbl_map(function(mark)
          return mark.row
        end, marks(win))
      )
      -- Only the first of them is the prompt.
      assert.same(
        { "FloatingClaudeInputPrompt" },
        vim.tbl_filter(
          function(hl)
            return hl
          end,
          vim.tbl_map(function(mark)
            return mark.hl
          end, marks(win))
        )
      )
    end)

    it("is put back when the first line is replaced", function()
      local win = open()
      typed("one<C-j>two")
      changed()
      local at = vim.api.nvim_win_get_buf(win)
      vim.api.nvim_buf_set_lines(at, 0, -1, false, { "x" })
      changed()
      assert.same(
        { { 0, GLYPH } },
        vim.tbl_map(function(mark)
          return { mark.row, mark.text }
        end, marks(win))
      )
    end)

    it("is put back when the first line is deleted", function()
      local win = open()
      typed("one<C-j>two<C-j>three")
      changed()
      local at = vim.api.nvim_win_get_buf(win)
      vim.api.nvim_buf_set_lines(at, 0, 1, false, {})
      changed()
      assert.same(
        { { 0, GLYPH }, { 1, "  " } },
        vim.tbl_map(function(mark)
          return { mark.row, mark.text }
        end, marks(win))
      )
    end)

    it("drops the padding of a line that is gone, and the line count follows", function()
      local win = open()
      typed("one<C-j>two<C-j>three")
      changed()
      local at = vim.api.nvim_win_get_buf(win)
      vim.api.nvim_buf_set_lines(at, 0, -1, false, { "" })
      changed()
      assert.equals(1, #marks(win))
      assert.equals(GLYPH, marks(win)[1].text)
    end)

    it("does not draw twice when nothing changed", function()
      local win = open()
      local before = vim.api.nvim_buf_get_extmarks(
        vim.api.nvim_win_get_buf(win),
        vim.api.nvim_create_namespace("FloatingClaudeInlineInput"),
        0,
        -1,
        {}
      )
      typed("a")
      changed()
      changed()
      local after = vim.api.nvim_buf_get_extmarks(
        vim.api.nvim_win_get_buf(win),
        vim.api.nvim_create_namespace("FloatingClaudeInlineInput"),
        0,
        -1,
        {}
      )
      assert.same(before[1][1], after[1][1], "the mark was drawn again for nothing")
    end)

    describe("and the height", function()
      -- The first row has two columns less than the window, for the prompt; a
      -- row after it has two less too, for the padding.
      local function with_text(win, length)
        vim.api.nvim_buf_set_lines(
          vim.api.nvim_win_get_buf(win),
          0,
          -1,
          false,
          { string.rep("x", length) }
        )
        changed()
        return vim.api.nvim_win_get_height(win)
      end

      it("counts the prompt: a line as wide as the window wraps", function()
        local win = open()
        local width = vim.api.nvim_win_get_width(win)
        assert.equals(1, with_text(win, width - 2))
        assert.equals(2, with_text(win, width - 1))
        assert.equals(1, with_text(win, 1))
      end)

      it("counts what a wrapped row gives up to sit under the text", function()
        local win = open()
        local row = vim.api.nvim_win_get_width(win) - 2
        assert.equals(2, with_text(win, row * 2))
        assert.equals(3, with_text(win, row * 2 + 1))
        assert.equals(3, with_text(win, row * 3))
        assert.equals(4, with_text(win, row * 3 + 1))
      end)

      it("indents a wrapped row by the prompt's width", function()
        local win = open()
        assert.equals("  ", vim.wo[win].showbreak)
      end)

      it("grows by a row for a line after the first, as before", function()
        local win = open()
        typed("a<C-j>b<C-j>c")
        changed()
        assert.equals(3, vim.api.nvim_win_get_height(win))
      end)

      it("still stops at max_input_height", function()
        config.setup({ inline = { max_input_height = 3 } })
        local win = open()
        local row = vim.api.nvim_win_get_width(win) - 2
        assert.equals(3, with_text(win, row * 5))
      end)
    end)
  end)

  -- A new line moves the cursor off what a window of the old height shows, and
  -- the redraw scrolls to it; growing the window to hold the text does not
  -- scroll back by itself.
  describe("the view", function()
    local function view(win)
      return vim.fn.getwininfo(win)[1].topline,
        vim.api.nvim_win_call(win, vim.fn.winsaveview).skipcol
    end

    it("shows the first line again once the window has grown to hold the text", function()
      local win = open()
      local at = vim.api.nvim_win_get_buf(win)
      vim.api.nvim_buf_set_lines(at, 0, -1, false, { "short", "second" })
      vim.api.nvim_win_set_cursor(win, { 2, 2 })
      vim.cmd("redraw")
      assert.equals(1, vim.api.nvim_win_get_height(win))
      assert.equals(2, (view(win)), "the fixture did not scroll")
      changed()
      assert.equals(2, vim.api.nvim_win_get_height(win))
      assert.equals(1, (view(win)))
    end)

    it("does the same as you type: a line, <C-j>, another", function()
      local win = open()
      typed("short<C-j>second<C-j>third")
      vim.cmd("redraw")
      changed()
      assert.equals(3, vim.api.nvim_win_get_height(win))
      assert.equals(1, (view(win)))
    end)

    it("shows the first line again when it is the first line that wraps", function()
      local win = open()
      local at = vim.api.nvim_win_get_buf(win)
      local row = vim.api.nvim_win_get_width(win) - 2
      vim.api.nvim_buf_set_lines(at, 0, -1, false, { string.rep("x", row * 2 + 1), "second" })
      vim.api.nvim_win_set_cursor(win, { 2, 2 })
      vim.cmd("redraw")
      assert.equals(2, (view(win)), "the fixture did not scroll")
      changed()
      assert.equals(4, vim.api.nvim_win_get_height(win))
      assert.equals(1, (view(win)))
    end)

    it("is not scrolled into a line that wraps, once there is room for all of it", function()
      local win = open()
      local at = vim.api.nvim_win_get_buf(win)
      local row = vim.api.nvim_win_get_width(win) - 2
      vim.api.nvim_buf_set_lines(at, 0, -1, false, { string.rep("x", row * 2 + 1) })
      vim.api.nvim_win_set_cursor(win, { 1, row * 2 })
      vim.cmd("redraw")
      local _, skipped = view(win)
      assert.is_true(skipped > 0, "the fixture did not scroll into the line")
      changed()
      assert.equals(3, vim.api.nvim_win_get_height(win))
      local top, skip = view(win)
      assert.equals(1, top)
      assert.equals(0, skip)
    end)

    it("still scrolls with the cursor past max_input_height", function()
      config.setup({ inline = { max_input_height = 2 } })
      local win = open()
      local at = vim.api.nvim_win_get_buf(win)
      vim.api.nvim_buf_set_lines(at, 0, -1, false, { "a", "b", "c", "d", "e" })
      vim.api.nvim_win_set_cursor(win, { 5, 0 })
      vim.cmd("redraw")
      changed()
      assert.equals(2, vim.api.nvim_win_get_height(win))
      assert.is_true((view(win)) > 1, "the cursor is out of sight")
    end)

    it("leaves the cursor where it was", function()
      local win = open()
      local at = vim.api.nvim_win_get_buf(win)
      vim.api.nvim_buf_set_lines(at, 0, -1, false, { "short", "second" })
      vim.api.nvim_win_set_cursor(win, { 2, 2 })
      vim.cmd("redraw")
      changed()
      assert.same({ 2, 2 }, vim.api.nvim_win_get_cursor(win))
    end)
  end)

  -- Claude's float is a terminal, where 'guicursor' gives the cursor its `t`
  -- look (Claude Code sets no shape of its own); the input is in insert mode,
  -- which has another. While the input is open, insert mode looks like the float.
  describe("the cursor", function()
    local DEFAULT =
      "n-v-c-sm:block,i-ci-ve:ver25,r-cr-o:hor20,t:block-blinkon500-blinkoff500-TermCursor"
    local saved

    before_each(function()
      saved = vim.o.guicursor
      vim.o.guicursor = DEFAULT
    end)

    after_each(function()
      vim.o.guicursor = saved
    end)

    describe("terminal_look", function()
      it("gives insert mode the terminal's look, blinking and all, after what is there", function()
        assert.equals(
          DEFAULT .. ",i:blinkon0-block-blinkon500-blinkoff500-TermCursor",
          input.terminal_look(DEFAULT)
        )
      end)

      it("takes in what an `a` entry gives every mode, the terminal's too, in order", function()
        local gcr = "a:blinkon100,i:ver25,t:block-TermCursor"
        assert.equals(gcr .. ",i:blinkon0-blinkon100-block-TermCursor", input.terminal_look(gcr))
      end)

      it("turns blinking off when the terminal's cursor does not blink", function()
        local gcr = "i:ver25-blinkon300,t:block"
        assert.equals(gcr .. ",i:blinkon0-block", input.terminal_look(gcr))
      end)

      it("finds the terminal in a mode list it shares", function()
        local gcr = "n-t:hor20,i:ver25"
        assert.equals(gcr .. ",i:blinkon0-hor20", input.terminal_look(gcr))
      end)

      it("is nil when nothing is said of the terminal, or 'guicursor' is empty", function()
        assert.is_nil(input.terminal_look("n-v-c:block,i:ver25"))
        assert.is_nil(input.terminal_look(""))
      end)
    end)

    it("looks like the float's while the input is open", function()
      open()
      assert.equals(input.terminal_look(DEFAULT), vim.o.guicursor)
    end)

    it("is put back when the input is sent", function()
      local win = open()
      typed("hello<CR>")
      assert.is_true(closed(win))
      assert.equals(DEFAULT, vim.o.guicursor)
    end)

    it("is put back when the input is cancelled", function()
      local win = open()
      typed("<Esc>q")
      assert.is_true(closed(win))
      assert.equals(DEFAULT, vim.o.guicursor)
    end)

    it("is put back when you leave the input for another window", function()
      local win = open()
      vim.api.nvim_set_current_win(origin)
      assert.is_true(closed(win))
      assert.equals(DEFAULT, vim.o.guicursor)
    end)

    it("is left as it is when something else changed it while the input was open", function()
      local win = open()
      vim.o.guicursor = "a:block"
      typed("hello<CR>")
      assert.is_true(closed(win))
      assert.equals("a:block", vim.o.guicursor)
    end)

    it("is put back as it was before the first input when a second replaces it", function()
      local first = open()
      local second = open()
      assert.is_true(closed(first))
      assert.equals(input.terminal_look(DEFAULT), vim.o.guicursor)
      typed("<Esc>q")
      assert.is_true(closed(second))
      assert.equals(DEFAULT, vim.o.guicursor)
    end)

    it("is not touched when 'guicursor' says nothing of the terminal", function()
      vim.o.guicursor = "n-v-c:block,i:ver25"
      local win = open()
      assert.equals("n-v-c:block,i:ver25", vim.o.guicursor)
      typed("<Esc>q")
      assert.is_true(closed(win))
      assert.equals("n-v-c:block,i:ver25", vim.o.guicursor)
    end)
  end)

  it("leaves no buffer behind", function()
    local before = #vim.api.nvim_list_bufs()
    local win = open()
    typed("hello<CR>")
    assert.is_true(closed(win))
    assert.equals(before, #vim.api.nvim_list_bufs())
  end)
end)
