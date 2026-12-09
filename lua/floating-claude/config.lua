-- User-facing configuration and defaults.

local M = {}

M.defaults = {
  -- The big centered float that hosts the Claude Code terminal.
  float = {
    -- Fractions of the editor (<= 1) or absolute cells (> 1).
    width = 0.8,
    height = 0.8,
    border = "rounded",
    title = " Claude Code ",
    title_pos = "center",
  },

  -- The small corner window Claude collapses into when minimized. It tails
  -- the live status/spinner line plus the message paragraph above it.
  notification = {
    width = 64,
    max_height = 12,
    -- How often the notification re-reads the terminal buffer. Claude cycles
    -- its spinner glyph every 120ms or so and the title passes that glyph
    -- through, so sampling slower than that makes a live turn look stuck. One
    -- refresh costs about 0.2ms.
    refresh_ms = 120,
    -- Sets the pulse on a running tool call: its ⎿ flickers every
    -- `pulse_ms / 2`. A waiting notification holds still whatever this is.
    -- Set to false to hold the tool call still too.
    pulse_ms = 700,
    -- What the body shows: "sentence" for the opening sentence of the newest
    -- thing on screen, "block" for the whole paragraph. `max_lines` and `gaps`
    -- shape the block; they do nothing to a sentence.
    body = "sentence",
    -- What the corner says when Claude is heard through its hooks. "activity":
    -- Claude's latest message and, under it, whatever came after it -- the
    -- tool it is running, what it is asking you, your prompt. "messages":
    -- Claude's words alone, plus anything it needs you for. "events": as
    -- "activity", with each line labelled by its event (`PreToolUse → …`).
    -- Reading the screen instead, the corner shows what is on it.
    content = "activity",
    -- Hard cap on the number of terminal lines tailed.
    max_lines = 12,
    -- Blank-line separators the tail may cross before it stops, so the newest
    -- paragraph can pull in the one that precedes it.
    gaps = 1,
    border = "rounded",
    -- What the notification says under the message while Claude is waiting on
    -- you -- freshly started, done with a turn, or sitting on a diff you have
    -- not resolved. The finished turn's marker follows it as detail. Set to
    -- false to show that marker on its own, and nothing when there is none.
    waiting = "Waiting for you",
    -- Put Claude's state in the title -- the status verb, how long it has been
    -- at it, the tokens it has pulled down -- and leave the body for what
    -- Claude is saying. With false the state goes back to a line under the
    -- message and the title stays the plain label below.
    status_in_title = true,
    title = " Claude ",
    title_pos = "center",
    zindex = 60,
    -- Let the mouse drag the notification out of the way of what is under it.
    -- It stays where you drop it for the rest of the session; a click that
    -- does not move it still brings the float back. Set to false to leave the
    -- left button alone.
    draggable = true,
  },

  -- Learn what Claude is doing from the events Claude Code posts to a small
  -- listener on 127.0.0.1, rather than by reading its screen. false goes back
  -- to reading the screen for everything; the plugin also does that on its own
  -- when the CLI is too old for these hooks. `keep` is how many of the latest
  -- events `:FloatingClaudeEvents` can show you -- 0 keeps none.
  hooks = { enabled = true, keep = 50 },

  auto = {
    -- Minimize the float when an edit-approval diff opens, so the diff -- which
    -- the float would otherwise cover -- is visible.
    minimize_on_diff = true,
    -- What brings the float back from the corner (never while a diff is up --
    -- you are reviewing that): "idle" when Claude finishes a turn or asks you
    -- for something, "request" only when it asks you for something, false
    -- never. true still means "idle".
    restore_on_input = "idle",
    -- What brings a hidden Claude back, as the corner: "request" when Claude
    -- asks you for something -- a permission, a question, a plan to approve, or
    -- a turn that failed -- "idle" also when it finishes a turn, false never.
    -- Reading the screen, which cannot tell a request from a finished turn,
    -- both levels act on Claude settling.
    show_hidden = "request",
    -- Minimize when focus leaves the float, so stepping away to your code
    -- collapses Claude to the corner instead of leaving it over your work.
    -- Any focus change counts: clicking another window, or moving there with
    -- Vim's own window commands (<C-w>h and friends).
    minimize_on_leave = true,
    -- Restore when the corner notification is entered, so clicking it brings
    -- the float back. This also makes the notification focusable, which is
    -- what lets a click reach it at all.
    restore_on_enter = true,
    -- Sustained idle required before auto-restoring. This debounce is what
    -- keeps the brief lull between a diff being resolved and Claude resuming
    -- from popping the float back over your work.
    restore_idle_ms = 1200,
    -- How often the watcher polls the terminal and diff state.
    watch_ms = 300,
  },

  -- Inline mode: ask Claude about the code in front of you. Select lines (or
  -- stand on one), press `keymaps.inline`, and type an instruction in an input
  -- that opens right under the code. What happens next shows as virtual lines
  -- above the code, a few at most; the whole exchange is always in the float.
  inline = {
    -- false turns inline mode off: no key, and the command does nothing.
    enabled = true,
    -- Where a request goes. "session": typed into the Claude the float is
    -- running, so it joins that conversation with its context, tools and
    -- permissions. "headless": a `claude -p` process of its own for that one
    -- request. `:FloatingClaudeInline session|headless` runs one the other way,
    -- and `keymaps.inline_headless` is the key for the headless one.
    mode = "session",
    -- What a request that would go to the session does when there is none to
    -- take it: Claude is not running, or is running but not heard through its
    -- hooks. "headless" (or true): that one request goes to a `claude -p`
    -- instead, and the lines say why. false: it is refused with the reason, as
    -- `:FloatingClaudeInline session` always is -- naming the session asks for
    -- the session. Any other value is read as false, and :checkhealth says so.
    fallback = "headless",
    -- What a session request does while Claude is busy. "wait": hold it until
    -- Claude's turn ends, and drop it rather than touch a draft you left in
    -- Claude's input or answer a question Claude is asking. "send": send at
    -- once and let Claude Code queue it -- though still not over a draft you
    -- left in Claude's input, nor while Claude is asking you something.
    when_busy = "wait",
    -- Virtual lines shown above the code, at most.
    lines = 3,
    -- How long, in ms, the lines stay once nothing is left for them to show:
    -- the request is over, and no review or diff of it waits for you. false
    -- keeps them until cleared. Either way, they go at once when you change
    -- the buffer from then on.
    linger_ms = 10000,
    -- The highlight group Claude's words on the lines are drawn in. Its
    -- default links to DiagnosticVirtualTextInfo. Your instruction is
    -- FloatingClaudeInlinePrompt, the plugin's notes FloatingClaudeInlineNote,
    -- and a line where Claude is asking you something FloatingClaudeInlineAsk,
    -- whatever this says.
    highlight = "FloatingClaudeInline",
    -- Rows the input grows to before it scrolls.
    max_input_height = 6,
    -- Layout of a diff Claude opens for an inline request: "unified" is
    -- claudecode.nvim's own, or false to keep the layout you configured there.
    diff_layout = "unified",
    -- Show that diff in the window you asked from, and give your file back
    -- once it is resolved. false opens it in a tab, as other diffs do.
    diff_in_window = true,
    -- A session request's edits ask first, so their diff opens, even when
    -- the session lets Claude edit without asking (its auto, acceptEdits or
    -- bypassPermissions mode); the rest of the session keeps its mode. false
    -- lets the session's mode decide. Read when Claude starts.
    review_edits = true,
    -- What `mode = "headless"` runs.
    headless = {
      -- The command, as a list. Arguments are added after it.
      cmd = { "claude" },
      -- The model to ask for: a name, or false for the CLI's default.
      model = false,
      -- How an edit lands. "review": nothing in the file changes until you
      -- accept what shows under the code. "stream": written in as it arrives,
      -- in one undo block.
      apply = "review",
      -- Lines of the file sent either side of the range.
      context_lines = 40,
    },
  },

  keymaps = {
    -- Terminal-mode mapping, set in the Claude buffer, to minimize without
    -- leaving insert mode. Set to false to skip it. The default chord avoids
    -- Alt (swallowed by some terminals) and Claude's own keys.
    minimize = "<C-x><C-m>",
    -- Normal-mode mapping, set globally, that takes Claude off the screen
    -- entirely -- the float or the corner, whichever is up -- while it keeps
    -- running. `:ClaudeCode` brings it back as the float, and it comes back as
    -- the corner on its own when Claude asks you for something (see
    -- auto.show_hidden). Set to false to skip it; a mapping of your own on the
    -- same key is left alone.
    hide = "<leader>aq",
    -- Normal-mode mapping, set globally, that opens the latest events the
    -- plugin heard from Claude in a buffer, so you can see exactly what it
    -- listens to. Same rules as `hide`.
    events = "<leader>ae",
    -- Normal- and visual-mode mapping, set globally, that starts an inline
    -- request: on the cursor line, or on the selected lines. Same rules as
    -- `hide`, per mode: a mapping of your own on this key in either mode is
    -- left alone. It is not mapped while `inline.enabled` is false.
    inline = "<leader>ai",
    -- The same on a key of its own that always asks a `claude -p`, as
    -- `:FloatingClaudeInline headless` does, whatever `inline.mode` is: a
    -- headless request one key away while a session runs. Same rules as `inline`.
    inline_headless = "<leader>ah",
  },

  -- Normal- and visual-mode mappings for claudecode.nvim's commands. true:
  -- the example list from claudecode.nvim's README -- <leader>ac toggle, af
  -- focus, ar resume, aC continue, am model, ab add the buffer, as send the
  -- selection (or add the file, in a file tree), aa accept a diff, ad deny it.
  -- A list of lazy.nvim-style entries, { lhs, rhs, mode =, ft =, desc = },
  -- changes that list: an entry on a default's key and mode replaces it, rhs
  -- false drops it, anything else is added, and `defaults = false` in the list
  -- starts from nothing. false maps nothing. A key you have mapped yourself is
  -- left alone.
  keys = true,

  -- claudecode.nvim's own options. setup() sets claudecode.nvim up with these,
  -- over what the float needs from it: this plugin as its terminal provider
  -- and each diff in a tab of its own. It does that once, and not at all when
  -- claudecode.nvim is set up already or has opts/config in a lazy.nvim spec
  -- of its own -- the way to keep setting it up yourself. false leaves it to
  -- you outright.
  claudecode = {},

  -- Warn once per session when the installed claudecode.nvim / Claude Code
  -- versions are older than the pair this plugin is built against (see
  -- compat.lua). Nothing is scraped through a stable API, so a mismatch shows
  -- up as an auto-minimize that quietly stops working. Set to false to silence.
  version_check = true,
}

M.options = vim.deepcopy(M.defaults)

-- The shorthands setup() accepts, spelled out: `hooks = false` (or true) for
-- the table, and the old boolean `restore_on_input = true` for "idle".
local function normalize(options)
  if type(options.hooks) == "boolean" then
    options.hooks = { enabled = options.hooks, keep = M.defaults.hooks.keep }
  end
  if options.auto.restore_on_input == true then
    options.auto.restore_on_input = "idle"
  end
  return options
end

-- What `inline.fallback` comes to. "headless" and true are the fallback; false
-- is none; anything else is not guessed at: it is none too, and `recognised`
-- lets :checkhealth say so.
---@return boolean on whether a request session mode cannot take goes to a `claude -p`
---@return boolean recognised whether the value is one of "headless", true and false
function M.inline_fallback()
  local value = M.options.inline.fallback
  if value == "headless" or value == true then
    return true, true
  end
  return false, value == false
end

function M.setup(opts)
  M.options = normalize(vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {}))
  return M.options
end

return M
