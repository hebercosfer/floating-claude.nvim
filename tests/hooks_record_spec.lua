-- What the listener keeps of each event Claude posts: only what the reducer
-- reads, nothing from subagents or events it never asked for, long strings cut
-- on a character boundary -- and, per window mode, whether the main loop hears
-- about it at all.

local record = require("floating-claude.hooks.record")

describe("records", function()
  it("drop subagent and unsubscribed events", function()
    assert.is_nil(
      record.compact({ hook_event_name = "PreToolUse", agent_id = "a71d", tool_name = "Bash" }, 1)
    )
    assert.is_nil(record.compact({ hook_event_name = "PostToolBatch", tool_calls = {} }, 1))
    assert.is_nil(
      record.compact(
        { hook_event_name = "Notification", notification_type = "permission_prompt" },
        1
      )
    )
  end)

  it("keep what the reducer reads and nothing else", function()
    local r = record.compact({
      hook_event_name = "Stop",
      last_assistant_message = "Done.",
      background_tasks = {},
      session_id = "s",
      transcript_path = "/t.jsonl",
    }, 7)
    assert.same({ event = "Stop", at = 7, message = "Done." }, r)
  end)

  it("leave a tool's output behind", function()
    local r = record.compact({
      hook_event_name = "PostToolUse",
      tool_name = "Bash",
      tool_input = { command = "ls" },
      tool_response = { stdout = "secret.txt" },
    }, 3)
    assert.same(
      { event = "PostToolUse", at = 3, tool_name = "Bash", tool_input = { command = "ls" } },
      r
    )
  end)

  -- Inline mode reloads the buffer Claude wrote, by the path in the input.
  it("keep a write's path, however long what it wrote", function()
    local r = record.compact({
      hook_event_name = "PostToolUse",
      tool_name = "Write",
      tool_input = { file_path = "/src/net.lua", content = string.rep("x", record.TEXT_CAP * 3) },
      tool_response = { filePath = "/src/net.lua" },
    }, 3)
    assert.equals("/src/net.lua", r.tool_input.file_path)
    assert.is_true(#r.tool_input.content < record.TEXT_CAP + 40)
    local nb = record.compact({
      hook_event_name = "PostToolUse",
      tool_name = "NotebookEdit",
      tool_input = { notebook_path = "/src/a.ipynb", new_source = "x" },
    }, 3)
    assert.equals("/src/a.ipynb", nb.tool_input.notebook_path)
  end)

  -- End-of-task summaries routinely run past the cap; the corner wants the
  -- last paragraph, not the first 2000 bytes and a cut marker.
  it("keep the newest paragraph of a long reply", function()
    local paragraphs = {}
    for i = 1, 10 do
      table.insert(paragraphs, ("Paragraph %d says %s."):format(i, string.rep("x", 250)))
    end
    table.insert(paragraphs, "Final: all tests pass now.")
    local long = table.concat(paragraphs, "\n\n")
    local stop = record.compact({ hook_event_name = "Stop", last_assistant_message = long }, 1)
    assert.equals("Final: all tests pass now.", stop.message)
    local shown =
      record.compact({ hook_event_name = "MessageDisplay", delta = long, final = true }, 1)
    assert.equals("Final: all tests pass now.", shown.delta)
  end)

  -- A long turn overflows the ring; the prompt that opened it is what the
  -- title's clock counts from, so it outlives everything after it.
  it("keep the turn's prompt when the ring is full", function()
    local ring = {}
    record.push(ring, { event = "UserPromptSubmit", at = 1, synthetic = false })
    for i = 1, record.RING_MAX + 5 do
      record.push(ring, { event = "PreToolUse", at = i + 1 })
    end
    assert.equals(record.RING_MAX, #ring)
    assert.equals("UserPromptSubmit", ring[1].event)
    assert.equals(record.RING_MAX + 6, ring[#ring].at)
  end)

  it("drop the oldest record of a ring that has no prompt", function()
    local ring = {}
    for i = 1, record.RING_MAX + 1 do
      record.push(ring, { event = "PreToolUse", at = i })
    end
    assert.equals(record.RING_MAX, #ring)
    assert.equals(2, ring[1].at)
  end)

  it("mark synthetic prompts", function()
    local r = record.compact(
      { hook_event_name = "UserPromptSubmit", prompt = "<task-notification>\n…" },
      1
    )
    assert.is_true(r.synthetic)
    assert.is_false(
      record.compact({ hook_event_name = "UserPromptSubmit", prompt = "hi" }, 1).synthetic
    )
  end)

  it("cut long strings on a character boundary", function()
    assert.equals(
      string.rep("é", 1000) .. "… [1000 bytes more]",
      record.cap(string.rep("é", 1500), 2000)
    )
    -- 1 + 3*666 = 1999 bytes kept of 2101
    assert.equals(
      "a" .. string.rep("€", 666) .. "… [102 bytes more]",
      record.cap("a" .. string.rep("€", 700), 2000)
    )
  end)

  it("cut nested strings and leave the original alone", function()
    local input = { tool_input = { content = string.rep("x", 10) }, n = 3 }
    assert.same(
      { tool_input = { content = "xxxx… [6 bytes more]" }, n = 3 },
      record.cap(input, 4)
    )
    assert.equals(string.rep("x", 10), input.tool_input.content)
  end)

  it("tell the time in epoch milliseconds", function()
    local before = os.time() * 1000
    local now = record.now_ms()
    assert.is_true(now >= before and now < before + 2000)
  end)
end)
