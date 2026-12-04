-- Hidden is the third face: Claude keeps running with neither the float nor
-- the corner up. hide() is the way there, `<leader>aq` the plugin's own key
-- for it, and `<leader>ac` -- claudecode's `:ClaudeCode` -- the way back.

local config = require("floating-claude.config")
local keymaps = require("floating-claude.keymaps")
local notification = require("floating-claude.notification")
local provider = require("floating-claude.provider")
local state = require("floating-claude.state")
local terminal = require("floating-claude.terminal")

describe("hide", function()
  before_each(function()
    config.setup({})
    state.buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, { "Done." })
  end)

  after_each(function()
    notification.hide()
    if state.win_valid() then
      vim.api.nvim_win_close(state.win, true)
    end
    if state.buf ~= -1 and vim.api.nvim_buf_is_valid(state.buf) then
      vim.api.nvim_buf_delete(state.buf, { force = true })
    end
    state.buf, state.win, state.mini_buf, state.mini_win = -1, -1, -1, -1
    state.before_diff = nil
  end)

  it("takes the float down without putting the corner up", function()
    terminal.open_window()
    terminal.hide()
    assert.equals("hidden", state.mode())
    assert.is_true(state.buf_valid(), "hiding stopped Claude")
  end)

  it("takes the corner down", function()
    notification.show()
    terminal.hide()
    assert.equals("hidden", state.mode())
  end)

  it("keeps Claude hidden past the diff it was hidden during", function()
    notification.show()
    state.before_diff = "corner"
    terminal.hide()
    assert.equals("hidden", state.before_diff)
  end)

  it("invents no diff when there is none", function()
    notification.show()
    terminal.hide()
    assert.is_nil(state.before_diff)
  end)

  it("comes back as the float through :ClaudeCode", function()
    notification.show()
    terminal.hide()
    provider.simple_toggle("claude", {}, {})
    assert.equals("float", state.mode())
  end)

  it("says so when Claude is not running", function()
    vim.api.nvim_buf_delete(state.buf, { force = true })
    state.buf = -1
    local said
    local notify = vim.notify
    vim.notify = function(msg)
      said = msg
    end
    terminal.hide()
    vim.notify = notify
    assert.equals("Claude Code is not running.", said)
  end)
end)

