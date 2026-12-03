local config = require("floating-claude.config")

-- compat.check() warns once per session, so specs that exercise it need a fresh
-- copy of the module.
local function fresh_compat()
  package.loaded["floating-claude.compat"] = nil
  return require("floating-claude.compat")
end

-- A stand-in for the CLI, so version checks never depend on what is installed.
local function stub_cli(output, exit_code)
  local path = vim.fn.tempname()
  vim.fn.writefile(
    { "#!/bin/sh", ("echo '%s'"):format(output), ("exit %d"):format(exit_code or 0) },
    path
  )
  vim.fn.setfperm(path, "rwxr-xr-x")
  return path
end

-- A throwaway $HOME holding a stand-in CLI at bin/claude, so a "~" in the
-- command has somewhere to point. Returns its path, and puts $HOME back after
-- each spec.
local original_home
local function stub_home_cli(output)
  original_home = original_home or vim.env.HOME
  local home = vim.fn.tempname()
  vim.fn.mkdir(home .. "/bin", "p")
  vim.fn.writefile({ "#!/bin/sh", ("echo '%s'"):format(output) }, home .. "/bin/claude")
  vim.fn.setfperm(home .. "/bin/claude", "rwxr-xr-x")
  vim.env.HOME = home
  return home
end

local function restore_home()
  if original_home then
    vim.env.HOME = original_home
    original_home = nil
  end
end

local function stub_claudecode(overrides)
  overrides = overrides or {}
  package.loaded["claudecode"] = {
    get_version = function()
      return { version = overrides.version or "0.2.0" }
    end,
  }
  package.loaded["claudecode.terminal"] = {
    ensure_visible = overrides.ensure_visible ~= false and function() end or nil,
  }
  if overrides.diff ~= false then
    package.loaded["claudecode.diff"] = {}
  end
end

local function unstub_claudecode()
  package.loaded["claudecode"] = nil
  package.loaded["claudecode.terminal"] = nil
  package.loaded["claudecode.diff"] = nil
end

