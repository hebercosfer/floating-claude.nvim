-- How a headless inline edit lands in the buffer. Two ways, by `inline.headless.apply`:
--
--   review(buf, line1, line2)  nothing in the buffer changes while Claude writes. The
--                              range's old rows are marked as removed and the new lines
--                              hang below them as virtual lines; accept writes them in
--                              as one undo block, reject takes it all down.
--   stream(buf, line1, line2)  the new lines are written into the range as they arrive,
--                              in one undo block for the whole edit, the buffer locked
--                              against your typing in between.
--
-- `line1` and `line2` are 1-based and inclusive, as a command's range gives them.
--
-- Both are driven by the caller with the complete lines of the edit so far, never a
-- half-written one: what a partial line is, and when the reply is whole, is the
-- caller's to say.

local highlights = require("floating-claude.highlights")

local M = {}

--- The namespace a review's marks live in, for anything that needs to look at them.
M.ns = vim.api.nvim_create_namespace("floating-claude-inline-apply")

--- What accepts and rejects a pending review, in normal mode, in its buffer: the keys
--- claudecode.nvim's own accept and deny are on by default, so both ways of editing
--- review alike.
M.KEYS = { accept = "<leader>aa", reject = "<leader>ad" }

local ADD = "ClaudeCodeInlineDiffAdd"
local DELETE = "ClaudeCodeInlineDiffDelete"

---@class floating_claude.Review
---@field update fun(new_lines: string[]) Draw these as the edit so far, in place of what was drawn.
---@field accept fun() Write the edit in, as one undo block.
---@field reject fun() Take the review down; the buffer is as it was.

---@class floating_claude.ReviewOpts
---@field on_end fun(how: "accepted"|"rejected"|"stale")|nil Called once, when the review is over.
---@field can_accept fun(): boolean|nil While it says no, accept says the edit is not whole yet.

---@class floating_claude.ReviewState
---@field buf integer
---@field range integer the extmark over the old rows: the highlight, and where the range starts
---@field anchor integer the extmark on the range's last row, which the new lines hang from
---@field old string[] the rows as they were, when the review began
---@field new string[]
---@field over boolean
---@field prev table<string, table> the buffer-local maps the keys covered, by lhs
---@field opts floating_claude.ReviewOpts

---@type table<integer, floating_claude.ReviewState>
local pending = {}

vim.api.nvim_create_autocmd("BufWipeout", {
  group = vim.api.nvim_create_augroup("FloatingClaudeInlineApply", { clear = true }),
  desc = "Forget the review of a wiped buffer",
  callback = function(ev)
    pending[ev.buf] = nil
  end,
})

-- The window to size the new lines by: one that shows the buffer.
local function text_width(buf)
  local win = vim.fn.bufwinid(buf)
  if win == -1 then
    win = vim.api.nvim_get_current_win()
  end
  local info = vim.fn.getwininfo(win)[1]
  return math.max(1, info.width - info.textoff)
end

