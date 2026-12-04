-- The inline lines: what an inline request shows above the code it is about.
--
-- One extmark per buffer, over the range -- from its first row to its last --
-- with the exchange as its `virt_lines`, drawn above the first row. An extmark
-- rather than text in the buffer, so the lines follow the code as it moves,
-- never enter the file or its undo history, and go when the buffer does. A
-- later render replaces the extmark in place, so there is never more than one.
-- The extmark spans the range, so a line put inside it grows it; one put just
-- above or below it does not.
--
-- The caller owns what the lines say and the order they are in: they are
-- capped at `inline.lines` from the top, so the most important item goes
-- first -- except an item marked `ask`, which Claude needs you to see and which
-- the cap never cuts. This module only draws them, and lets <CR> act on them --
-- through a buffer-local mapping that exists while there is something to act
-- on, and hands the key straight back to whatever <CR> was everywhere else.
--
-- Who said what has a look of its own. The instruction you typed (an item that
-- starts with "▸ ") is FloatingClaudeInlinePrompt; Claude's words (one that
-- starts with "Claude: ") are `inline.highlight`, FloatingClaudeInline by
-- default; anything else is the plugin's own note, FloatingClaudeInlineNote --
-- unless a table item says which it is with `kind`. An ask item is
-- FloatingClaudeInlineAsk whatever it says.
--
-- The extmark moves with the code, so a caller that renders again as the
-- request goes on gives no row and keeps the lines where the edits left them.
--
-- The lines go once nothing is left for them to show -- the caller says when,
-- with release() -- after `inline.linger_ms`, or at once at your first change to
-- the buffer from then on; hold() says something is again.

local config = require("floating-claude.config")
local highlights = require("floating-claude.highlights")

local M = {}

--- The namespace the extmark lives in, for anything that needs to look at it.
M.ns = vim.api.nvim_create_namespace("floating-claude-inline")

local ENTER = vim.keycode("<CR>")

---@class floating_claude.InlineShown
---@field id integer the extmark
---@field virt table the virtual lines last drawn, for move()
---@field on_enter fun()|nil
---@field mapped boolean whether our <CR> is in the buffer
---@field prev table|nil the <CR> mapping we covered, as maparg() describes it
---@field fade uv.uv_timer_t|nil released: the clock that takes the lines down
---@field group integer|nil released: the autocmds that take them down at a change
---@field tick integer|nil released: the buffer's changedtick as of the release

---@type table<integer, floating_claude.InlineShown>
local shown = {}

-- Undo release(): the clock stopped, the autocmds gone.
---@param st floating_claude.InlineShown
local function stop_fading(st)
  if st.fade then
    st.fade:stop()
    if not st.fade:is_closing() then
      st.fade:close()
    end
    st.fade = nil
  end
  if st.group then
    pcall(vim.api.nvim_del_augroup_by_id, st.group)
    st.group = nil
  end
end

local group = vim.api.nvim_create_augroup("FloatingClaudeInline", { clear = true })

-- Buffer numbers are never reused, so a wiped buffer's entry would only sit
-- there; but it holds on_enter, and what that closes over.
vim.api.nvim_create_autocmd("BufWipeout", {
  group = group,
  desc = "Forget the inline lines of a wiped buffer",
  callback = function(ev)
    if shown[ev.buf] then
      stop_fading(shown[ev.buf])
    end
    shown[ev.buf] = nil
  end,
})

-- An unloaded buffer's lines went with its text: nothing is left to fade.
vim.api.nvim_create_autocmd("BufUnload", {
  group = group,
  desc = "Stop the clock on the inline lines of an unloaded buffer",
  callback = function(ev)
    if shown[ev.buf] then
      stop_fading(shown[ev.buf])
    end
  end,
})

-- The window to read the cursor and the width from: the one you are in if it
-- shows the buffer, else the first that does.
local function window_of(buf)
  local current = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(current) == buf then
    return current
  end
  local win = vim.fn.bufwinid(buf)
  return win ~= -1 and win or nil
end

