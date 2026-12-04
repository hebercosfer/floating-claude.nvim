-- A file Claude wrote on disk during an inline turn, brought into its buffer:
-- the write told from a PostToolUse record, the buffer found by its path, the
-- reload done without a prompt, the changed lines flashed, and the inline lines
-- and the cursor kept on the code they were on.

local config = require("floating-claude.config")
local lines = require("floating-claude.inline.lines")
local reload = require("floating-claude.inline.reload")

local function flashes(buf)
  return vim.tbl_map(function(m)
    return { m[2], m[4].line_hl_group }
  end, vim.api.nvim_buf_get_extmarks(buf, reload.ns, 0, -1, { details = true }))
end

describe("inline reload", function()
  local dir, file, buf, flash_ms

  -- Write the file as Claude does, behind the buffer's back. The time is moved
  -- on, so the write never looks like the one the buffer was read from.
  local function claude_writes(content)
    vim.fn.writefile(content, file)
    local later = os.time() + 5
    vim.uv.fs_utime(file, later, later)
  end

  local function text()
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  before_each(function()
    config.setup({})
    flash_ms = reload.FLASH_MS
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    file = dir .. "/net.lua"
    vim.fn.writefile({ "one", "two", "three", "four", "five" }, file)
    vim.cmd("edit " .. vim.fn.fnameescape(file))
    buf = vim.api.nvim_get_current_buf()
  end)

  after_each(function()
    reload.FLASH_MS = flash_ms
    vim.o.autoread = true
    pcall(lines.clear, buf)
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    vim.fn.delete(dir, "rf")
    config.setup({})
  end)

  describe("written", function()
    it("is the path an edit or a write was made to", function()
      for _, tool in ipairs({ "Edit", "MultiEdit", "Write" }) do
        assert.equals(
          "/x/net.lua",
          reload.written({
            event = "PostToolUse",
            tool_name = tool,
            tool_input = { file_path = "/x/net.lua" },
          }),
          tool
        )
      end
      assert.equals(
        "/x/a.ipynb",
        reload.written({
          event = "PostToolUse",
          tool_name = "NotebookEdit",
          tool_input = { notebook_path = "/x/a.ipynb" },
        })
      )
    end)

    it("is nil for anything else", function()
      local function rec(event, tool, input)
        return { event = event, tool_name = tool, tool_input = input }
      end
      assert.is_nil(reload.written(rec("PostToolUse", "Read", { file_path = "/x" })))
      assert.is_nil(reload.written(rec("PreToolUse", "Edit", { file_path = "/x" })))
      assert.is_nil(reload.written(rec("PostToolUseFailure", "Edit", { file_path = "/x" })))
      assert.is_nil(reload.written(rec("PostToolUse", "Edit", nil)))
      assert.is_nil(reload.written(rec("PostToolUse", "Edit", { file_path = 3 })))
      assert.is_nil(reload.written(rec("PostToolUse", "Edit", { file_path = "" })))
    end)
  end)

  describe("buffer_for", function()
    it("finds the loaded buffer of a path, absolute or relative to Claude's cwd", function()
      assert.equals(buf, reload.buffer_for(file, "/elsewhere"))
      assert.equals(buf, reload.buffer_for("net.lua", dir))
      assert.equals(buf, reload.buffer_for(dir .. "/./net.lua", "/"))
    end)

    it("is nil for a file with no buffer, or one that is not loaded", function()
      assert.is_nil(reload.buffer_for(dir .. "/other.lua", dir))
      local other = dir .. "/other.lua"
      vim.fn.writefile({ "x" }, other)
      vim.cmd("badd " .. vim.fn.fnameescape(other))
      assert.is_nil(reload.buffer_for(other, dir))
    end)
  end)

  describe("reload", function()
    it("brings Claude's edit into an unmodified buffer, without a prompt", function()
      vim.o.autoread = false
      claude_writes({ "one", "two", "TWO", "three", "four", "five" })
      assert.equals("reloaded", reload.reload(buf))
      assert.same({ "one", "two", "TWO", "three", "four", "five" }, text())
      assert.is_false(vim.bo[buf].modified)
      -- Your 'autoread' is as it was, global and local.
      assert.is_false(vim.o.autoread)
      assert.is_nil(vim.api.nvim_get_option_value("autoread", { buf = buf, scope = "local" }))
    end)

    it("keeps a buffer's own autoread", function()
      vim.bo[buf].autoread = false
      claude_writes({ "one", "TWO", "three", "four", "five" })
      assert.equals("reloaded", reload.reload(buf))
      assert.is_false(vim.api.nvim_get_option_value("autoread", { buf = buf, scope = "local" }))
    end)

    it("flashes the lines that changed, and takes the flash down", function()
      reload.FLASH_MS = 50
      claude_writes({ "one", "-- a comment", "two", "THREE", "four", "five" })
      reload.reload(buf)
      assert.same({
        { 1, "FloatingClaudeInlineChanged" },
        { 3, "FloatingClaudeInlineChanged" },
      }, flashes(buf))
      assert.is_true(vim.wait(1000, function()
        return #flashes(buf) == 0
      end, 10))
    end)

    it("leaves a buffer you have changed alone, and says so", function()
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "ONE" })
      claude_writes({ "one", "TWO", "three", "four", "five" })
      assert.equals("modified", reload.reload(buf))
      assert.same({ "ONE", "two", "three", "four", "five" }, text())
      assert.same({}, flashes(buf))
    end)

    it("is unchanged when the file on disk is what the buffer holds", function()
      assert.equals("unchanged", reload.reload(buf))
      assert.same({}, flashes(buf))
    end)

    it("keeps the inline lines over their code, and takes in an edit at its edge", function()
      lines.render(buf, 2, { "▸ add a comment" }, { first_row = 1 })
      claude_writes({ "zero", "one", "-- a comment", "two", "three", "four", "five" })
      reload.reload(buf)
      -- "zero" moved the range down; the comment just above it joined it.
      assert.same({ 2, 4 }, { lines.range(buf) })
      local mark = vim.api.nvim_buf_get_extmarks(buf, lines.ns, 0, -1, { details = true })[1]
      assert.equals(2, mark[2])
      assert.equals("▸ add a comment", mark[4].virt_lines[1][1][1])
    end)

    it("keeps the inline lines over a range Claude rewrote", function()
      lines.render(buf, 2, { "▸ x" }, { first_row = 1 })
      claude_writes({ "one", "TWO", "THREE", "THREE AND A HALF", "four", "five" })
      reload.reload(buf)
      assert.same({ 1, 3 }, { lines.range(buf) })
    end)

    it("keeps the cursor on the code it was on", function()
      vim.api.nvim_win_set_cursor(0, { 4, 2 })
      claude_writes({ "zero", "one", "two", "three", "four", "five" })
      reload.reload(buf)
      assert.same({ 5, 2 }, vim.api.nvim_win_get_cursor(0))
      assert.equals("four", vim.api.nvim_get_current_line())
    end)

    it("is not taken for a change of yours by lines that are fading", function()
      config.setup({ inline = { linger_ms = false } })
      lines.render(buf, 2, { "▸ x" }, { first_row = 1 })
      lines.release(buf)
      claude_writes({ "one", "TWO", "three", "four", "five" })
      reload.reload(buf)
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      assert.is_not_nil(lines.range(buf))
    end)

    it("does not mind a buffer that is gone", function()
      local gone = buf
      vim.api.nvim_buf_delete(buf, { force = true })
      assert.is_nil(reload.reload(gone))
    end)
  end)
end)