-- Tabs as the spaces they stand for: a virtual line has no tab stops of its own.
local function expand_tabs(text, tabstop)
  text = text:gsub("\r", "")
  if not text:find("\t", 1, true) then
    return text
  end
  local out, col = {}, 0
  local starts = vim.str_utf_pos(text)
  for i, from in ipairs(starts) do
    local char = text:sub(from, (starts[i + 1] or (#text + 1)) - 1)
    if char == "\t" then
      local pad = tabstop - (col % tabstop)
      out[#out + 1] = (" "):rep(pad)
      col = col + pad
    else
      out[#out + 1] = char
      col = col + vim.fn.strdisplaywidth(char)
    end
  end
  return table.concat(out)
end

-- Where the range is now, 0-based and inclusive, or nil when it cannot be told.
---@param st floating_claude.ReviewState
---@return integer|nil first
---@return integer|nil last
local function span(st)
  if not vim.api.nvim_buf_is_valid(st.buf) then
    return nil
  end
  local from = vim.api.nvim_buf_get_extmark_by_id(st.buf, M.ns, st.range, {})
  local to = vim.api.nvim_buf_get_extmark_by_id(st.buf, M.ns, st.anchor, {})
  if #from == 0 or #to == 0 or from[1] > to[1] then
    return nil
  end
  if to[1] >= vim.api.nvim_buf_line_count(st.buf) then
    return nil
  end
  return from[1], to[1]
end

-- The new lines, below the range. The inline lines hang from the same row and were
-- there first, so they come first -- what was asked and the keys, then the proposal --
-- which keeps the keys in sight however long the proposal is: virtual lines at one
-- position are drawn in the order they were made.
local function draw(st)
  local pos = vim.api.nvim_buf_get_extmark_by_id(st.buf, M.ns, st.anchor, {})
  if #pos == 0 then
    return
  end
  local width = text_width(st.buf)
  local tabstop = math.max(1, vim.bo[st.buf].tabstop)
  local virt = {}
  for _, text in ipairs(st.new) do
    text = expand_tabs(text, tabstop)
    local fill = math.max(0, width - vim.fn.strdisplaywidth(text))
    virt[#virt + 1] = { { text .. (" "):rep(fill), ADD } }
  end
  vim.api.nvim_buf_set_extmark(st.buf, M.ns, pos[1], pos[2], {
    id = st.anchor,
    virt_lines = virt,
  })
end

local function unmap(st)
  for _, lhs in pairs(M.KEYS) do
    pcall(vim.keymap.del, "n", lhs, { buffer = st.buf })
    local prev = st.prev[lhs]
    if prev then
      vim.api.nvim_buf_call(st.buf, function()
        vim.fn.mapset("n", false, prev)
      end)
    end
  end
  st.prev = {}
end

---@param st floating_claude.ReviewState
---@param how "accepted"|"rejected"|"stale"
local function finish(st, how)
  if st.over then
    return
  end
  st.over = true
  if pending[st.buf] == st then
    pending[st.buf] = nil
  end
  if vim.api.nvim_buf_is_valid(st.buf) then
    vim.api.nvim_buf_clear_namespace(st.buf, M.ns, 0, -1)
    unmap(st)
  end
  if st.opts.on_end then
    st.opts.on_end(how)
  end
end

---@param st floating_claude.ReviewState
local function accept(st)
  if st.over then
    return
  end
  if st.opts.can_accept and not st.opts.can_accept() then
    vim.notify("Claude is still writing · accept once it has finished", vim.log.levels.INFO)
    return
  end
  local first, last = span(st)
  if
    not first
    or not vim.deep_equal(vim.api.nvim_buf_get_lines(st.buf, first, last + 1, false), st.old)
  then
    -- What Claude was shown is not what is there: writing over it would undo your edit.
    vim.notify(
      "The lines changed since Claude was asked · nothing was written",
      vim.log.levels.WARN
    )
    return finish(st, "stale")
  end
  local ok, err = pcall(vim.api.nvim_buf_call, st.buf, function()
    -- Its own undo block, apart from whatever was typed before.
    vim.cmd("let &l:undolevels = &l:undolevels")
    vim.api.nvim_buf_set_lines(st.buf, first, last + 1, false, st.new)
  end)
  if not ok then
    vim.notify("Can't write the edit: " .. tostring(err):gsub("^.-:%d+: ", ""), vim.log.levels.WARN)
    return
  end
  finish(st, "accepted")
end

---@param st floating_claude.ReviewState
---@param review floating_claude.Review
local function map_keys(st, review)
  local descs = { accept = "Accept the inline edit", reject = "Reject the inline edit" }
  for name, lhs in pairs(M.KEYS) do
    local prev = vim.api.nvim_buf_call(st.buf, function()
      return vim.fn.maparg(lhs, "n", false, true)
    end)
    -- A global map is only covered, and uncovered by deleting ours. A buffer-local one
    -- is replaced, so it is put back.
    if prev.buffer == 1 then
      st.prev[lhs] = prev
    end
    vim.keymap.set("n", lhs, function()
      review[name]()
    end, { buffer = st.buf, nowait = true, desc = descs[name] })
  end
end

--- Whether a review in `buf` is waiting for you to accept or reject it.
---@param buf integer
---@return boolean
function M.waiting(buf)
  return pending[buf] ~= nil
end

--- Take down the review a buffer has, if it has one: as a reject.
---@param buf integer
function M.clear(buf)
  local st = pending[buf]
  if st then
    finish(st, "rejected")
  end
end

--- Review an edit to the range: its old rows marked as removed, `update` drawing the
--- new lines below. The keys in `M.KEYS` accept and reject it, in this buffer, until it
--- is over; a map of yours on either comes back after. A review the buffer already has
--- is over, rejected, when another begins.
---
--- Accept writes only over what Claude was shown: if the range was edited meanwhile,
--- nothing is written and the review ends as "stale".
---@param buf integer
---@param line1 integer
---@param line2 integer
---@param opts floating_claude.ReviewOpts|nil
---@return floating_claude.Review
function M.review(buf, line1, line2, opts)
  highlights.ensure()
  M.clear(buf)

  local count = vim.api.nvim_buf_line_count(buf)
  local last = math.min(math.max(line1, line2), count) - 1
  local first = math.min(math.min(line1, line2) - 1, last)
  local old = vim.api.nvim_buf_get_lines(buf, first, last + 1, false)

  ---@type floating_claude.ReviewState
  local st = { buf = buf, old = old, new = {}, over = false, prev = {}, opts = opts or {} }
  st.range = vim.api.nvim_buf_set_extmark(buf, M.ns, first, 0, {
    end_row = last,
    end_col = #old[#old],
    hl_group = DELETE,
    hl_eol = true,
  })
  st.anchor = vim.api.nvim_buf_set_extmark(buf, M.ns, last, 0, {})
  pending[buf] = st

  ---@type floating_claude.Review
  local review = {
    update = function(new_lines)
      if st.over or not vim.api.nvim_buf_is_valid(buf) then
        return
      end
      st.new = vim.list_slice(new_lines, 1, #new_lines)
      draw(st)
    end,
    accept = function()
      accept(st)
    end,
    reject = function()
      finish(st, "rejected")
    end,
  }
  map_keys(st, review)
  return review
end

---@class floating_claude.Stream
---@field update fun(new_lines: string[]) Write these into the range, in place of what is there.
---@field finish fun() Give the buffer back. Nothing is written after it.
---@field range fun(): integer, integer The 0-based first and last row the written lines hold.
---@field stopped boolean Something else changed the buffer, so nothing is written any more.

--- Write an edit into the range as it arrives, as one undo block: the first write
--- starts it and the rest join it. Between writes the buffer is not modifiable, so you
--- cannot type into the middle of it; if something else changes the buffer anyway, the
--- stream stops and leaves what it wrote.
---@param buf integer
---@param line1 integer
---@param line2 integer
---@return floating_claude.Stream
function M.stream(buf, line1, line2)
  local count = vim.api.nvim_buf_line_count(buf)
  local last = math.min(math.max(line1, line2), count) - 1
  local first = math.min(math.min(line1, line2) - 1, last)
  local rows = last - first + 1

  local wrote, locked, over = false, false, false
  local tick = vim.api.nvim_buf_get_changedtick(buf)

  ---@type floating_claude.Stream
  local stream = { stopped = not vim.bo[buf].modifiable }

  local function unlock()
    if locked and vim.api.nvim_buf_is_valid(buf) then
      vim.bo[buf].modifiable = true
    end
    locked = false
  end

  function stream.update(new_lines)
    if over or stream.stopped or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    if vim.api.nvim_buf_get_changedtick(buf) ~= tick then
      stream.stopped = true
      unlock()
      return
    end
    vim.bo[buf].modifiable = true
    local ok = pcall(vim.api.nvim_buf_call, buf, function()
      if wrote then
        -- Not allowed after an undo; then the write below starts a block of its own.
        pcall(vim.cmd, "undojoin")
      else
        vim.cmd("let &l:undolevels = &l:undolevels")
      end
      vim.api.nvim_buf_set_lines(buf, first, first + rows, false, new_lines)
    end)
    if not ok then
      stream.stopped = true
      vim.bo[buf].modifiable = true
      return
    end
    wrote, rows = true, #new_lines
    tick = vim.api.nvim_buf_get_changedtick(buf)
    vim.bo[buf].modifiable = false
    locked = true
  end

  function stream.finish()
    over = true
    unlock()
  end

  function stream.range()
    return first, first + math.max(rows, 1) - 1
  end

  return stream
end

return M
