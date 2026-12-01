-- Handles for the live Claude Code terminal and its two windows, shared by the
-- float, the corner notification and the watcher.

local M = {
  -- The terminal buffer and the big float showing it.
  buf = -1,
  win = -1,
  jobid = -1,
  -- The directory Claude was started in, absolute: what it resolves an
  -- @-mention against. nil while no Claude runs.
  cwd = nil,
  -- The minimized "notification" window that tails the latest message.
  mini_buf = -1,
  mini_win = -1,
  mini_timer = nil,
  -- Where the notification was last dragged to, as an editor row and column,
  -- for the rest of the session. nil keeps it in the bottom-right corner.
  mini_pos = nil,
  -- Renders since the notification opened, which is what drives the pulse on
  -- its marker glyphs. Counting renders rather than reading a clock keeps the
  -- animation deterministic, and stops it dead while the notification is down.
  pulse = 0,
  -- Background watcher that auto-minimizes on diffs and restores when idle.
  watch_timer = nil,
  -- What the watcher saw on its last poll without a diff on screen, and, once
  -- one appears, what Claude was before it: where it goes back to when the
  -- diff closes. nil while there is no diff.
  last_mode = nil,
  before_diff = nil,
  was_busy = false,
  -- Timestamp (uv.now ms) of the busy->idle transition, for debouncing the
  -- auto-restore so the brief lull after a diff is resolved doesn't pop the
  -- float before Claude has resumed.
  idle_since = nil,
  -- Set while the plugin is moving windows itself. The focus autocmds cannot
  -- tell our own juggling from the user stepping away -- spawn() enters the
  -- float and then hands focus back, which would otherwise minimize Claude the
  -- instant it launches, and minimize() leaving the float would re-enter its
  -- own handler.
  suppress_auto = false,
}

function M.buf_valid()
  return M.buf ~= -1 and vim.api.nvim_buf_is_valid(M.buf)
end

function M.win_valid()
  return M.win ~= -1 and vim.api.nvim_win_is_valid(M.win)
end

function M.mini_buf_valid()
  return M.mini_buf ~= -1 and vim.api.nvim_buf_is_valid(M.mini_buf)
end

function M.mini_win_valid()
  return M.mini_win ~= -1 and vim.api.nvim_win_is_valid(M.mini_win)
end

--- Which of its three faces a running Claude is showing: the full float, the
--- corner notification, or neither. Read off the windows rather than kept in a
--- flag, so nothing that opens or closes one of them can leave it stale.
---@return "float"|"corner"|"hidden"
function M.mode()
  if M.win_valid() then
    return "float"
  end
  if M.mini_win_valid() then
    return "corner"
  end
  return "hidden"
end

-- Who wants to hear when Claude moves between its faces, by name, so a module
-- loaded twice (the specs do that) replaces its own entry instead of adding a
-- second. And the face last announced, so a move that changed nothing stays
-- quiet.
M.subscribers = {}
M.announced = nil

---@param name string
---@param fn fun(mode: "float"|"corner"|"hidden")|nil nil unsubscribes
function M.subscribe(name, fn)
  M.subscribers[name] = fn
end

-- Moves in progress inside batch(). A move made of steps -- minimize closes
-- the float, then opens the corner -- must announce where it ended, not the
-- "hidden" it passed through: the session reads float -> corner as "you saw
-- that request in the float".
M.batching = 0

--- Run `fn` with announcements held, then announce once.
---@param fn fun()
function M.batch(fn)
  M.batching = M.batching + 1
  local ok, err = pcall(fn)
  M.batching = M.batching - 1
  M.changed()
  if not ok then
    error(err, 0)
  end
end

--- Announce the face Claude is showing now, if it is not the one announced
--- last. The window layer calls this after every move it makes.
function M.changed()
  if M.batching > 0 then
    return
  end
  local mode = M.mode()
  if mode == M.announced then
    return
  end
  M.announced = mode
  for _, fn in pairs(M.subscribers) do
    fn(mode)
  end
end

return M
