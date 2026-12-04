-- The input under the code: a small float, anchored to a buffer row, where
-- you type what to ask Claude.
--
-- It is a float over the window rather than a prompt() or a cmdline so it sits
-- where the code is, takes more than one line, and leaves the buffer alone.
-- It is one row high while you type one row, grows with what you type -- a
-- line that wraps, a new line -- up to `inline.max_input_height`, and scrolls
-- after that. <CR> hands the text back; <S-CR> and <C-j> add a line instead
-- (<S-CR> only reaches Neovim from a terminal that tells it apart from <CR>,
-- so <C-j> is the one that always works).
--
-- It starts with a `❯`, as Claude Code's own input box does. That is virtual
-- text, so none of it is ever in what you submit: an inline mark at the start of
-- the first row, and a blank of the same width at the start of each row after
-- it, which `showbreak` repeats for the rows a long line wraps into. The text
-- lines up under itself, and `nvim_win_text_height` counts the prompt's columns
-- when the input is sized.
--
-- Its cursor is the float's. Claude's float is a terminal, and 'guicursor' gives
-- a terminal its own look (`t`, a blinking block out of the box) -- Claude Code
-- sets no shape of its own -- while the input is in insert mode, which has
-- another (a thin bar). So while the input is open, insert mode is given the
-- terminal's look, and 'guicursor' is put back when it closes.

local config = require("floating-claude.config")
local highlights = require("floating-claude.highlights")

local M = {}

local PROMPT = "❯ "
local PADDING = (" "):rep(vim.fn.strdisplaywidth(PROMPT))
local PROMPT_HL = "FloatingClaudeInputPrompt"
-- Where the float puts its title, `float.title_pos` ("center" unless you said).
local function title_pos()
  return config.options.float.title_pos or "center"
end

local ns = vim.api.nvim_create_namespace("FloatingClaudeInlineInput")

local function valid(win)
  return win and vim.api.nvim_win_is_valid(win)
end

--- 'guicursor' with insert mode made to look as a terminal does: an entry for
--- `i` added at the end, made of what the entries for `t` and for every mode
--- (`a`) say, in their order, so that the later wins as it does for the
--- terminal. Blinking is turned off first, for the terminal's cursor blinks
--- only if those entries say so. nil when they say nothing of the terminal, or
--- 'guicursor' is empty: there is no look to take.
---@param guicursor string
---@return string|nil
function M.terminal_look(guicursor)
  local args, said = { "blinkon0" }, false
  for part in vim.gsplit(guicursor, ",", { plain = true, trimempty = true }) do
    local modes, list = part:match("^([^:]+):(.+)$")
    if modes then
      local is_t, is_a = false, false
      for mode in vim.gsplit(modes, "-", { plain = true }) do
        is_t = is_t or mode == "t"
        is_a = is_a or mode == "a"
      end
      if is_t or is_a then
        said = said or is_t
        table.insert(args, list)
      end
    end
  end
  if not said then
    return nil
  end
  return guicursor .. ",i:" .. table.concat(args, "-")
end

-- The hold on 'guicursor': what it was before the input changed it, what the
-- input made it, and the input that holds it. One input replaces another, which
-- takes the hold over rather than taking the first one's look for yours.
local held = nil

---@param win integer
local function take_cursor(win)
  if held and vim.o.guicursor == held.set then
    held.win = win
    return
  end
  local look = M.terminal_look(vim.o.guicursor)
  if not look then
    held = nil
    return
  end
  held = { saved = vim.o.guicursor, set = look, win = win }
  vim.o.guicursor = look
end

-- Put 'guicursor' back, if `win` holds it -- unless something else has changed
-- it since, which stays.
---@param win integer
local function give_cursor_back(win)
  if not held or held.win ~= win then
    return
  end
  if vim.o.guicursor == held.set then
    vim.o.guicursor = held.saved
  end
  held = nil
end

