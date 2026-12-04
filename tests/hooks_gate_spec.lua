-- The gate: during an inline request's turn, a tool that writes a file is
-- answered with "ask"; every other call, and every other turn, is left alone.

local gate = require("floating-claude.hooks.gate")

local MARK = "Inline request from my editor"

local function prompt(text, extra)
  return vim.tbl_extend(
    "force",
    { hook_event_name = "UserPromptSubmit", prompt = text },
    extra or {}
  )
end

local function pre(tool, extra)
  return vim.tbl_extend("force", { hook_event_name = "PreToolUse", tool_name = tool }, extra or {})
end

local function armed_gate()
  local g = gate.new(MARK)
  gate.observe(g, prompt("@a.lua#L3 " .. MARK .. ": do it"))
  return g
end

describe("the edit gate", function()
  it("answers nothing before any inline prompt", function()
    local g = gate.new(MARK)
    assert.is_nil(gate.answer(g, pre("Edit")))
  end)

  it("asks for every tool that writes a file during an inline turn", function()
    local g = armed_gate()
    for _, tool in ipairs({ "Edit", "MultiEdit", "Write", "NotebookEdit" }) do
      local body = gate.answer(g, pre(tool))
      assert.is_string(body, tool)
      assert.same({
        hookSpecificOutput = {
          hookEventName = "PreToolUse",
          permissionDecision = "ask",
          permissionDecisionReason = gate.REASON,
        },
      }, vim.json.decode(body))
    end
  end)

  it("leaves other tools, and other events, to the session's mode", function()
    local g = armed_gate()
    assert.is_nil(gate.answer(g, pre("Read")))
    assert.is_nil(gate.answer(g, pre("Bash")))
    assert.is_nil(gate.answer(g, { hook_event_name = "PostToolUse", tool_name = "Edit" }))
    assert.is_nil(gate.answer(g, { hook_event_name = "PermissionRequest", tool_name = "Edit" }))
  end)

  it("asks for a subagent's edit during the turn too", function()
    assert.is_string(gate.answer(armed_gate(), pre("Write", { agent_id = "a1" })))
  end)

  for _, name in ipairs({ "Stop", "StopFailure", "SessionEnd" }) do
    it("disarms at " .. name, function()
      local g = armed_gate()
      gate.observe(g, { hook_event_name = name })
      assert.is_nil(gate.answer(g, pre("Edit")))
    end)
  end

  it("disarms on a prompt of your own, and arms again on the next inline one", function()
    local g = armed_gate()
    gate.observe(g, prompt("refactor the parser"))
    assert.is_nil(gate.answer(g, pre("Edit")))
    gate.observe(g, prompt("See a b.lua, line 2. " .. MARK .. ": fix"))
    assert.is_string(gate.answer(g, pre("Edit")))
  end)

  it("is not moved by a subagent's prompt or stop", function()
    local g = armed_gate()
    gate.observe(g, prompt("look around", { agent_id = "a1" }))
    gate.observe(g, { hook_event_name = "Stop", agent_id = "a1" })
    assert.is_string(gate.answer(g, pre("Edit")))
  end)

  it("never arms without a marker", function()
    for _, marker in ipairs({ vim.NIL, "" }) do
      local g = gate.new(marker ~= vim.NIL and marker or nil)
      gate.observe(g, prompt(MARK .. ": do it"))
      assert.is_nil(gate.answer(g, pre("Edit")))
    end
  end)
end)
