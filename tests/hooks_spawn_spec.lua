-- Spawning Claude with the listener: the command gains `--settings <file>`,
-- the window layer tells the listener where Claude is, and Claude's exit takes
-- the port and the file with it. A shell script stands in for `claude`,
-- writing the arguments it was given to a file.

local config = require("floating-claude.config")
local post = dofile(vim.fn.fnamemodify("tests/helpers/post.lua", ":p"))
local session = require("floating-claude.hooks.session")
local state = require("floating-claude.state")
local terminal = require("floating-claude.terminal")

describe("spawning Claude", function()
  local compat, hooks_ready, script, argv_out, saved_home

  before_each(function()
    config.setup({ version_check = false })
    compat = require("floating-claude.compat")
    hooks_ready = compat.hooks_ready
    compat.hooks_ready = function()
      return true
    end
    script, argv_out = vim.fn.tempname(), vim.fn.tempname()
    vim.fn.writefile({ "#!/bin/sh", 'printf "%s\\n" "$@" > "$ARGV_OUT"', "sleep 30" }, script)
    vim.fn.setfperm(script, "rwxr-xr-x")
    state.announced = nil
  end)

  after_each(function()
    if saved_home then
      vim.env.HOME = saved_home
      saved_home = nil
    end
    terminal.close()
    state.subscribe("spy", nil)
    compat.hooks_ready = hooks_ready
    vim.cmd("silent! only")
    config.setup({})
  end)

  local function spawn(cmd)
    terminal.spawn(cmd or script, { ARGV_OUT = argv_out }, nil, false)
    assert.is_true(vim.wait(3000, function()
      return vim.uv.fs_stat(argv_out) ~= nil and #vim.fn.readfile(argv_out) > 0
    end))
    return vim.fn.readfile(argv_out)
  end

  -- "~/<script>" then resolves to the stand-in; after_each puts $HOME back.
  local function home_is_script_dir()
    saved_home = vim.env.HOME
    vim.env.HOME = vim.fs.dirname(script)
  end

  it("passes --settings <file> to Claude", function()
    local argv = spawn()
    assert.equals("--settings", argv[1])
    assert.truthy(vim.uv.fs_stat(argv[2]))
    assert.is_true(session.active())
  end)

  -- claudecode.nvim hands terminal_cmd over as written, "~/.claude/local/claude"
  -- included; jobstart does not expand a "~" in an argv, so the plugin does.
  it("starts a command that begins with ~", function()
    home_is_script_dir()
    local argv = spawn("~/" .. vim.fs.basename(script) .. " --resume")
    assert.same({ "--resume", "--settings" }, { argv[1], argv[2] })
    assert.is_true(session.active())
  end)

  -- Only the binary is expanded: a "~" in an argument reaches Claude as written.
  it("leaves the rest of a ~ command as it was written", function()
    home_is_script_dir()
    local argv = spawn("~/" .. vim.fs.basename(script) .. " --add-dir ~/x")
    assert.same({ "--add-dir", "~/x", "--settings" }, { argv[1], argv[2], argv[3] })
  end)

  it("removes the file and closes the port when Claude exits", function()
    spawn()
    local info = session.info()
    vim.fn.jobstop(state.jobid)
    assert.is_true(vim.wait(3000, function()
      return vim.uv.fs_stat(info.settings_path) == nil
    end))
    assert.equals(0, post.sync(info.port, "t", "{}").code)
  end)

  -- Where Claude runs is where its @-mentions are resolved (inline mode).
  describe("Claude's working directory", function()
    local home

    before_each(function()
      home = vim.fn.getcwd()
    end)

    after_each(function()
      vim.cmd("cd " .. vim.fn.fnameescape(home))
    end)

    it("is Neovim's when claudecode.nvim gives none", function()
      spawn()
      assert.equals(vim.fn.getcwd(), state.cwd)
    end)

    it("is the one claudecode.nvim gives, made absolute", function()
      local dir = vim.fn.tempname()
      vim.fn.mkdir(dir .. "/sub", "p")
      vim.cmd("cd " .. vim.fn.fnameescape(dir))
      terminal.spawn(script, { ARGV_OUT = argv_out }, { cwd = "sub" }, false)
      assert.equals(dir .. "/sub", state.cwd)
    end)

    it("is forgotten when Claude exits, or is closed", function()
      spawn()
      vim.fn.jobstop(state.jobid)
      assert.is_true(vim.wait(3000, function()
        return not state.buf_valid()
      end))
      assert.is_nil(state.cwd)
      spawn()
      terminal.close()
      assert.is_nil(state.cwd)
    end)
  end)

  it("passes the command untouched on the fallback", function()
    config.setup({ version_check = false, hooks = false })
    local argv = spawn()
    assert.is_nil(vim.tbl_contains(argv, "--settings") or nil)
    assert.is_false(session.active())
  end)

  -- :q, <C-w>c or :only on the float bypass the plugin's own moves.
  it("tells the listener when the float is closed by hand", function()
    spawn()
    local seen = {}
    state.subscribe("spy", function(mode)
      table.insert(seen, mode)
    end)
    vim.api.nvim_win_close(state.win, true)
    assert.is_true(vim.wait(500, function()
      return seen[1] == "hidden"
    end))
  end)

  -- Claude's dialog takes Enter, 1 or y: a float that came back on its own
  -- must not hand it the keys you were typing elsewhere.
  it("brings the float back on a request without entering insert mode", function()
    spawn()
    terminal.minimize()
    -- Headless Neovim never applies a pending :startinsert, so watch for it.
    local inserted, cmd = false, vim.cmd
    vim.cmd = setmetatable({}, {
      __call = function(_, c, ...)
        inserted = inserted or c == "startinsert"
        return cmd(c, ...)
      end,
      __index = cmd,
    })
    session.inject({
      event = "PermissionRequest",
      at = require("floating-claude.hooks.record").now_ms(),
      tool_name = "Bash",
      tool_input = { command = "rm -rf build" },
    })
    vim.wait(50)
    vim.cmd = cmd
    assert.equals("float", state.mode())
    assert.is_false(inserted, "an automatic restore entered insert mode")
  end)

  -- Inline mode must not paste over a draft of yours, and the screen cannot
  -- tell one from the prompt Claude Code suggests: what you typed can.
  describe("watching what is typed into Claude", function()
    local send = require("floating-claude.inline.send")
    local record = require("floating-claude.hooks.record")
    local paste, box_readable

    before_each(function()
      paste = vim.paste
      -- The script that stands in for Claude draws no input box.
      box_readable = send.box_readable
      send.box_readable = function()
        return true
      end
    end)

    after_each(function()
      send.box_readable = box_readable
      send.unwatch_typing()
      vim.paste = paste
    end)

    local function type_into_claude()
      vim.api.nvim_set_current_win(state.win)
      vim.paste({ "a draft" }, -1)
    end

    local function submit(extra)
      session.inject(vim.tbl_extend("force", {
        event = "UserPromptSubmit",
        at = record.now_ms(),
        prompt = "go",
        synthetic = false,
      }, extra or {}))
    end

    it("starts when Claude does, and forgets the draft once Claude takes a prompt", function()
      spawn()
      assert.is_false(send.typed())
      type_into_claude()
      assert.is_true(send.typed())
      submit()
      assert.is_false(send.typed())
      assert.is_nil(send.typed_at())
    end)

    -- After a turn the box holds Claude Code's suggestion, never "": what it
    -- reads at the Stop is what a stray key later leaves it as.
    describe("at a Stop", function()
      local parser = require("floating-claude.parser")
      local original, now_ms, screen, clock

      before_each(function()
        original, now_ms, clock = parser.input_draft, record.now_ms, 1000
        parser.input_draft = function()
          return screen
        end
        record.now_ms = function()
          return clock
        end
      end)

      after_each(function()
        parser.input_draft = original
        record.now_ms = now_ms
      end)

      local function stop()
        session.inject({ event = "Stop", at = record.now_ms(), message = "Done." })
      end

      -- The screen may not show a key that went in a few ms before the Stop: a
      -- box read then that looks empty is no proof the draft is gone.
      it("keeps a key typed just before it, the box not redrawn yet", function()
        spawn()
        type_into_claude()
        clock = clock + 20
        screen = ""
        stop()
        assert.is_true(send.typed())
      end)

      it("keeps a draft the box holds then", function()
        spawn()
        type_into_claude()
        clock = clock + 2000
        screen = "a draft"
        stop()
        assert.is_true(send.typed())
      end)

      it("keeps a key typed well before it, too: the next read of the box clears it", function()
        spawn()
        screen = "Fix the test"
        stop()
        type_into_claude()
        clock = clock + 2000
        stop()
        assert.is_true(send.typed())
        send.note_box(screen)
        assert.is_false(send.typed())
      end)

      it("learns the box when nothing is typed: a key that leaves it so is no draft", function()
        spawn()
        screen = "Fix the test"
        stop()
        type_into_claude()
        assert.is_true(send.typed())
        clock = clock + 2000
        send.note_box("Fix the test")
        assert.is_false(send.typed())
      end)
    end)

    it("does not take a prompt Claude Code submitted itself for the draft's", function()
      spawn()
      type_into_claude()
      submit({ synthetic = true })
      assert.is_true(send.typed())
    end)

    it("stops when Claude does", function()
      spawn()
      vim.fn.jobstop(state.jobid)
      assert.is_true(vim.wait(3000, function()
        return not state.buf_valid()
      end))
      assert.equals(paste, vim.paste)
    end)

    it("stops when Claude is closed", function()
      spawn()
      assert.is_not.equals(paste, vim.paste)
      terminal.close()
      assert.equals(paste, vim.paste)
    end)

    it("is not started with inline mode turned off", function()
      config.setup({ version_check = false, inline = { enabled = false } })
      spawn()
      assert.equals(paste, vim.paste)
      type_into_claude()
      assert.is_false(send.typed())
    end)
  end)

  -- Nothing is left to say how an inline request ends once the Claude it went to
  -- has gone, and it would hold the one place for good.
  describe("an inline request in flight", function()
    local inline = require("floating-claude.inline")
    local input = require("floating-claude.inline.input")
    local lines = require("floating-claude.inline.lines")
    local send = require("floating-claude.inline.send")
    local parser = require("floating-claude.parser")
    local file, buf, open, paste, notify, notes, parser_draft

    local function shown()
      local found = vim.api.nvim_buf_get_extmarks(buf, lines.ns, 0, -1, { details = true })
      return found[1]
          and vim.tbl_map(function(chunks)
            return chunks[1][1]
          end, found[1][4].virt_lines)
        or nil
    end

    local function ask()
      inline.ask({ line1 = 1, line2 = 2, mode = "session" })
    end

    before_each(function()
      file = vim.fn.tempname() .. ".lua"
      vim.fn.writefile({ "one", "two" }, file)
      vim.cmd("edit " .. vim.fn.fnameescape(file))
      buf = vim.api.nvim_get_current_buf()
      open, paste, notify, notes = input.open, send.paste, vim.notify, {}
      input.open = function(opts)
        opts.on_submit("add a retry")
      end
      send.paste = function() end
      vim.notify = function(msg)
        -- Not the editor's own chatter (an LSP client attaching to the temp file).
        if not msg:find("^Attached to LSP") then
          table.insert(notes, msg)
        end
      end
      -- The script that stands in for Claude draws no input box, which the gate
      -- reads as a draft: give it an empty one.
      parser_draft = parser.input_draft
      parser.input_draft = function()
        return ""
      end
    end)

    after_each(function()
      inline.clear(buf)
      parser.input_draft = parser_draft
      input.open, send.paste, vim.notify = open, paste, notify
      vim.cmd("enew")
      vim.api.nvim_buf_delete(buf, { force = true })
      vim.fn.delete(file)
    end)

    it("ends as failed when Claude exits, and lets the next one go", function()
      spawn()
      ask()
      assert.is_true(session.inline_active())
      vim.fn.jobstop(state.jobid)
      assert.is_true(vim.wait(3000, function()
        return not state.buf_valid()
      end))
      assert.same({ "▸ add a retry", "Claude exited · start it with :ClaudeCode" }, shown())
      assert.is_false(session.inline_active())
      assert.same({}, notes)
    end)

    -- What happens to an inline request is the least of it: Claude gone, the
    -- session must go too, the port and the settings file with it.
    describe("that fails to end", function()
      local exited

      before_each(function()
        exited = inline.claude_exited
        inline.claude_exited = function()
          error("boom")
        end
      end)

      after_each(function()
        inline.claude_exited = exited
      end)

      it("does not keep the session from stopping when Claude exits", function()
        spawn()
        local info = session.info()
        vim.fn.jobstop(state.jobid)
        assert.is_true(vim.wait(3000, function()
          return not state.buf_valid()
        end))
        assert.is_false(session.active())
        assert.is_nil(vim.uv.fs_stat(info.settings_path))
      end)

      it("does not keep the session from stopping when Claude is closed", function()
        spawn()
        local info = session.info()
        assert.has_no.errors(terminal.close)
        assert.is_false(session.active())
        assert.is_nil(vim.uv.fs_stat(info.settings_path))
      end)
    end)

    it("ends as failed when Claude is closed", function()
      spawn()
      ask()
      terminal.close()
      assert.same({ "▸ add a retry", "Claude exited · start it with :ClaudeCode" }, shown())
      assert.is_false(session.inline_active())
    end)
  end)

  it("tells the listener when Claude is minimized", function()
    spawn()
    local seen = {}
    state.subscribe("spy", function(mode)
      table.insert(seen, mode)
    end)
    terminal.minimize()
    assert.same({ "corner" }, seen)
  end)
end)