local function text_width(buf)
  local win = window_of(buf) or vim.api.nvim_get_current_win()
  local info = vim.fn.getwininfo(win)[1]
  return math.max(1, info.width - info.textoff)
end

-- Cut to `cells` display columns, marking the cut. Virtual lines are not
-- wrapped, so what does not fit would be lost without a word.
local function fit(text, cells)
  if vim.fn.strdisplaywidth(text) <= cells then
    return text
  end
  local room = cells - 1
  local width, stop = 0, 0
  local starts = vim.str_utf_pos(text)
  for i, from in ipairs(starts) do
    local to = (starts[i + 1] or (#text + 1)) - 1
    local w = vim.fn.strdisplaywidth(text:sub(from, to))
    if width + w > room then
      break
    end
    width = width + w
    stop = to
  end
  return text:sub(1, stop) .. "…"
end

---@alias floating_claude.InlineKind "prompt"|"claude"|"note"
---@alias floating_claude.InlineItem string|{ text: string, ask: boolean|nil, kind: floating_claude.InlineKind|nil }

-- Who said it, by what it starts with, when the item does not say.
---@param text string
---@return floating_claude.InlineKind
local function kind_of(text)
  if vim.startswith(text, "▸ ") then
    return "prompt"
  elseif vim.startswith(text, "Claude: ") then
    return "claude"
  end
  return "note"
end

-- The items to draw, in order, within `cap`: the first ones, except that an ask
-- item always makes it -- it takes the place of the item just before it, and so
-- on up, rather than being the one that is cut.
---@param items floating_claude.InlineItem[]
---@param cap integer
---@return { text: string, ask: boolean, kind: floating_claude.InlineKind }[]
local function pick(items, cap)
  local all = {}
  for i, item in ipairs(items) do
    if type(item) == "table" then
      all[i] = { text = item.text, ask = item.ask == true, kind = item.kind or kind_of(item.text) }
    else
      all[i] = { text = item, ask = false, kind = kind_of(item) }
    end
  end
  if #all <= cap then
    return all
  end
  local keep, n = {}, 0
  for i, item in ipairs(all) do
    if item.ask and n < cap then
      keep[i] = true
      n = n + 1
    end
  end
  for i = 1, #all do
    if n >= cap then
      break
    end
    if not keep[i] then
      keep[i] = true
      n = n + 1
    end
  end
  local picked = {}
  for i, item in ipairs(all) do
    if keep[i] then
      table.insert(picked, item)
    end
  end
  return picked
end

-- Where the extmark is now, 0-based and inclusive: the row the lines hang
-- above and the range's last row. nil when there is none.
---@return integer|nil first
---@return integer|nil last
local function mark_range(buf, st)
  if not st or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local mark = vim.api.nvim_buf_get_extmark_by_id(buf, M.ns, st.id, { details = true })
  if not mark[1] then
    return nil
  end
  local last = mark[3] and mark[3].end_row or mark[1]
  return mark[1], math.max(mark[1], last)
end

-- The group an item is drawn in.
---@param item { ask: boolean, kind: floating_claude.InlineKind }
---@return string
local function group_of(item)
  if item.ask then
    return "FloatingClaudeInlineAsk"
  elseif item.kind == "prompt" then
    return "FloatingClaudeInlinePrompt"
  elseif item.kind == "claude" then
    return config.options.inline.highlight or "FloatingClaudeInline"
  end
  return "FloatingClaudeInlineNote"
end

-- Virtual lines above the first line of a buffer are drawn as filler a window
-- shows only when it is scrolled to the very top of it: a window that is at
-- the top is scrolled to show them all.
---@param buf integer
---@param first integer
---@param count integer
local function reveal(buf, first, count)
  if first ~= 0 then
    return
  end
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    pcall(vim.api.nvim_win_call, win, function()
      local view = vim.fn.winsaveview()
      if view.topline == 1 and view.topfill < count then
        vim.fn.winrestview({ topline = 1, topfill = count })
      end
    end)
  end
end

-- Put the extmark over `first`..`last` with `virt` above it.
---@param buf integer
---@param st floating_claude.InlineShown
---@param first integer
---@param last integer
---@param virt table
local function place(buf, st, first, last, virt)
  st.id = vim.api.nvim_buf_set_extmark(buf, M.ns, first, 0, {
    id = st.id,
    end_row = last,
    end_col = 0,
    -- A line put in at the start of the last row is still inside the range.
    end_right_gravity = true,
    virt_lines = virt,
    virt_lines_above = true,
  })
  st.virt = virt
  reveal(buf, first, #virt)
end

-- What <CR> was in the buffer before our map: another plugin's, or yours.
local function enter_mapping(buf)
  return vim.api.nvim_buf_call(buf, function()
    return vim.fn.maparg("<CR>", "n", false, true)
  end)
end

-- Do what <CR> would have done without our map.
local function pass_through(prev)
  if not prev or vim.tbl_isempty(prev) then
    -- A count is the one thing a mapping's callback loses on the way.
    local count = vim.v.count > 0 and tostring(vim.v.count) or ""
    vim.api.nvim_feedkeys(count .. ENTER, "nt", false)
    return
  end
  local keys
  if prev.callback then
    keys = prev.callback()
    if prev.expr ~= 1 then
      return
    end
    if prev.replace_keycodes == 1 then
      keys = vim.keycode(keys)
    end
  elseif prev.expr == 1 then
    keys = vim.api.nvim_eval(prev.rhs)
  else
    keys = vim.keycode(prev.rhs)
  end
  vim.api.nvim_feedkeys(keys, prev.noremap == 1 and "nt" or "mt", false)
end

local function map_enter(buf, st)
  if st.mapped then
    return
  end
  st.prev = enter_mapping(buf)
  vim.keymap.set("n", "<CR>", function()
    if st.on_enter and M.at_cursor(buf) then
      st.on_enter()
    else
      pass_through(st.prev)
    end
  end, { buffer = buf, desc = "Act on the inline lines over the code" })
  st.mapped = true
end

local function unmap_enter(buf, st)
  if not st.mapped then
    return
  end
  st.mapped = false
  pcall(vim.keymap.del, "n", "<CR>", { buffer = buf })
  -- A <CR> the buffer had of its own comes back as it was. A global one was
  -- never covered, only passed through to.
  if st.prev and st.prev.buffer == 1 then
    vim.api.nvim_buf_call(buf, function()
      vim.fn.mapset("n", false, st.prev)
    end)
  end
  st.prev = nil
end

--- Show `items` as virtual lines above the range that ends at `row`, in place
--- of what was there.
---
--- With no `row`, the lines stay where they are -- where the code has moved
--- them to, with the range they were drawn for -- and only their text changes:
--- what a caller that renders on every event wants. If there are none to keep,
--- nothing is drawn and the result is nil.
---@param buf integer
---@param row integer|nil 0-based, the last row of the range the lines are about
---@param items floating_claude.InlineItem[] a string, or `{ text, ask, kind }`:
---  `ask` for a line Claude needs you to see, drawn to be noticed and kept by
---  the cap; `kind` for who said it, when its text does not tell
---@param opts { first_row: integer|nil, on_enter: fun()|nil }|nil
---  `first_row`: the first row of the range, which the lines hang above, so
---  <CR> acts anywhere in it (ignored when `row` is nil: the range is kept).
---  Without it the range is `row` alone.
---  `on_enter`: what <CR> does there; without it there is no <CR> map.
---@return integer|nil id the extmark
function M.render(buf, row, items, opts)
  opts = opts or {}
  local st = shown[buf]
  local first
  if row == nil then
    first, row = mark_range(buf, st)
    if not first then
      return nil
    end
  else
    -- The buffer may have shrunk since the row was read: hang the lines from
    -- the last line rather than past it.
    row = math.min(row, vim.api.nvim_buf_line_count(buf) - 1)
    first = math.max(0, math.min(opts.first_row or row, row))
  end
  highlights.ensure()

  local width = text_width(buf)
  local virt = {}
  for _, item in ipairs(pick(items, math.max(1, config.options.inline.lines))) do
    local text = fit((item.text:gsub("[\r\n\t]+", " ")), width)
    table.insert(virt, { { text, group_of(item) } })
  end

  if not st then
    st = { mapped = false }
    shown[buf] = st
  end
  place(buf, st, first, row, virt)
  st.on_enter = opts.on_enter
  if st.on_enter then
    map_enter(buf, st)
  else
    unmap_enter(buf, st)
  end
  return st.id
end

--- Take the lines down, and the <CR> with them.
---@param buf integer
function M.clear(buf)
  local st = shown[buf]
  shown[buf] = nil
  if st then
    stop_fading(st)
  end
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  if st then
    unmap_enter(buf, st)
  end
end

--- Nothing is left for the lines to show: they go after `inline.linger_ms`
--- (never, when it is false), or at once at the first change to the buffer from
--- here on -- not one made before this call, whose TextChanged comes after it,
--- nor the file reloaded from disk. Called again, the clock goes on from where
--- it was, and what counts as a change is from the latest call. Nothing to do
--- with no lines shown.
---@param buf integer
function M.release(buf)
  local st = shown[buf]
  if not st or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  st.tick = vim.api.nvim_buf_get_changedtick(buf)
  if not st.group then
    st.group = vim.api.nvim_create_augroup("FloatingClaudeInlineFade" .. buf, { clear = true })
    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
      group = st.group,
      buffer = buf,
      desc = "Take the inline lines down at your first change",
      callback = function()
        if shown[buf] == st and vim.api.nvim_buf_get_changedtick(buf) ~= st.tick then
          M.clear(buf)
        end
      end,
    })
    vim.api.nvim_create_autocmd("FileChangedShellPost", {
      group = st.group,
      buffer = buf,
      desc = "A reload from disk is not a change of yours",
      callback = function()
        if shown[buf] == st then
          st.tick = vim.api.nvim_buf_get_changedtick(buf)
        end
      end,
    })
  end
  local ms = config.options.inline.linger_ms
  if type(ms) == "number" and not st.fade then
    local timer = assert(vim.uv.new_timer())
    st.fade = timer
    timer:start(
      math.max(0, ms),
      0,
      vim.schedule_wrap(function()
        -- Held or cleared since it went off: not this clock's to act on.
        if shown[buf] == st and st.fade == timer then
          M.clear(buf)
        end
      end)
    )
  end
end

--- Something needs the lines again: undo release().
---@param buf integer
function M.hold(buf)
  local st = shown[buf]
  if st then
    stop_fading(st)
  end
end

--- The range the lines are about as it is now, 0-based and inclusive: the row
--- they hang above, and the rows down to the last one they were drawn for. It
--- follows the code as it moves. nil when nothing is shown.
---@param buf integer
---@return integer|nil first_row
---@return integer|nil last_row
function M.range(buf)
  return mark_range(buf, shown[buf])
end

--- Hang the lines shown over another range, as they are: for a change the
--- extmark cannot follow, such as the file reloaded from disk, which leaves it
--- on the same row numbers whatever moved. Nothing to do with no lines shown.
---@param buf integer
---@param first integer 0-based
---@param last integer 0-based, inclusive
function M.move(buf, first, last)
  local st = shown[buf]
  if not mark_range(buf, st) then
    return
  end
  local count = vim.api.nvim_buf_line_count(buf)
  last = math.max(0, math.min(last, count - 1))
  first = math.max(0, math.min(first, last))
  place(buf, st, first, last, st.virt)
end

--- Whether the cursor is on the code the lines are about: anywhere in the
--- range, from the row they hang above to its last row.
---@param buf integer
---@return boolean
function M.at_cursor(buf)
  local first, last = M.range(buf)
  local win = first and window_of(buf)
  if not win then
    return false
  end
  local cursor = vim.api.nvim_win_get_cursor(win)[1] - 1
  return cursor >= first and cursor <= last
end

return M
