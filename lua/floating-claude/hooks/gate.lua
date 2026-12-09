-- The one decision the listener ever sends back: during an inline request's
-- turn, a tool that writes a file asks first.
--
-- With edits allowed without asking (Claude Code's auto, acceptEdits or
-- bypassPermissions mode), Claude writes the file itself and no diff opens, so
-- an inline request lands with nothing to review. A PreToolUse hook that
-- answers "ask" sends that one call to the permission prompt -- the diff, with
-- the editor connected -- whatever mode the session is in, and leaves every
-- other call to the mode.
--
-- Checked against a real `claude -p` in each of those three modes: a Write is
-- made without this answer and is not made with it. In the other modes (the
-- default, dontAsk, plan) an edit asks or is refused already, so there is
-- nothing for the answer to add.
--
-- The thread tells an inline turn from its prompt: a UserPromptSubmit that
-- carries `marker` (the inline request's frame) arms the gate, and the next
-- prompt, or the turn's end, disarms it. An Esc fires no hook, so a turn cut
-- short stays armed until the next prompt -- and no tool runs in between.
-- Events from a subagent neither arm nor disarm it, but its writes ask too:
-- they are part of the turn.
--
-- "ask" only ever adds a prompt. Nothing here can approve a call or change
-- its input.
--
-- Runs inside the listener thread: plain Lua and vim.json only.

local M = {}

-- The tools that write a file.
M.WRITES = { Edit = true, MultiEdit = true, Write = true, NotebookEdit = true }

M.REASON = "Inline request from Neovim: review the edit"

---@class floating_claude.Gate
---@field marker string|nil
---@field armed boolean

--- A gate that arms on prompts holding `marker`; nil never arms.
---@param marker string|nil
---@return floating_claude.Gate
function M.new(marker)
  return { marker = marker ~= "" and marker or nil, armed = false }
end

--- The reply body for `event`, or nil for the usual empty one.
---@param gate floating_claude.Gate
---@param event table A hook's payload, decoded.
---@return string|nil
function M.answer(gate, event)
  if gate.armed and event.hook_event_name == "PreToolUse" and M.WRITES[event.tool_name] then
    return vim.json.encode({
      hookSpecificOutput = {
        hookEventName = "PreToolUse",
        permissionDecision = "ask",
        permissionDecisionReason = M.REASON,
      },
    })
  end
  return nil
end

--- Follow the turn: arm on an inline prompt, disarm on any other or at the end.
---@param gate floating_claude.Gate
---@param event table
function M.observe(gate, event)
  if not gate.marker or event.agent_id ~= nil then
    return
  end
  local name = event.hook_event_name
  if name == "UserPromptSubmit" then
    gate.armed = type(event.prompt) == "string" and event.prompt:find(gate.marker, 1, true) ~= nil
  elseif name == "Stop" or name == "StopFailure" or name == "SessionEnd" then
    gate.armed = false
  end
end

return M
