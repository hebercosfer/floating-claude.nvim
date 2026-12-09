-- A file Claude wrote on disk, brought into its buffer during an inline turn.
--
-- With edits allowed without asking (Claude Code's auto, acceptEdits or
-- bypassPermissions mode), Claude never opens a diff: it writes the file
-- itself, and Neovim's buffer
-- keeps the old text until something runs :checktime -- a focus change, which
-- never comes while you stay in Neovim. The PostToolUse of a tool that writes
-- (written()) names the file; buffer_for() finds its buffer; reload() brings it
-- in, the same way for a diff handed to your window once it closes.
--
-- reload() is :checktime with 'autoread' on for that buffer alone, so it never
-- asks, and so it is a reload from disk to the inline lines' fade
-- (FileChangedShellPost), not a change of yours. A buffer you have changed
-- since it was last written is never reloaded: that would lose your change,
-- and the caller says so instead.
--
-- A reload replaces every line, and leaves the extmarks and the cursor on the
-- row numbers they had, whatever moved. So the old lines and the new are
-- diffed: the inline lines and each window's cursor and view are moved to where
-- their code went, and the lines that changed are flashed for FLASH_MS.

local highlights = require("floating-claude.highlights")
local lines = require("floating-claude.inline.lines")

local M = {}

--- The namespace the flash lives in.
M.ns = vim.api.nvim_create_namespace("floating-claude-inline-changed")

--- How long, in ms, the lines Claude changed stay flashed.
M.FLASH_MS = 1500

local GROUP = "FloatingClaudeInlineChanged"

-- The tools that write a file, and where their input names it.
local WRITES = {
  Edit = "file_path",
  MultiEdit = "file_path",
  Write = "file_path",
  NotebookEdit = "notebook_path",
}

--- The file a record says Claude has just written, or nil.
---@param rec floating_claude.Record
---@return string|nil
function M.written(rec)
  local key = rec.event == "PostToolUse" and WRITES[rec.tool_name or ""]
  local input = key and rec.tool_input
  local path = type(input) == "table" and input[key] or nil
  if type(path) ~= "string" or path == "" then
    return nil
  end
  return path
end

---@param path string
---@return string
local function same_file_key(path)
  local abs = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
  return vim.uv.fs_realpath(abs) or abs
end

--- The loaded buffer of the file at `path`: as Claude names it, relative to its
--- working directory `cwd` unless it is absolute. nil when there is none.
---@param path string
---@param cwd string|nil defaults to Neovim's
---@return integer|nil
function M.buffer_for(path, cwd)
  if path:sub(1, 1) ~= "/" then
    path = (cwd or vim.fn.getcwd()):gsub("/+$", "") .. "/" .. path
  end
  local key = same_file_key(path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    if
      name ~= ""
      and vim.api.nvim_buf_is_loaded(buf)
      and vim.bo[buf].buftype == ""
      and same_file_key(name) == key
    then
      return buf
    end
  end
  return nil
end

-- The diff of `old` to `new`, as hunks: { start_a, count_a, start_b, count_b },
-- 1-based, a start being the line before the hunk when its count is 0.
---@param old string[]
---@param new string[]
---@return integer[][]
local function hunks(old, new)
  local diff = vim.text and vim.text.diff or vim.diff
  local a = #old > 0 and table.concat(old, "\n") .. "\n" or ""
  local b = #new > 0 and table.concat(new, "\n") .. "\n" or ""
  return diff(a, b, { result_type = "indices" }) --[[@as integer[][] ]]
end

-- A hunk's rows, 0-based: where it starts on each side, and how many rows.
---@param h integer[]
---@return integer from_a, integer count_a, integer from_b, integer count_b
local function rows_of(h)
  local sa, ca, sb, cb = h[1], h[2], h[3], h[4]
  return ca > 0 and sa - 1 or sa, ca, cb > 0 and sb - 1 or sb, cb
end

-- Where an old row is in the new lines: moved by what was put in or taken out
-- above it, and, when its own line changed, kept as far into the hunk as it
-- was (or on the hunk's first row, when the hunk is shorter).
---@param list integer[][]
---@param row integer
---@return integer
local function map_row(list, row)
  local shift = 0
  for _, h in ipairs(list) do
    local a, ca, b, cb = rows_of(h)
    if row < a then
      break
    elseif row < a + ca then
      return b + math.max(0, math.min(row - a, cb - 1))
    end
    shift = shift + cb - ca
  end
  return row + shift
end

-- Where a range is in the new lines. A change that overlaps it, or that was put
-- in just above or just below it, is taken into it: it is most likely the edit
-- Claude was asked to make there.
---@param list integer[][]
---@param first integer
---@param last integer
---@return integer first, integer last
local function map_range(list, first, last)
  local new_first, new_last = map_row(list, first), map_row(list, last)
  for _, h in ipairs(list) do
    local a, ca, b, cb = rows_of(h)
    local touches
    if ca == 0 then
      touches = a >= first and a <= last + 1
    else
      touches = a <= last and a + ca - 1 >= first
    end
    if touches and cb > 0 then
      new_first = math.min(new_first, b)
      new_last = math.max(new_last, b + cb - 1)
    end
  end
  return new_first, math.max(new_first, new_last)
end

-- Flash the rows the edit put in or changed.
---@param buf integer
---@param list integer[][]
local function flash(buf, list)
  highlights.ensure()
  local ids = {}
  for _, h in ipairs(list) do
    local _, _, b, cb = rows_of(h)
    for row = b, b + cb - 1 do
      table.insert(
        ids,
        vim.api.nvim_buf_set_extmark(buf, M.ns, row, 0, { line_hl_group = GROUP, priority = 200 })
      )
    end
  end
  if #ids == 0 then
    return
  end
  vim.defer_fn(function()
    if vim.api.nvim_buf_is_valid(buf) then
      for _, id in ipairs(ids) do
        pcall(vim.api.nvim_buf_del_extmark, buf, M.ns, id)
      end
    end
  end, M.FLASH_MS)
end

-- :checktime for `buf` alone, with 'autoread' on for it, so an unmodified
-- buffer is reloaded without a word. Its own 'autoread' is put back after.
---@param buf integer
local function checktime(buf)
  local own = vim.api.nvim_get_option_value("autoread", { buf = buf, scope = "local" })
  vim.bo[buf].autoread = true
  pcall(vim.cmd, "checktime " .. buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if own == nil then
    -- Unset again, so the global value is the one that counts.
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("set autoread<")
    end)
  else
    vim.bo[buf].autoread = own
  end
end

--- Bring what is on disk into `buf`.
---@param buf integer
---@return "reloaded"|"unchanged"|"modified"|nil how
---  "modified": you changed the buffer since it was written, so it was left
---  alone. nil: the buffer is gone or not loaded.
function M.reload(buf)
  if not (vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf)) then
    return nil
  end
  if vim.bo[buf].modified then
    return "modified"
  end
  local old = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local views = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    views[win] = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  end
  local first, last = lines.range(buf)

  checktime(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local new = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if vim.deep_equal(old, new) then
    return "unchanged"
  end

  local list = hunks(old, new)
  local count = #new
  for win, view in pairs(views) do
    if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf then
      view.lnum = math.min(map_row(list, view.lnum - 1) + 1, count)
      view.topline = math.min(map_row(list, view.topline - 1) + 1, count)
      pcall(vim.api.nvim_win_call, win, function()
        vim.fn.winrestview(view)
      end)
    end
  end
  -- After the views: lines above the first row may scroll a window to show them.
  if first then
    lines.move(buf, map_range(list, first, last))
  end
  flash(buf, list)
  return "reloaded"
end

return M
