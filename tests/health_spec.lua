-- :checkhealth floating-claude, the inline mode section: what it tells you
-- about the things inline mode leans on (Claude's hooks, a claudecode.nvim that
-- can show an edit unified, the key, and the command a headless request runs),
-- and what it says when one is missing. Everything the section asks is stubbed,
-- so the specs say what it reports, not what happens to be installed.

local compat = require("floating-claude.compat")
local config = require("floating-claude.config")
local health = require("floating-claude.health")
local keymaps = require("floating-claude.keymaps")
local session = require("floating-claude.hooks.session")
local state = require("floating-claude.state")

describe("health: inline mode", function()
  local reported, saved, buffers, answers, asked, claudecode
  -- Which commands are executables: what is installed here is not the spec's say.
  local executable, found

  -- What the section said, in order.
  local function say(level)
    return function(msg, advice)
      table.insert(reported, { level = level, msg = msg, advice = advice })
    end
  end

  local function lines(level)
    return vim.tbl_filter(function(r)
      return r.level == level
    end, reported)
  end

  local function mentions(entries, needle)
    for _, r in ipairs(entries) do
      if r.msg:find(needle, 1, true) then
        return r
      end
    end
  end

  local function claude_running()
    local buf = vim.api.nvim_create_buf(false, true)
    table.insert(buffers, buf)
    state.buf = buf
  end

  before_each(function()
    reported, buffers = {}, {}
    saved = {
      start = vim.health.start,
      ok = vim.health.ok,
      warn = vim.health.warn,
      info = vim.health.info,
      error = vim.health.error,
      unified_diff = compat.unified_diff,
      cli_version = compat.cli_version,
      claudecode = compat.claudecode,
      info_fn = session.info,
    }
    for _, level in ipairs({ "start", "ok", "warn", "info", "error" }) do
      vim.health[level] = say(level)
    end
    -- What the CLI says its version is, and the command it was asked about.
    answers, asked = { cli = "2.1.318", unified = true }, {}
    claudecode = package.loaded["claudecode"]
    compat.unified_diff = function()
      return answers.unified
    end
    compat.cli_version = function(cmd)
      table.insert(asked, cmd)
      return answers.cli
    end
    compat.claudecode = function()
      return { installed = true, problems = {} }
    end
    session.info = function()
      return { active = true, port = 40321 }
    end
    executable, found = vim.fn.executable, { claude = true }
    vim.fn.executable = function(name)
      return found[name] and 1 or 0
    end
    config.setup({})
    keymaps.apply()
  end)

  after_each(function()
    vim.fn.executable = executable
    for _, level in ipairs({ "start", "ok", "warn", "info", "error" }) do
      vim.health[level] = saved[level]
    end
    compat.unified_diff, compat.cli_version, compat.claudecode =
      saved.unified_diff, saved.cli_version, saved.claudecode
    package.loaded["claudecode"] = claudecode
    session.info = saved.info_fn
    for _, b in ipairs(buffers) do
      if vim.api.nvim_buf_is_valid(b) then
        vim.api.nvim_buf_delete(b, { force = true })
      end
    end
    state.buf = -1
    config.setup({})
    keymaps.apply()
  end)

  it("is asked once by :checkhealth, which uses the answer for both of its checks", function()
    package.loaded["claudecode"] = { state = { config = { terminal_cmd = "mine" } } }
    health.check()
    assert.same({ "mine" }, asked)
    assert.truthy(mentions(lines("ok"), "Claude Code 2.1.318"))
    assert.truthy(mentions(lines("ok"), "carries the hooks"))
  end)

  it("is a section of its own", function()
    health.inline()
    assert.equals("start", reported[1].level)
    assert.equals("floating-claude.nvim: inline mode", reported[1].msg)
  end)

  it("reports nothing wrong when everything is there", function()
    claude_running()
    health.inline()
    assert.same({}, lines("warn"))
    assert.same({}, lines("error"))
    assert.truthy(mentions(lines("ok"), "hooks"))
    assert.truthy(mentions(lines("ok"), "unified diff"))
    assert.truthy(mentions(lines("ok"), "<leader>ai"))
  end)

  it("says it is off, and asks nothing else, with inline.enabled = false", function()
    config.setup({ inline = { enabled = false } })
    compat.unified_diff = function()
      error("asked")
    end
    health.inline()
    assert.equals(1, #lines("info"))
    assert.truthy(lines("info")[1].msg:find("inline.enabled = false", 1, true))
    assert.same({}, lines("warn"))
  end)

  describe("hooks", function()
    it("warns, with the reason, when this Claude is read off the screen", function()
      claude_running()
      session.info = function()
        return { active = false, reason = "hooks = false in setup()" }
      end
      health.inline()
      local warn = mentions(lines("warn"), "hooks = false in setup()")
      assert.truthy(warn, "the reason was not given")
      assert.truthy(warn.msg:find("claude -p", 1, true), "what happens instead was not said")
      assert.truthy(warn.msg:find("inline.fallback", 1, true), "what decides it was not said")
      assert.is_nil(warn.msg:find("refuses every", 1, true))
      assert.truthy(warn.advice and #warn.advice > 0, "no way back was given")
      -- The floor is read from compat, never repeated in the section.
      assert.truthy(table.concat(warn.advice, " "):find(compat.minimum.hooks, 1, true))
    end)

    it(
      "says a session request is refused, not asked of a claude -p, with fallback = false",
      function()
        config.setup({ inline = { fallback = false } })
        claude_running()
        session.info = function()
          return { active = false, reason = "hooks = false in setup()" }
        end
        health.inline()
        local warn = mentions(lines("warn"), "hooks = false in setup()")
        assert.truthy(warn)
        assert.truthy(warn.msg:find("refuses every session request", 1, true))
        assert.is_nil(warn.msg:find("claude -p", 1, true))
      end
    )

    it("says the command line still refuses a session request when it falls back", function()
      claude_running()
      session.info = function()
        return { active = false, reason = "hooks = false in setup()" }
      end
      health.inline()
      local warn = mentions(lines("warn"), "hooks = false in setup()")
      assert.truthy(warn)
      assert.truthy(warn.msg:find(":FloatingClaudeInline session", 1, true))
    end)

    it("asks the CLI when Claude is not running yet, and warns when it is too old", function()
      -- Older than any floor there will be.
      answers.cli = "2.0.0"
      health.inline()
      local warn = mentions(lines("warn"), "Claude Code 2.0.0 is older than")
      assert.truthy(warn)
      assert.truthy(warn.msg:find(compat.minimum.hooks, 1, true))
      assert.truthy(warn.msg:find("claude -p", 1, true))
    end)

    it("asks about the command claudecode.nvim launches, not about `claude`", function()
      package.loaded["claudecode"] =
        { state = { config = { terminal_cmd = "~/.claude/local/claude" } } }
      health.inline()
      assert.same({ "~/.claude/local/claude" }, asked)
    end)

    it("asks about `claude` when claudecode.nvim names no command", function()
      package.loaded["claudecode"] = { state = { config = { terminal_cmd = "" } } }
      health.inline()
      assert.same({ "claude" }, asked)
    end)

    it("takes the version it is given instead of asking again", function()
      compat.cli_version = function()
        error("asked again")
      end
      health.inline("claude", "2.1.318")
      assert.truthy(mentions(lines("ok"), "hooks"))
      assert.same({}, lines("warn"))
    end)

    it("does not ask again about a version the caller could not read", function()
      compat.cli_version = function()
        error("asked again")
      end
      health.inline("claude", false)
      assert.truthy(mentions(lines("warn"), "could not read"))
    end)

    it("warns that a command with its own --settings turns it off", function()
      package.loaded["claudecode"] =
        { state = { config = { terminal_cmd = "claude --settings /tmp/mine.json" } } }
      health.inline()
      local warn = mentions(lines("warn"), "--settings")
      assert.truthy(warn, "the command's own --settings was not named")
      assert.truthy(warn.msg:find("claude -p", 1, true))
      assert.truthy(warn.advice and #warn.advice > 0)
      assert.is_nil(mentions(lines("ok"), "hooks"))
    end)

    it("hedges when the version cannot be read, rather than say it refuses", function()
      answers.cli = nil
      health.inline()
      local warn = mentions(lines("warn"), "could not read")
      assert.truthy(warn)
      assert.is_nil(warn.msg:find("refuse", 1, true))
      assert.truthy(table.concat(warn.advice, " "):find("another path", 1, true))
      assert.is_nil(mentions(lines("ok"), "hooks"))
    end)

    it("is satisfied by a CLI that carries them, while Claude is not running", function()
      health.inline()
      assert.truthy(mentions(lines("ok"), "hooks"))
      assert.same({}, lines("warn"))
    end)

    it("warns about hooks = false before Claude has started", function()
      config.setup({ hooks = false })
      health.inline()
      assert.truthy(mentions(lines("warn"), "hooks = false"))
    end)
  end)

  describe("inline.fallback", function()
    local function unheard()
      claude_running()
      session.info = function()
        return { active = false, reason = "hooks = false in setup()" }
      end
    end

    for _, value in ipairs({ "headless", true, false }) do
      it(("says nothing of it when it is %s"):format(vim.inspect(value)), function()
        config.setup({ inline = { fallback = value } })
        health.inline()
        assert.same({}, lines("warn"))
        assert.is_nil(mentions(reported, "not recognised"))
      end)
    end

    it('treats true as "headless"', function()
      config.setup({ inline = { fallback = true } })
      unheard()
      health.inline()
      local warn = mentions(lines("warn"), "hooks = false in setup()")
      assert.truthy(warn)
      assert.truthy(warn.msg:find("claude -p", 1, true))
      assert.is_nil(warn.msg:find("refuses every session request", 1, true))
    end)

    for _, value in ipairs({ "heedless", "session", "", 1, {} }) do
      describe(("with %s"):format(vim.inspect(value)), function()
        before_each(function()
          config.setup({ inline = { fallback = value } })
        end)

        it("warns that it is not recognised, and what is accepted", function()
          health.inline()
          local warn = mentions(lines("warn"), "inline.fallback")
          assert.truthy(warn, "the value was not called out")
          assert.truthy(warn.msg:find("not recognised", 1, true))
          assert.truthy(warn.msg:find(vim.inspect(value), 1, true), "the value was not shown")
          assert.truthy(warn.msg:find("treated as false", 1, true), "what it does was not said")
          local advice = table.concat(warn.advice or {}, " ")
          assert.truthy(advice:find('"headless"', 1, true))
          assert.truthy(advice:find("true", 1, true))
          assert.truthy(advice:find("false", 1, true))
        end)

        it(
          "is treated as false: a request with no hooks is refused, not asked elsewhere",
          function()
            unheard()
            health.inline()
            local warn = mentions(lines("warn"), "hooks = false in setup()")
            assert.truthy(warn)
            assert.truthy(warn.msg:find("refuses every session request", 1, true))
            assert.is_nil(warn.msg:find("claude -p", 1, true))
          end
        )

        it("does not also warn that the fallback cannot run its command", function()
          found.claude = false
          health.inline()
          assert.equals(1, #vim.tbl_filter(function(r)
            return r.msg:find("inline.fallback", 1, true)
          end, lines("warn")))
          assert.is_nil(mentions(lines("warn"), "is on, but"))
        end)
      end)
    end

    it("warns of a value it does not recognise in headless mode too, without a refusal", function()
      config.setup({ inline = { mode = "headless", fallback = "heedless" } })
      health.inline()
      local warn = mentions(lines("warn"), "not recognised")
      assert.truthy(warn)
      assert.truthy(warn.msg:find('"heedless"', 1, true))
      assert.truthy(warn.msg:find("treated as false", 1, true))
      -- With the mode headless no request waits on a session, so none is refused.
      assert.is_nil(warn.msg:find("refused", 1, true))
      assert.truthy(warn.msg:find('inline.mode = "headless"', 1, true))
      assert.truthy(warn.advice and #warn.advice > 0)
    end)
  end)

  describe("the unified diff", function()
    it("warns that edits open in claudecode.nvim's own layout, in a new tab", function()
      answers.unified = false
      health.inline()
      local warn = mentions(lines("warn"), "unified diff")
      assert.truthy(warn)
      assert.truthy(warn.msg:find("own layout", 1, true))
      assert.truthy(warn.msg:find("new tab", 1, true))
      assert.truthy(warn.advice and #warn.advice > 0)
    end)

    it("leaves it to the claudecode.nvim error when it is not installed", function()
      answers.unified = false
      compat.claudecode = function()
        return { installed = false, problems = {} }
      end
      health.inline()
      assert.is_nil(mentions(lines("warn"), "unified diff"))
    end)

    it("says so, without a warning, when you asked for a tab", function()
      config.setup({ inline = { diff_in_window = false } })
      health.inline()
      assert.same({}, lines("warn"))
      assert.truthy(mentions(lines("info"), "inline.diff_in_window = false"))
    end)
  end)

  it("says when a session request's edits follow the session's mode", function()
    config.setup({ inline = { review_edits = false } })
    health.inline()
    assert.same({}, lines("warn"))
    assert.truthy(mentions(lines("info"), "inline.review_edits = false"))
  end)

  it("does not promise your window when inline.diff_layout = false", function()
    config.setup({ inline = { diff_layout = false } })
    health.inline()
    assert.same({}, lines("warn"))
    assert.is_nil(mentions(lines("ok"), "unified diff"))
    assert.truthy(mentions(lines("info"), "inline.diff_layout = false"))
  end)

  describe("the key", function()
    it("names it, in both modes", function()
      health.inline()
      local ok = mentions(lines("ok"), "<leader>ai")
      assert.truthy(ok)
      assert.truthy(ok.msg:find("visual", 1, true))
    end)

    it("says not mapped when keymaps.inline = false", function()
      config.setup({ keymaps = { inline = false } })
      keymaps.apply()
      health.inline()
      local info = mentions(lines("info"), "not mapped")
      assert.truthy(info)
      assert.truthy(info.msg:find(":FloatingClaudeInline", 1, true))
      assert.same({}, lines("warn"))
    end)

    it("warns when a mapping of your own holds the key", function()
      -- Ours off first, or the mapping of your own would replace ours instead
      -- of being there before it.
      config.setup({ keymaps = { inline = false } })
      keymaps.apply()
      vim.keymap.set("n", "<leader>ai", "<Nop>", { desc = "mine" })
      config.setup({})
      keymaps.apply()
      health.inline()
      vim.keymap.del("n", "<leader>ai")
      local warn = mentions(lines("warn"), "<leader>ai")
      assert.truthy(warn)
      assert.truthy(warn.msg:find("not mapped", 1, true))
      assert.truthy(warn.msg:find("normal", 1, true))
      assert.is_nil(warn.msg:find("visual", 1, true), "the visual mapping is ours and was set")
    end)

    it("warns when setup() has not mapped it", function()
      keymaps.apply()
      -- A re-apply with the feature off leaves nothing of ours behind.
      config.options.inline.enabled = false
      keymaps.apply()
      config.options.inline.enabled = true
      health.inline()
      assert.truthy(mentions(lines("warn"), "not mapped"))
    end)

    describe("for headless", function()
      it("names it, in both modes", function()
        health.inline()
        local ok = mentions(lines("ok"), "<leader>ah")
        assert.truthy(ok)
        assert.truthy(ok.msg:find("visual", 1, true))
        assert.truthy(ok.msg:find("claude -p", 1, true))
      end)

      it("says not mapped when keymaps.inline_headless = false, naming the command", function()
        config.setup({ keymaps = { inline_headless = false } })
        keymaps.apply()
        health.inline()
        local info = mentions(lines("info"), "keymaps.inline_headless")
        assert.truthy(info)
        assert.truthy(info.msg:find(":FloatingClaudeInline headless", 1, true))
        assert.same({}, lines("warn"))
        assert.truthy(mentions(lines("ok"), "<leader>ai"), "the other key is still named")
      end)

      it("warns when a mapping of your own holds the key, and points at its option", function()
        config.setup({ keymaps = { inline_headless = false } })
        keymaps.apply()
        vim.keymap.set("x", "<leader>ah", "<Nop>", { desc = "mine" })
        config.setup({})
        keymaps.apply()
        health.inline()
        vim.keymap.del("x", "<leader>ah")
        local warn = mentions(lines("warn"), "<leader>ah")
        assert.truthy(warn)
        assert.truthy(warn.msg:find("visual", 1, true))
        assert.is_nil(warn.msg:find("normal", 1, true), "the normal mapping is ours and was set")
        assert.truthy(table.concat(warn.advice or {}, " "):find("keymaps.inline_headless", 1, true))
      end)
    end)
  end)
  describe("the command a headless request runs", function()
    it("is information, not a warning, with session mode the default and no fallback", function()
      config.setup({ inline = { fallback = false } })
      found.claude = false
      health.inline()
      assert.same({}, lines("warn"))
      local info = mentions(lines("info"), "`claude`")
      assert.truthy(info)
      assert.truthy(info.msg:find("not an executable", 1, true))
      assert.truthy(info.msg:find("session mode", 1, true))
      assert.is_nil(info.msg:find("inline.fallback", 1, true))
    end)

    describe("while inline.fallback is on", function()
      it("warns, with what is lost and a way back, when it cannot run", function()
        found.claude = false
        health.inline()
        local warn = mentions(lines("warn"), "inline.fallback")
        assert.truthy(warn, "the fallback was not said to be lost")
        assert.truthy(warn.msg:find("`claude`", 1, true))
        assert.truthy(warn.msg:find("inline.headless.cmd", 1, true))
        -- What happens is not a refusal: the request goes, and fails on the lines.
        assert.truthy(warn.msg:find("still", 1, true), "what happens instead was not said")
        assert.truthy(warn.msg:find("claude -p", 1, true))
        assert.truthy(
          warn.msg:find('"cannot run claude"', 1, true),
          "what the lines say was not given"
        )
        assert.is_nil(warn.msg:find("refused", 1, true))
        local advice = table.concat(warn.advice or {}, " ")
        assert.truthy(advice:find("inline.headless.cmd", 1, true), "no way back was given")
        assert.truthy(advice:find("inline.fallback = false", 1, true))
      end)

      it("warns the same when no command is named", function()
        config.setup({ inline = { headless = { cmd = {} } } })
        health.inline()
        local warn = mentions(lines("warn"), "inline.fallback")
        assert.truthy(warn)
        assert.truthy(warn.msg:find("names no command", 1, true))
        assert.is_nil(warn.msg:find("refused", 1, true))
        assert.truthy(warn.advice and #warn.advice > 0)
      end)

      it("says it once: the information it would repeat is left out", function()
        found.claude = false
        health.inline()
        assert.is_nil(mentions(lines("info"), "`claude`"))
        assert.is_nil(mentions(lines("info"), "does not need it"))
        assert.equals(1, #vim.tbl_filter(function(r)
          return r.msg:find("not an executable", 1, true)
        end, reported))
      end)

      it(
        "does not say, anywhere, that the fallback runs a request or that it is refused",
        function()
          found.claude = false
          health.inline()
          for _, r in ipairs(reported) do
            assert.is_nil(r.msg:find("runs a request", 1, true), r.msg)
            assert.is_nil(r.msg:find("is refused", 1, true), r.msg)
          end
        end
      )

      it("does not warn when the command can run", function()
        health.inline()
        assert.same({}, lines("warn"))
      end)

      it("warns the same with fallback = true", function()
        config.setup({ inline = { fallback = true } })
        found.claude = false
        health.inline()
        assert.truthy(mentions(lines("warn"), "inline.fallback"))
      end)

      it(
        "says about hooks that a claude -p that cannot run fails, not that it stands in",
        function()
          found.claude = false
          claude_running()
          session.info = function()
            return { active = false, reason = "hooks = false in setup()" }
          end
          health.inline()
          local warn = mentions(lines("warn"), "hooks = false in setup()")
          assert.truthy(warn)
          assert.truthy(warn.msg:find("fails", 1, true))
          assert.truthy(warn.msg:find("cannot run", 1, true))
          assert.truthy(warn.msg:find(":FloatingClaudeInline session", 1, true))
          -- Neither the plain fallback's promise nor a refusal that does not happen.
          assert.is_nil(warn.msg:find("separate", 1, true))
          assert.is_nil(warn.msg:find("refuses every session request", 1, true))
        end
      )

      it("still says about hooks that a claude -p stands in, when it can run", function()
        claude_running()
        session.info = function()
          return { active = false, reason = "hooks = false in setup()" }
        end
        health.inline()
        local warn = mentions(lines("warn"), "hooks = false in setup()")
        assert.truthy(warn)
        assert.truthy(warn.msg:find("claude -p", 1, true))
        assert.is_nil(warn.msg:find("refuses every session request", 1, true))
      end)
    end)

    it("does not warn about the fallback in headless mode, where there is none", function()
      config.setup({ inline = { mode = "headless" } })
      found.claude = false
      health.inline()
      assert.is_nil(mentions(lines("warn"), "inline.fallback"))
      assert.truthy(mentions(lines("warn"), "every request on the key fails"))
    end)

    it("says it can run, in the default mode, as information", function()
      health.inline()
      assert.truthy(mentions(lines("info"), "`claude` is an executable"))
      assert.is_nil(mentions(lines("ok"), "`claude`"))
    end)

    it("is checked by the command's first word, as configured", function()
      config.setup({ inline = { mode = "headless", headless = { cmd = { "npx", "claude" } } } })
      found = { npx = true }
      health.inline()
      assert.truthy(mentions(lines("ok"), "`npx` is an executable"))
    end)

    describe('with inline.mode = "headless"', function()
      before_each(function()
        config.setup({ inline = { mode = "headless" } })
        keymaps.apply()
      end)

      it("is satisfied by a command it can run", function()
        health.inline()
        assert.truthy(mentions(lines("ok"), "`claude` is an executable"))
        assert.same({}, lines("warn"))
      end)

      it("warns, with what is lost and a way back, when it cannot", function()
        found.claude = false
        health.inline()
        local warn = mentions(lines("warn"), "`claude`")
        assert.truthy(warn)
        assert.truthy(warn.msg:find("inline.headless.cmd", 1, true))
        assert.truthy(warn.msg:find("every request on the key fails", 1, true))
        assert.truthy(warn.advice and #warn.advice > 0)
      end)

      it("warns when no command is named", function()
        config.setup({ inline = { mode = "headless", headless = { cmd = {} } } })
        health.inline()
        local warn = mentions(lines("warn"), "names no command")
        assert.truthy(warn)
        assert.truthy(warn.advice and #warn.advice > 0)
      end)

      it("does not warn about hooks Claude is not heard through, which it does not need", function()
        claude_running()
        session.info = function()
          return { active = false, reason = "hooks = false in setup()" }
        end
        health.inline()
        assert.same({}, lines("warn"))
        local info = mentions(lines("info"), "hooks = false in setup()")
        assert.truthy(info)
        assert.truthy(info.msg:find("refuses every session request", 1, true))
        assert.truthy(info.msg:find("headless requests do not need this", 1, true))
      end)

      it("does not warn about hooks before Claude has started either", function()
        config.setup({ inline = { mode = "headless" }, hooks = false })
        health.inline()
        assert.same({}, lines("warn"))
        assert.truthy(mentions(lines("info"), "hooks = false"))
      end)

      it("does not warn that edits cannot open unified in your window", function()
        answers.unified = false
        health.inline()
        assert.same({}, lines("warn"))
        local info = mentions(lines("info"), "unified diff")
        assert.truthy(info)
        assert.truthy(info.msg:find("headless requests do not need this", 1, true))
      end)

      it("still warns about the key", function()
        config.setup({ inline = { mode = "headless" }, keymaps = { inline = "<leader>ai" } })
        keymaps.apply()
        config.options.inline.enabled = false
        keymaps.apply()
        config.options.inline.enabled = true
        health.inline()
        assert.truthy(mentions(lines("warn"), "not mapped"))
      end)

      it("still says the hooks are fine, when they are", function()
        claude_running()
        health.inline()
        assert.truthy(mentions(lines("ok"), "hooks"))
      end)
    end)
  end)
end)