describe("compat", function()
  local compat = require("floating-claude.compat")

  after_each(function()
    unstub_claudecode()
    restore_home()
    config.setup({})
  end)

  describe("older", function()
    it("compares by component, not lexically", function()
      assert.is_true(compat.older("2.0.9", "2.1.0"))
      assert.is_true(compat.older("1.99.99", "2.0.0"))
      assert.is_false(compat.older("2.1.220", "2.1.0"))
      assert.is_false(compat.older("2.1.0", "2.1.0"))
    end)

    it("reads a version out of decorated output", function()
      assert.is_false(compat.older("2.1.220 (Claude Code)", "2.1.0"))
      assert.is_true(compat.older("v0.1.0-53-gabc1234", "0.2.0"))
    end)

    it("treats a two-component version as x.y.0", function()
      assert.is_true(compat.older("0.1", "0.2.0"))
      assert.is_false(compat.older("0.2", "0.2.0"))
    end)

    it("never reports unparseable input as too old", function()
      assert.is_false(compat.older(nil, "2.1.0"))
      assert.is_false(compat.older("unknown", "2.1.0"))
      assert.is_false(compat.older(42, "2.1.0"))
    end)
  end)

  describe("the pinned pair", function()
    it("is at least the minimum it demands", function()
      assert.is_false(compat.older(compat.tested.claude_code, compat.minimum.claude_code))
      assert.is_false(compat.older(compat.tested.claudecode.version, compat.minimum.claudecode))
    end)
  end)

  describe("claudecode", function()
    it("reports a missing claudecode.nvim", function()
      local report = compat.claudecode()
      assert.is_false(report.installed)
      assert.equals(1, #report.problems)
    end)

    it("is happy with a current claudecode.nvim", function()
      stub_claudecode()
      local report = compat.claudecode()
      assert.is_true(report.installed)
      assert.equals("0.2.0", report.version)
      assert.same({}, report.problems)
    end)

    it("flags a version below the floor", function()
      stub_claudecode({ version = "0.1.0" })
      local problems = compat.claudecode().problems
      assert.equals(1, #problems)
      assert.is_not_nil(problems[1]:find("older than", 1, true))
    end)

    -- The version field lags the tags, so the features are what really matter.
    it("flags a missing ensure_visible even on a current version", function()
      stub_claudecode({ ensure_visible = false })
      local problems = compat.claudecode().problems
      assert.equals(1, #problems)
      assert.is_not_nil(problems[1]:find("ensure_visible", 1, true))
    end)

    it("flags a missing diff module", function()
      stub_claudecode({ diff = false })
      local problems = compat.claudecode().problems
      assert.equals(1, #problems)
      assert.is_not_nil(problems[1]:find("claudecode.diff", 1, true))
    end)
  end)

  -- claudecode.nvim hands terminal_cmd over as written, and the README
  -- documents terminal_cmd = "~/.claude/local/claude". Nothing between us and
  -- the process expands the "~", so we do, on the binary only.
  describe("expand_home", function()
    it("expands a leading ~ to the home directory", function()
      local home = stub_home_cli("2.1.220")
      assert.equals(home, compat.expand_home("~"))
      assert.equals(home .. "/bin/claude", compat.expand_home("~/bin/claude"))
    end)

    it("leaves everything else as it is", function()
      stub_home_cli("2.1.220")
      assert.equals("claude", compat.expand_home("claude"))
      assert.equals("/opt/claude", compat.expand_home("/opt/claude"))
      assert.equals("/opt/~/claude", compat.expand_home("/opt/~/claude"))
      assert.equals("~claude", compat.expand_home("~claude"))
      assert.equals("", compat.expand_home(""))
    end)
  end)

  describe("cli_version", function()
    it("reads the version the CLI prints", function()
      assert.equals("2.1.220", compat.cli_version(stub_cli("2.1.220 (Claude Code)")))
    end)

    it("takes the binary from a command with arguments", function()
      assert.equals("2.1.220", compat.cli_version(stub_cli("2.1.220 (Claude Code)") .. " --resume"))
    end)

    it("is nil when the CLI fails or is absent", function()
      assert.is_nil(compat.cli_version(stub_cli("boom", 1)))
      assert.is_nil(compat.cli_version("/nonexistent/claude"))
    end)

    it("expands a ~ in the binary, and only there", function()
      stub_home_cli("2.1.220 (Claude Code)")
      assert.equals("2.1.220", compat.cli_version("~/bin/claude"))
      assert.equals("2.1.220", compat.cli_version("~/bin/claude --flag ~/notes"))
    end)

    it("is nil for a ~ binary that is absent", function()
      stub_home_cli("2.1.220 (Claude Code)")
      assert.is_nil(compat.cli_version("~/nonexistent/claude"))
    end)

    it("runs the expanded binary with --version", function()
      local home = stub_home_cli("2.1.220 (Claude Code)")
      local system = vim.system
      local argv
      vim.system = function(cmd, ...)
        argv = cmd
        return system(cmd, ...)
      end
      local ok = pcall(compat.cli_version, "~/bin/claude --flag")
      vim.system = system
      assert.is_true(ok)
      assert.same({ home .. "/bin/claude", "--version" }, argv)
    end)
  end)

  describe("cli_version_async", function()
    local system

    before_each(function()
      system = vim.system
    end)

    -- Not after the spec body: a throw there would leave the stub in place.
    after_each(function()
      vim.system = system
    end)

    it("runs the expanded binary with --version", function()
      local home = stub_home_cli("2.1.220 (Claude Code)")
      local argv
      vim.system = function(cmd, _, on_exit)
        argv = cmd
        on_exit({ code = 0, stdout = "2.1.220 (Claude Code)\n" })
        return {}
      end
      local version
      compat.cli_version_async("~/bin/claude --flag", function(v)
        version = v
      end)
      vim.wait(1000, function()
        return version ~= nil
      end)
      assert.same({ home .. "/bin/claude", "--version" }, argv)
      assert.equals("2.1.220", version)
    end)
  end)

  describe("hooks_ready", function()
    -- A stand-in CLI that also counts how often it was asked.
    local function counting_cli(output)
      local count = vim.fn.tempname()
      local path = vim.fn.tempname()
      vim.fn.writefile({
        "#!/bin/sh",
        ("echo x >> '%s'"):format(count),
        ("echo '%s'"):format(output),
      }, path)
      vim.fn.setfperm(path, "rwxr-xr-x")
      return path, function()
        return #vim.fn.readfile(count)
      end
    end

    it("allows a CLI with the hooks, asking it once", function()
      local fresh = fresh_compat()
      local cli, asked = counting_cli("2.1.317 (Claude Code)")
      assert.same({ true, nil }, { fresh.hooks_ready(cli) })
      assert.same({ true, nil }, { fresh.hooks_ready(cli .. " --resume") })
      assert.equals(1, asked())
    end)

    it("says why an older CLI reads the screen instead", function()
      local ok, reason = fresh_compat().hooks_ready(stub_cli("2.1.296 (Claude Code)"))
      assert.is_false(ok)
      assert.equals(
        "Claude Code 2.1.296 is older than 2.1.301, the first with the hooks this plugin uses",
        reason
      )
    end)

    it("asks again after a version it could not read", function()
      local fresh = fresh_compat()
      local cli = stub_cli("boom", 1)
      assert.is_false((fresh.hooks_ready(cli)))
      vim.fn.writefile({ "#!/bin/sh", "echo '2.1.317 (Claude Code)'" }, cli)
      assert.is_true((fresh.hooks_ready(cli)))
    end)

    it("reads the version of a ~ binary", function()
      stub_home_cli("2.1.317 (Claude Code)")
      assert.same({ true, nil }, { fresh_compat().hooks_ready("~/bin/claude --resume") })
    end)

    it("does not guess when the version cannot be read", function()
      local ok, reason = fresh_compat().hooks_ready("/nonexistent/claude")
      assert.is_false(ok)
      assert.equals("the Claude Code version could not be read", reason)
    end)
  end)

  describe("check", function()
    local notified

    before_each(function()
      notified = nil
      stub_claudecode()
    end)

    local function capture(cmd_string)
      local original = vim.notify
      vim.notify = function(msg, level)
        notified = { msg = msg, level = level }
      end
      fresh_compat().check(cmd_string)
      vim.wait(3000, function()
        return notified ~= nil
      end)
      vim.notify = original
    end

    it("stays quiet on a supported pair", function()
      capture(stub_cli(compat.tested.claude_code))
      assert.is_nil(notified)
    end)

    it("warns once about an old CLI", function()
      capture(stub_cli("1.9.3 (Claude Code)"))
      assert.is_not_nil(notified)
      assert.equals(vim.log.levels.WARN, notified.level)
      assert.is_not_nil(notified.msg:find("1.9.3", 1, true))
      assert.is_not_nil(notified.msg:find(tostring(require("floating-claude.version")), 1, true))
    end)

    it("reads the CLI behind a ~ in the command", function()
      stub_home_cli("1.9.3 (Claude Code)")
      capture("~/bin/claude")
      assert.is_not_nil(notified)
      assert.is_not_nil(notified.msg:find("Claude Code 1.9.3", 1, true))
    end)

    it("reports both sides in one warning", function()
      stub_claudecode({ version = "0.1.0" })
      capture(stub_cli("1.9.3 (Claude Code)"))
      assert.is_not_nil(notified)
      assert.is_not_nil(notified.msg:find("claudecode.nvim 0.1.0", 1, true))
      assert.is_not_nil(notified.msg:find("Claude Code 1.9.3", 1, true))
    end)

    it("says nothing when version_check is off", function()
      config.setup({ version_check = false })
      capture(stub_cli("1.9.3 (Claude Code)"))
      assert.is_nil(notified)
    end)
  end)
end)