describe("keymaps", function()
  local function mapped(lhs)
    return vim.fn.maparg(lhs, "n", false, true)
  end

  after_each(function()
    config.setup({})
    keymaps.apply()
    pcall(vim.keymap.del, "n", "<leader>ax")
  end)

  it("puts hide on <leader>aq out of the box", function()
    config.setup({})
    keymaps.apply()
    assert.equals("Hide Claude", mapped("<leader>aq").desc)
  end)

  it("moves it when remapped", function()
    keymaps.apply()
    config.setup({ keymaps = { hide = "<leader>ax" } })
    keymaps.apply()
    assert.same({}, mapped("<leader>aq"), "the old key was left behind")
    assert.equals("Hide Claude", mapped("<leader>ax").desc)
  end)

  it("drops it under false", function()
    keymaps.apply()
    config.setup({ keymaps = { hide = false } })
    keymaps.apply()
    assert.same({}, mapped("<leader>aq"))
  end)

  it("is re-applied by setup()", function()
    keymaps.apply()
    require("floating-claude").setup({
      keymaps = { hide = false },
      keys = false,
      claudecode = false,
    })
    assert.same({}, mapped("<leader>aq"))
  end)

  it("leaves a mapping of your own alone", function()
    config.setup({ keymaps = { hide = false } })
    keymaps.apply()
    vim.keymap.set("n", "<leader>aq", "<Nop>", { desc = "mine" })
    config.setup({})
    keymaps.apply()
    assert.equals("mine", mapped("<leader>aq").desc)
    vim.keymap.del("n", "<leader>aq")
  end)

  describe("inline", function()
    local function mapped_in(mode, lhs)
      return vim.fn.maparg(lhs, mode, false, true)
    end

    after_each(function()
      pcall(vim.keymap.del, "x", "<leader>ai")
      pcall(vim.keymap.del, "n", "<leader>ai")
      pcall(vim.keymap.del, "x", "<leader>ax")
      pcall(vim.keymap.del, "n", "<leader>ah")
      pcall(vim.keymap.del, "x", "<leader>ah")
      pcall(vim.keymap.del, "n", "<leader>ay")
      pcall(vim.keymap.del, "x", "<leader>ay")
    end)

    it("puts the inline key on <leader>ai in normal and visual mode", function()
      config.setup({})
      keymaps.apply()
      assert.is_not.equals("", vim.fn.maparg("<leader>ai", "n"))
      assert.is_not.equals("", vim.fn.maparg("<leader>ai", "x"))
      assert.equals(mapped_in("n", "<leader>ai").desc, mapped_in("x", "<leader>ai").desc)
    end)

    it("leaves a visual mapping of your own alone, and still maps normal mode", function()
      config.setup({ keymaps = { inline = false } })
      keymaps.apply()
      vim.keymap.set("x", "<leader>ai", "<Nop>", { desc = "mine" })
      config.setup({})
      keymaps.apply()
      assert.equals("mine", mapped_in("x", "<leader>ai").desc)
      assert.is_not.equals("", vim.fn.maparg("<leader>ai", "n"))
    end)

    it("leaves a normal mapping of your own alone, and still maps visual mode", function()
      config.setup({ keymaps = { inline = false } })
      keymaps.apply()
      vim.keymap.set("n", "<leader>ai", "<Nop>", { desc = "mine" })
      config.setup({})
      keymaps.apply()
      assert.equals("mine", mapped_in("n", "<leader>ai").desc)
      assert.is_not.equals("", vim.fn.maparg("<leader>ai", "x"))
    end)

    it("moves both modes when remapped", function()
      keymaps.apply()
      config.setup({ keymaps = { inline = "<leader>ax" } })
      keymaps.apply()
      assert.same({}, mapped_in("n", "<leader>ai"), "the old normal key was left behind")
      assert.same({}, mapped_in("x", "<leader>ai"), "the old visual key was left behind")
      assert.is_not.equals("", vim.fn.maparg("<leader>ax", "n"))
      assert.is_not.equals("", vim.fn.maparg("<leader>ax", "x"))
    end)

    it("drops both modes under false", function()
      keymaps.apply()
      config.setup({ keymaps = { inline = false } })
      keymaps.apply()
      assert.same({}, mapped_in("n", "<leader>ai"))
      assert.same({}, mapped_in("x", "<leader>ai"))
    end)

    it("maps nothing with inline mode off, and the other keys stay", function()
      keymaps.apply()
      config.setup({ inline = { enabled = false } })
      keymaps.apply()
      assert.same({}, mapped_in("n", "<leader>ai"))
      assert.same({}, mapped_in("x", "<leader>ai"))
      assert.same({}, mapped_in("n", "<leader>ah"))
      assert.same({}, mapped_in("x", "<leader>ah"))
      assert.equals("Hide Claude", mapped("<leader>aq").desc)
    end)

    describe("the headless key", function()
      it("is on <leader>ah in normal and visual mode, beside the other inline key", function()
        config.setup({})
        keymaps.apply()
        assert.is_not.equals("", vim.fn.maparg("<leader>ah", "n"))
        assert.is_not.equals("", vim.fn.maparg("<leader>ah", "x"))
        assert.equals(mapped_in("n", "<leader>ah").desc, mapped_in("x", "<leader>ah").desc)
        assert.is_not.equals(mapped_in("n", "<leader>ai").desc, mapped_in("n", "<leader>ah").desc)
        assert.is_not.equals("", vim.fn.maparg("<leader>ai", "n"))
      end)

      it("is a key nothing else of the plugin's, nor claudecode.nvim's, is on", function()
        config.setup({})
        keymaps.apply()
        local ours = {}
        for _, name in ipairs({ "hide", "events", "inline", "inline_headless" }) do
          local lhs = config.options.keymaps[name]
          assert.is_nil(ours[lhs], lhs .. " is on two actions")
          ours[lhs] = name
        end
        local theirs = require("floating-claude.keys").DEFAULTS
        assert.is_true(#theirs > 0)
        for _, entry in ipairs(theirs) do
          assert.is_not.equals("<leader>ah", entry[1])
        end
      end)

      it("leaves a mapping of your own alone, mode by mode", function()
        config.setup({ keymaps = { inline_headless = false } })
        keymaps.apply()
        vim.keymap.set("x", "<leader>ah", "<Nop>", { desc = "mine" })
        config.setup({})
        keymaps.apply()
        assert.equals("mine", mapped_in("x", "<leader>ah").desc)
        assert.is_not.equals("", vim.fn.maparg("<leader>ah", "n"))
        assert.is_not.equals("mine", mapped_in("n", "<leader>ah").desc)
      end)

      it("moves both modes when remapped, and the other key stays", function()
        keymaps.apply()
        config.setup({ keymaps = { inline_headless = "<leader>ay" } })
        keymaps.apply()
        assert.same({}, mapped_in("n", "<leader>ah"), "the old normal key was left behind")
        assert.same({}, mapped_in("x", "<leader>ah"), "the old visual key was left behind")
        assert.is_not.equals("", vim.fn.maparg("<leader>ay", "n"))
        assert.is_not.equals("", vim.fn.maparg("<leader>ay", "x"))
        assert.is_not.equals("", vim.fn.maparg("<leader>ai", "n"))
      end)

      it("drops both modes under false, and the other key stays", function()
        config.setup({ keymaps = { inline_headless = false } })
        keymaps.apply()
        assert.same({}, mapped_in("n", "<leader>ah"))
        assert.same({}, mapped_in("x", "<leader>ah"))
        assert.is_not.equals("", vim.fn.maparg("<leader>ai", "n"))
        assert.is_not.equals("", vim.fn.maparg("<leader>ai", "x"))
      end)

      it("does not take the other one down with it when that is false", function()
        config.setup({ keymaps = { inline = false } })
        keymaps.apply()
        assert.same({}, mapped_in("n", "<leader>ai"))
        assert.is_not.equals("", vim.fn.maparg("<leader>ah", "n"))
        assert.is_not.equals("", vim.fn.maparg("<leader>ah", "x"))
      end)

      it("is reported by keymaps.mapped, per mode", function()
        config.setup({})
        keymaps.apply()
        assert.same({ n = "<leader>ah", x = "<leader>ah" }, keymaps.mapped("inline_headless"))
      end)
    end)
  end)
end)