--- Open the input and focus it, in insert mode. One of `on_submit` and
--- `on_cancel` is called, once, when it ends; the input is closed by then and
--- you are back in `win`, unless you left it by going somewhere else.
---@param opts { win: integer, row: integer, title: string|(fun(): string)|nil, on_submit: fun(text: string), on_cancel: fun()|nil }
---  `win`: the window the code is in. `row`: 0-based, the buffer row the input
---  goes under. `title`: the text on the border, or a function that gives it:
---  asked when the input opens, and again at every change to the text, so the
---  title can follow something that changes while you type. `on_submit`: gets
---  the trimmed text. `on_cancel`: <Esc> or `q` in normal mode, an empty <CR>,
---  or leaving the input.
---@return integer win the input's window
function M.open(opts)
  highlights.ensure()
  local origin = opts.win
  local info = vim.fn.getwininfo(origin)[1]
  -- Under the last screen row of the line, which is not the next row when the
  -- line wraps.
  local below =
    vim.api.nvim_win_text_height(origin, { start_row = opts.row, end_row = opts.row }).all

  local function title_text()
    if type(opts.title) == "function" then
      return opts.title()
    end
    return opts.title
  end
  local shown = title_text()

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "win",
    win = origin,
    bufpos = { opts.row, 0 },
    row = below,
    col = 0,
    -- The border is part of what has to fit in the text area.
    width = math.max(1, info.width - info.textoff - 2),
    height = 1,
    style = "minimal",
    border = "rounded",
    title = shown,
    title_pos = shown and title_pos() or nil,
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  -- The rows a long line wraps into start under the text, not under the prompt.
  vim.wo[win].showbreak = PADDING

  local finished = false
  -- `left`: you went to another window yourself, so nothing pulls you back.
  local function finish(text, left)
    if finished then
      return
    end
    finished = true
    give_cursor_back(win)
    if not left then
      vim.cmd.stopinsert()
      if valid(origin) then
        vim.api.nvim_set_current_win(origin)
      end
    end
    if valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if text then
      opts.on_submit(text)
    elseif opts.on_cancel then
      opts.on_cancel()
    end
  end

  local function submit()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    finish(text ~= "" and text or nil)
  end

  -- The prompt on the first row and a blank of its width on each one after,
  -- redrawn only when what is there no longer is one mark per line, at column 0:
  -- editing the text moves marks about, and a deleted line leaves its mark piled
  -- onto the next.
  local function place_prompt()
    local count = vim.api.nvim_buf_line_count(buf)
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    local intact = #marks == count
    for row, mark in ipairs(marks) do
      if not intact then
        break
      end
      intact = mark[2] == row - 1
        and mark[3] == 0
        and mark[4].virt_text[1][1] == (row == 1 and PROMPT or PADDING)
    end
    if intact then
      return
    end
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for row = 0, count - 1 do
      vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
        virt_text = { row == 0 and { PROMPT, PROMPT_HL } or { PADDING } },
        virt_text_pos = "inline",
        -- Text typed at the start of the line goes after it.
        right_gravity = false,
      })
    end
  end

  -- What a request typed now would go in can change while the input is open.
  local function retitle()
    local text = title_text()
    if text and text ~= shown and valid(win) then
      shown = text
      vim.api.nvim_win_set_config(win, { title = text, title_pos = title_pos() })
    end
  end

  local function resize()
    if valid(win) then
      local rows = vim.api.nvim_win_text_height(win, {}).all
      local height = math.max(1, math.min(rows, config.options.inline.max_input_height))
      vim.api.nvim_win_set_height(win, height)
      -- A new line at the old height scrolled the window to the cursor, and
      -- growing it does not scroll back: the first line, and its prompt, would
      -- stay out of sight. Once all of the text fits, show it from the top. Past
      -- `max_input_height` the window scrolls with the cursor, as it does.
      if rows <= height then
        vim.api.nvim_win_call(win, function()
          vim.fn.winrestview({ topline = 1, skipcol = 0 })
        end)
      end
    end
  end

  local function bind(modes, lhs, rhs, desc, extra)
    local map = { buffer = buf, nowait = true, desc = desc }
    vim.keymap.set(modes, lhs, rhs, vim.tbl_extend("force", map, extra or {}))
  end
  local function cancel()
    finish(nil)
  end
  bind({ "i", "n" }, "<CR>", submit, "Send")
  bind("n", "<Esc>", cancel, "Cancel")
  bind("n", "q", cancel, "Cancel")
  -- The builtin newline, on the keys that mean "a line, not a send".
  bind("i", "<C-j>", "<C-j>", "New line", { remap = false })
  bind("i", "<S-CR>", "<C-j>", "New line", { remap = false })

  -- Autocmds on a buffer go when the buffer does, so a finished input leaves
  -- nothing behind.
  local group = vim.api.nvim_create_augroup("FloatingClaudeInlineInput", { clear = false })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    group = group,
    buffer = buf,
    callback = function()
      -- The prompt first: how many rows the text needs depends on it.
      place_prompt()
      resize()
      retitle()
    end,
  })
  vim.api.nvim_create_autocmd("WinLeave", {
    group = group,
    buffer = buf,
    once = true,
    desc = "Close the inline input when you leave it",
    -- Not while the window is being left: closing it then is refused.
    callback = function()
      vim.schedule(function()
        finish(nil, true)
      end)
    end,
  })

  place_prompt()
  take_cursor(win)
  vim.cmd.startinsert()
  return win
end

return M
