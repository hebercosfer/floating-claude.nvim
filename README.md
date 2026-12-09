# floating-claude.nvim

[![CI](https://github.com/hebercosfer/floating-claude.nvim/actions/workflows/ci.yml/badge.svg)](https://github.com/hebercosfer/floating-claude.nvim/actions/workflows/ci.yml)

> **For those who read the code, we salute you!** For a long time there was no
> API for "what is Claude doing right now", so this plugin found out by squinting
> at a terminal buffer, hunting for a spinning asterisk next to a number followed
> by the letter s. Now Claude Code tells it, through its hooks. The squinting
> stays, for the title's spinner and for any CLI too old to say. Enjoy
> `parser.lua`, and mind the box-drawing glyphs.

A floating-window terminal provider for
[claudecode.nvim](https://github.com/coder/claudecode.nvim) improving the
workflow for those who read (and write) the code.

Claude Code opens in a centered float instead of a split — and, crucially, gets
out of your way on its own: when Claude proposes an edit, the float collapses
into a small corner notification so the diff is visible, and it comes back the
moment the diff closes.

https://github.com/user-attachments/assets/77ada38a-06f6-47ba-8af7-f217b2cdd923

## See it move

That recording is `:FloatingClaudeDemo auto` running unattended — the float, the
corner it collapses into with what Claude says and the tool it runs under it,
both shapes of the notification body, an edit approval it gets out of the way
for and comes back from, the events the plugin heard along the way, and the
corner dragged aside, hidden, and back when Claude asks you something.

`:FloatingClaudeDemo` runs the same tour interactively, pausing to ask you to
click the parts that are about clicking.

The Claude in that float is a scripted stand-in: no CLI, no network, nothing
typed. Everything around it is the real plugin, hearing the events the stand-in
posts and reading its fake terminal, so the
tour runs with neither claudecode.nvim nor the Claude Code CLI installed, and it
comes out the same way twice. It borrows the plugin's defaults while it runs and
hands your own settings back at the end; `:FloatingClaudeDemo stop` ends it
early.

## Inline mode

Ask Claude about the code you are looking at, from where you are looking at it.
Select some lines, or just stand on one, and press `<leader>ai`. A small input
opens right under the code. Type what you want and press `<CR>`:

```
 12 │ local function fetch(url)
 13 │   return http.get(url)
 14 │ end
    ╭─ Claude Code - Inline (Session) ─╮
    │ ❯ add a retry with backoff▏      │
    ╰──────────────────────────────────╯
```

The border says where the request would go, `Session` or `Headless`, as of now:
it changes as you type if Claude starts or stops. The `❯` is only drawn, never
part of what is sent (`FloatingClaudeInputPrompt`). The cursor looks as it does
in Claude's float: while the input is open, insert mode takes the terminal's
entry in `'guicursor'` (a blinking block out of the box), and your
`'guicursor'` is put back when it closes.

`<C-j>` adds a line instead of sending (so does `<S-CR>`, in a terminal that
tells it apart from `<CR>`), `<Esc>` leaves insert mode, and `q` or `<Esc>` in
normal mode cancels. The input closes, and the exchange carries on above the
code as a few lines, coloured by who said what:

```
    ┊ ▸ add a retry with backoff
    ┊ Read net.lua
    ┊ Claude: I'll wrap http.get in a loop with…
 12 │ local function fetch(url)
 13 │   return http.get(url)
 14 │ end
```

Your request is typed into the Claude the float is already running, so it joins
that conversation — its context, tools, permissions and history — and shows in
the float's transcript as if you had typed it there. That is session mode, the
default; [headless mode](#headless-mode) starts a `claude -p` of its own for each
question instead. What is typed is the `@file#L12-14` mention, one sentence
saying this is a request about those lines (edit them if it asks for a change,
otherwise answer briefly), and your instruction as you wrote it.

The lines are virtual text, never in your file or its undo history, and they
move with the code as lines above them come and go. They show what you asked,
the tool Claude is running and the latest of what it says, up to `inline.lines`
of them; when Claude asks you something, that question is always among them.
`<CR>` on them opens the float on Claude's prompt, and `:FloatingClaudeInline
clear` takes them down.

Once nothing is left for them to show — the request is over, and no review or
diff of it is waiting for you — they go on their own: after `inline.linger_ms`
(10 seconds; `false` keeps them until cleared), or at once when you start
changing the buffer. Edits the plugin makes itself, an accepted review or a
reloaded diff, do not count. What you asked is drawn in
`FloatingClaudeInlinePrompt`, Claude's words in `FloatingClaudeInline` (which
links to `DiagnosticVirtualTextInfo` so they do not read as comments;
`inline.highlight` names another group for them), and the plugin's own notes —
the tool Claude runs, how the request ended — in `FloatingClaudeInlineNote`.

An inline request's edits ask first even when the session lets Claude edit
without asking (its `auto`, `acceptEdits` or `bypassPermissions` permission
mode): for that turn alone, the plugin's hook answers each tool that writes a
file with "ask", so the diff opens in your window as it would in the default
mode. The rest of the session keeps its mode. `inline.review_edits = false`
leaves it to the mode, from the next time Claude starts.

Then, or when Claude edits without asking anyway, no diff opens: Claude writes
the file on disk. The buffer is
reloaded at once, the lines that changed flash for a moment
(`FloatingClaudeInlineChanged`), and the cursor and the lines stay on the code
they were on. So is any other file Claude writes during the request that you
have open. A buffer you have changed since it was saved is never reloaded, for
that would lose your change; the lines say `the file changed on disk · :e!
loads Claude's edit, dropping your unsaved changes` instead (a plain `:e`
refuses a modified buffer).

Claude reads the file on disk, so a modified buffer is written (`:update`)
before the request goes; if it cannot be written, the request stops and says
why. Inline mode does not start Claude. With none running, or none heard through
its hooks, a request on the key is asked of a `claude -p` of its own instead,
and the lines say so (see [When there is no session](#when-there-is-no-session)).
One request runs at a time, and asking again about the same lines is just
another request in the same conversation, so Claude has the earlier one.

When Claude edits the file, its diff opens in **your** window, unified, with the
cursor on the change — you asked from there, and a tab of its own would take you
away from the code the question was about:

```
 12 │ local function fetch(url)
 13 │ - return http.get(url)
 13 │ + for attempt = 1, 4 do
    ┊ ▸ add a retry with backoff
    ┊ Claude is asking you something · <CR> to open Claude
```

`:w` accepts it and `:ClaudeCodeDiffDeny` rejects it (`<leader>ad` among the
[default keys](#keys)). The diff is in your own window, so `:q` there closes
that window, not just the diff. To say "no, and do this instead", `<CR>` on the
lines opens the float on Claude's own prompt. Once the diff is answered, your
window has your file back, reloaded, with the cursor where the change landed. A
diff for another file during the same turn opens where claudecode.nvim puts it,
laid out unified too (with `inline.diff_layout = false`, in your claudecode.nvim
layout instead), but is never moved into your window.

### When Claude is busy

`inline.when_busy = "wait"` (the default) holds your request until Claude's turn
ends, and the lines say so; `"send"` sends it at once and lets Claude Code queue
it behind the turn. Either way, inline mode never touches what you typed. If
there is a draft in Claude's input, or Claude is asking you something, the
request is dropped, not retried, and the lines say why. `<CR>` on them opens the
float, where your draft or Claude's question is waiting. A prompt Claude Code
suggests in an empty input is not a draft; the request takes its place.

A request made while Claude is still starting, before it has drawn its input,
waits for the input to come up, whichever way `when_busy` is set, and the lines
say "waiting for Claude to start". Once the input has been on the screen, an
input that cannot be read (a dialog or a panel over it) counts as a draft again.

The screen alone cannot tell your draft from a suggestion, so the plugin notes —
only that it happened, never what — when you type or paste into Claude's
terminal while Claude runs (with inline mode on), or claudecode.nvim puts a
mention or text there. Any key counts except `Enter`, `Esc`, the mouse (but its
middle button, which pastes) and the way out of terminal mode, because keys
other than text fill the input too: the arrow keys and `Ctrl-R` bring back an
earlier prompt, and `Tab` or the right arrow take the suggestion.

A key that left the input as it was is not a draft, though. The plugin
remembers what the input held before you typed, Claude's suggestion or nothing,
reading it as you type and at the end of each turn. If the input still holds
exactly that when a request goes, a stray arrow or `Ctrl-C` is forgotten and
the request is sent. A prompt brought back, a mention, text you typed, or a
suggestion taken with `Tab` or the right arrow is still a draft. Text that got
there some other way is taken for a suggestion. A request that finds a draft
where there is none says so, and asking again once the input is empty sends it.
What it watches, and what it keeps, is under
[Privacy and security](#privacy-and-security).

While an inline request is in flight, `auto.restore_on_input` does not bring the
big float back from the corner: Claude is working on the code in front of you,
which it would cover. The corner works as usual, so a permission Claude asks for
in the middle of one still shows up there, and a forgotten request cannot stall
the session unseen. `auto.show_hidden` says when a Claude you hid comes back.

The diff is the one other thing that moves the float. A diff in your window
leaves it alone, since nothing is in its way, but any other diff is handled as
every diff is, minimizing the float while it is open and bringing it back after:
another file's, or the request's own when it opens in a tab (`diff_in_window =
false`, or a claudecode.nvim without the unified layout).

### Headless mode

`inline.mode = "headless"` sends the request to a `claude -p` of its own instead
of the Claude the float is running. The input and the lines above the code are
the same; what changes is where the request goes and how an edit lands. It
needs neither Claude in the float, nor hooks, nor claudecode.nvim.
`:FloatingClaudeInline headless` and `:FloatingClaudeInline session` run one
request the other way, whatever `inline.mode` says (with a range, or on the
cursor line), and `<leader>ah` (`keymaps.inline_headless`) is the key for the
headless one: a request to a `claude -p` is one key away while a session runs.

Each request is a fresh process with no memory of the last: continuity is what
session mode is for. It is sent the file name and filetype, the lines you
selected, `inline.headless.context_lines` lines either side of them, and the
diagnostics in your selection, from the buffer as it is — saved or not. It runs
with no tools and none of your settings, `CLAUDE.md` files, hooks, slash
commands or MCP servers, so it only sees the code it is sent: it cannot read another file, run anything
or touch your file, and nothing it does waits on an approval.

Claude answers or edits, and the lines say which as it writes. An **answer**
shows its latest paragraph, and `<CR>` on the lines opens the whole of it in a
float that `q` closes:

```
    ┊ ▸ what does this return?
    ┊ Claude: The body of the response, or an error if the request fails.
 12 │ local function fetch(url)
 13 │   return http.get(url)
 14 │ end
```

An **edit** lands the way `inline.headless.apply` says. With `"review"`, the
default, nothing in your file changes while Claude writes: the old lines are
struck through and the new ones stream in below them, in green, as virtual
lines. `<leader>aa` accepts them, as one undo block, and `<leader>ad` rejects
them. Those are claudecode.nvim's own accept and deny keys, so both modes review
alike, set in your buffer for as long as the review waits (a mapping of yours on
either key comes back after). Accept refuses to write over lines you changed in
the meantime, and says so.

```
    ┊ ▸ add a retry with backoff
    ┊ accept <leader>aa · reject <leader>ad
 12 │ local function fetch(url)      ← struck through
 13 │   return http.get(url)         ←
 14 │ end                            ←
      local function fetch(url)      ← added
        for attempt = 1, 3 do        ←
        …
```

With `"stream"` the new lines are written into your buffer as they arrive, whole
lines at a time, as one undo block: one `u` takes the edit back. The buffer
cannot be typed into while it is being written, and if something else changes
it, the edit stops and leaves what it wrote. A `:w` while it writes counts as a
change, and stops it too.

Either way, an edit is only made over the lines Claude was sent: if you changed
them while it was thinking, the lines say so and nothing is written.

One request runs at a time, across both modes. `:FloatingClaudeInline clear`
cancels a request in flight, and rejects a review that is waiting; so does
starting another request in the same buffer, and quitting Neovim stops the
process.

### When there is no session

With `inline.mode = "session"`, a request needs a Claude in the float that is
heard through its hooks. When there is none — Claude is not running, or it is
running but not heard through its hooks — `inline.fallback = "headless"` (the
default) asks that one request of a `claude -p` of its own instead, exactly as
`:FloatingClaudeInline headless` would, rather than refusing. The lines say why,
as their last line, so it is the first the `inline.lines` cap cuts, not the
instruction or what Claude says:

```
    ┊ ▸ what does this return?
    ┊ Claude: The body of the response, or an error if the request fails.
    ┊ no Claude session · asked a separate claude -p
```

(`Claude isn't heard through its hooks · asked a separate claude -p` when Claude
is running but not heard.) It is decided for each request, when the input opens
and again when you submit it, so the next request goes to the session once
Claude is back. Being asked of a `claude -p`, it has none of the session's
context and none of its tools: see [Headless mode](#headless-mode).

Only a request that went to the session by `inline.mode` falls back.
`:FloatingClaudeInline session` asks for the session by name, so it still says
why it cannot go and does not run. So does every other refusal, which is not
about there being no session: a request already running, a buffer that is not a
file, a draft in Claude's input, Claude asking you something. `inline.fallback =
false` turns the fallback off, and the key refuses as `:FloatingClaudeInline
session` does.

### What it needs

Session mode needs two things beyond the plugin's own
[requirements](#requirements). [Headless mode](#headless-mode) needs neither,
only the `claude` command (`inline.headless.cmd`) on your path:

- **Claude's hooks.** That takes a Claude Code new enough to be heard through
  them, which the [Requirements](#requirements) give, and `hooks.enabled` on. A
  request is followed to the end of its turn by what Claude reports, so without
  them a session request is not sent, rather than guess: the key asks a
  `claude -p` instead ([when there is no session](#when-there-is-no-session)),
  and `:FloatingClaudeInline session` says why it cannot go.
- **A claudecode.nvim that can open a unified diff for your window.** That is
  feature-detected, not a version check (`compat.unified_diff()`; see
  [Compatibility](#compatibility)). Without it the request still goes, and Claude's
  edit opens in claudecode.nvim's own layout, in a new tab, as every other diff
  does.

`:checkhealth floating-claude` has an "inline mode" section that says which of
these you have, what you lose without one — that a request on the key falls back
to a `claude -p` without the hooks, or is refused with `inline.fallback = false`;
and, with `inline.mode = "headless"`, that it is the command that matters and
the other two are information — and whether the key is mapped. With the
fallback on but `inline.headless.cmd` not able to run, it warns that a request
with no session still goes to a `claude -p`, which cannot start, so it fails on
the lines; and it warns of an `inline.fallback` value it does not recognise
(only `"headless"`, `true` and `false` are), which is read as `false`.

### Options

```lua
inline = {
  -- false turns inline mode off: no key, and the command does nothing.
  enabled = true,
  -- Where a request goes. "session": typed into the Claude the float is
  -- running. "headless": a `claude -p` of its own. `:FloatingClaudeInline
  -- session|headless` runs one request the other way.
  mode = "session",
  -- What a request that would go to the session does when there is none to take
  -- it: Claude is not running, or is not heard through its hooks. "headless"
  -- (or true): that one request goes to a `claude -p` instead, and the lines
  -- say why. false: it is refused with the reason, as `:FloatingClaudeInline
  -- session` always is. Any other value is read as false, and :checkhealth
  -- says so.
  fallback = "headless",
  -- What a session request does while Claude is busy. "wait": hold it until Claude's
  -- turn ends, and drop it rather than touch a draft you left in Claude's input
  -- or answer a question Claude is asking. "send": send at once and let Claude
  -- Code queue it -- though still not over a draft you left in Claude's input,
  -- nor while Claude is asking you something.
  when_busy = "wait",
  -- Virtual lines shown above the code, at most.
  lines = 3,
  -- How long, in ms, the lines stay once nothing is left for them to show:
  -- the request is over, and no review or diff of it waits for you. false
  -- keeps them until cleared. Either way, your first change to the buffer
  -- from then on takes them down.
  linger_ms = 10000,
  -- The highlight group Claude's words on the lines are drawn in. Its default
  -- links to DiagnosticVirtualTextInfo. Your instruction, the plugin's notes
  -- and Claude's question keep their own groups.
  highlight = "FloatingClaudeInline",
  -- Rows the input grows to before it scrolls.
  max_input_height = 6,
  -- Layout of a diff Claude opens for an inline request: "unified" is
  -- claudecode.nvim's own, or false to keep the layout you configured there.
  diff_layout = "unified",
  -- Show that diff in the window you asked from, and give your file back once
  -- it is resolved. false opens it in a tab, as other diffs do.
  diff_in_window = true,
  -- A session request's edits ask first, so their diff opens, even when the
  -- session lets Claude edit without asking (auto, acceptEdits or
  -- bypassPermissions); the rest of the session keeps its mode. false lets the
  -- mode decide. Read when Claude starts.
  review_edits = true,
  -- What `mode = "headless"` runs.
  headless = {
    -- The command, as a list; arguments are added after it.
    cmd = { "claude" },
    -- The model to ask for: a name, or false for the CLI's default.
    model = false,
    -- How an edit lands. "review": nothing in the file changes until you
    -- accept what shows below the code. "stream": written in as it arrives,
    -- in one undo block.
    apply = "review",
    -- Lines of the file sent either side of the selection.
    context_lines = 40,
  },
},
keymaps = {
  -- Normal and visual mode, set globally: on the cursor line, or the selected
  -- lines. A mapping of your own on the key, in either mode, is left alone.
  -- Not mapped while `inline.enabled` is false.
  inline = "<leader>ai",
  -- The same, always asked of a `claude -p` of its own, whatever `inline.mode` is.
  inline_headless = "<leader>ah",
},
```

`:FloatingClaudeInline` does what the key does, on its range or the cursor
line; `:FloatingClaudeInline headless` and `:FloatingClaudeInline session` pick
the mode for that one request.

[float-claude.nvim](https://github.com/kova1max/float-claude.nvim) maps the same
`<leader>ai` by default. The two overlap, so nothing here arbitrates: if you
install both, remap one of them — `keymaps.inline` is this plugin's.

## Requirements

- Neovim 0.11+
- [coder/claudecode.nvim](https://github.com/coder/claudecode.nvim) — `main`,
  tested at [`b9a7edf`](https://github.com/coder/claudecode.nvim/commit/b9a7edf6056c0e8995c75634f588413b3b83ac01)
  (v0.4.0 + 153, 2026-12-03); v0.2.0 is the floor
- Claude Code CLI 2.1+ — tested at 2.1.337; heard through its hooks from 2.1.301

Both are hard requirements, not suggestions: this plugin implements
claudecode.nvim's terminal provider interface and follows what Claude Code
reports through its hooks, reading its screen for the title's status line —
and for everything on a CLI older than 2.1.301. So an older claudecode.nvim (no
`terminal.ensure_visible`) or a CLI older than 2.1 (a different prompt and
status area) leaves the auto-minimize silently not working. See
[Compatibility](#compatibility).

On Neovim 0.10? The last release that runs there is 0.1.3. That line is retired
and gets no fixes or backports — see [Older Neovim](#older-neovim).

## Installation

floating-claude sets claudecode.nvim up for you. With
[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "hebercosfer/floating-claude.nvim",
  dependencies = { "coder/claudecode.nvim" },
  opts = {},
}
```

That is all it takes. `setup()` sets claudecode.nvim up with this plugin as its
terminal and each diff in a full-screen tab of its own — the float minimizes to
the corner when a diff opens, so the tab is just old | proposed — and maps
claudecode.nvim's commands to [the keys its own README suggests](#keys).
claudecode.nvim's options go under `claudecode`, on top of those:

```lua
opts = {
  claudecode = {
    terminal_cmd = "~/.claude/local/claude",
    diff_opts = { layout = "horizontal" },
  },
},
```

### Without a plugin manager

Neovim 0.12 installs plugins itself, with `vim.pack` (`:help vim.pack`). In
`init.lua`:

```lua
vim.pack.add({
  "https://github.com/coder/claudecode.nvim",
  "https://github.com/hebercosfer/floating-claude.nvim",
})

require("floating-claude").setup()
```

`vim.pack.add()` clones both on the first start, asking you to confirm, and puts
them on the runtimepath, so `setup()` can follow straight away. `vim.pack.update()`
updates both.

`setup()` takes the same table as `opts` above — every option under
[Configuration](#configuration), plus `keys` and `claudecode`. Here with a few
of them set, and floating-claude kept to tagged releases:

```lua
vim.pack.add({
  -- claudecode.nvim tags rarely; follow its main branch, the default.
  "https://github.com/coder/claudecode.nvim",
  -- Follow floating-claude's tagged releases rather than its main branch.
  {
    src = "https://github.com/hebercosfer/floating-claude.nvim",
    version = vim.version.range("*"),
  },
})

require("floating-claude").setup({
  -- floating-claude's own options.
  float = { width = 0.9, height = 0.9 },
  notification = { content = "messages" }, -- Claude's words only in the corner
  auto = { show_hidden = "idle" }, -- bring a hidden Claude back after every turn

  -- claudecode.nvim's commands on keys: drop one default, add one of your own.
  keys = {
    { "<leader>aa", false },
    {
      "<leader>an",
      function()
        require("floating-claude").toggle_mini()
      end,
      desc = "Minimize Claude",
    },
  },

  -- claudecode.nvim's own options, on top of what the float needs from it.
  claudecode = {
    terminal_cmd = "~/.claude/local/claude",
    diff_opts = { layout = "horizontal" },
  },
})
```

### Keys

| Key          | Mode              | Runs                                          |
| ------------ | ----------------- | --------------------------------------------- |
| `<leader>ac` | normal            | `:ClaudeCode` — open or close Claude          |
| `<leader>af` | normal            | `:ClaudeCodeFocus`                            |
| `<leader>ar` | normal            | `:ClaudeCode --resume`                        |
| `<leader>aC` | normal            | `:ClaudeCode --continue`                      |
| `<leader>am` | normal            | `:ClaudeCodeSelectModel`                      |
| `<leader>ab` | normal            | `:ClaudeCodeAdd %` — add the current buffer   |
| `<leader>as` | visual            | `:ClaudeCodeSend` — send the selection        |
| `<leader>as` | normal, file tree | `:ClaudeCodeTreeAdd` — add the file           |
| `<leader>aa` | normal            | `:ClaudeCodeDiffAccept`                       |
| `<leader>ad` | normal            | `:ClaudeCodeDiffDeny`                         |

The file trees are NvimTree, neo-tree, oil, mini.files, netrw and the snacks
explorer. floating-claude's own `<leader>aq` (hide), `<leader>ae` (events),
`<leader>ai` and `<leader>ah` ([inline mode](#inline-mode)) and `<C-x><C-m>` (minimize,
inside the float) live under [`keymaps`](#configuration).

`keys` changes that list with lazy.nvim-style entries — any key, any command or
function, in any `mode`:

```lua
opts = {
  keys = {
    -- On a default's key and mode: replaces it.
    { "<leader>ac", "<cmd>ClaudeCodeFocus<cr>", desc = "Focus Claude" },
    -- rhs false: drops it.
    { "<leader>aa", false },
    -- Anything else: added.
    { "<leader>an", function() require("floating-claude").toggle_mini() end, desc = "Minimize Claude" },
  },
},
```

An entry with `ft = { … }` is mapped only in buffers of those file types, and
stands in for the default file-tree entry on its key. `defaults = false` in the
list starts from nothing instead; `keys = false` maps nothing. A key you have
mapped yourself is never taken over.

### claudecode.nvim as the plugin you set up

The other way round still works: claudecode.nvim's own spec, with this plugin
as its dependency and its provider passed in.

```lua
{
  "coder/claudecode.nvim",
  dependencies = { "hebercosfer/floating-claude.nvim" },
  opts = function()
    return {
      terminal = {
        provider = require("floating-claude").provider,
      },
      diff_opts = {
        -- Open the diff in its own full-screen tab instead of splitting
        -- the current layout into thirds.
        open_in_new_tab = true,
        -- Don't re-show the Claude terminal as a split in that tab; the
        -- provider's watcher already minimizes it to the corner when a
        -- diff opens, so the tab is just old | proposed.
        hide_terminal_in_new_tab = true,
      },
    }
  end,
}
```

floating-claude's `setup()` is optional then: it changes the defaults below and
maps the keys above (`keys = false` maps none). It never sets claudecode.nvim up
a second time — not when claudecode.nvim's own lazy.nvim spec has `opts` or
`config`, and not when it is set up already. Outside lazy.nvim, set
claudecode.nvim up first, or pass `claudecode = false`.

## Configuration

```lua
require("floating-claude").setup({
  float = {
    -- Fractions of the editor (<= 1) or absolute cells (> 1).
    width = 0.8,
    height = 0.8,
    border = "rounded",
    title = " Claude Code ",
    title_pos = "center",
  },
  notification = {
    width = 64,
    max_height = 12,
    refresh_ms = 120,   -- how often the corner redraws while Claude works
    pulse_ms = 700,     -- a running tool call's ⎿ flickers every pulse_ms / 2; false holds it still
    body = "sentence",  -- "sentence" (opening sentence) or "block" (paragraph)
    -- Heard through hooks: "activity" shows Claude's latest message and, under
    -- it, whatever came after (the tool it runs, what it asks you, your prompt);
    -- "messages" keeps to Claude's words plus anything it needs you for;
    -- "events" labels each line with its event (`PreToolUse → …`).
    content = "activity",
    max_lines = 12,     -- "block" mode, when reading the screen: lines tailed
    gaps = 1,           -- "block" mode, when reading the screen: blank separators crossed
    border = "rounded",
    status_in_title = true,  -- Claude's state in the title, not the body
    waiting = "Waiting for you",  -- said under the message while Claude is idle
    title = " Claude ",
    title_pos = "center",
    zindex = 60,
    draggable = true,   -- drag it out of the way with the mouse; false leaves the button alone
  },
  -- Hear Claude through the events Claude Code posts to a small listener on
  -- 127.0.0.1, instead of reading its screen. false reads the screen for
  -- everything; `keep` is how many events :FloatingClaudeEvents can show you
  -- (0 keeps none). See "Privacy and security".
  hooks = { enabled = true, keep = 50 },
  -- Ask Claude about the code in front of you: see "Inline mode" for what each
  -- option does.
  inline = {
    enabled = true,
    mode = "session",        -- or "headless": what <leader>ai does
    fallback = "headless",   -- or false: refuse, rather than ask a claude -p, with no session
    when_busy = "wait",      -- or "send"
    lines = 3,
    linger_ms = 10000,       -- false: the lines stay until cleared
    highlight = "FloatingClaudeInline",
    max_input_height = 6,
    diff_layout = "unified", -- or false
    diff_in_window = true,
    review_edits = true,     -- false: auto/acceptEdits/bypassPermissions apply an inline edit unasked
    headless = {
      cmd = { "claude" },
      model = false,         -- false: the CLI's default
      apply = "review",      -- or "stream"
      context_lines = 40,
    },
  },
  auto = {
    minimize_on_diff = true,   -- minimize when an edit-approval diff opens
    -- What brings the float back from the corner: "idle" when Claude finishes
    -- a turn or asks you something, "request" only when it asks, false never.
    restore_on_input = "idle",
    -- What brings a hidden Claude back, as the corner: "request" when it asks
    -- you something (a permission, a question, a plan, a failed turn), "idle"
    -- also when it finishes a turn, false never.
    show_hidden = "request",
    minimize_on_leave = true,  -- minimize when focus leaves the float
    restore_on_enter = true,   -- restore when the notification is entered
    restore_idle_ms = 1200,    -- wait after a finished turn before restoring; requests act at once
    watch_ms = 300,            -- screen poll interval, when reading the screen
  },
  keymaps = {
    -- Terminal-mode mapping in the Claude buffer, to minimize without leaving
    -- insert mode. Set to false to skip it.
    minimize = "<C-x><C-m>",
    -- Normal-mode mapping that takes Claude off the screen, float and corner
    -- both, while it keeps running. Set to false to skip it; a mapping of
    -- your own on the same key is left alone.
    hide = "<leader>aq",
    -- Normal-mode mapping that opens what the plugin heard from Claude, as
    -- Claude sent it. Same rules as `hide`.
    events = "<leader>ae",
    -- Normal- and visual-mode mapping that asks Claude about the cursor line or
    -- the selected lines (see "Inline mode"). Same rules as `hide`, per mode.
    inline = "<leader>ai",
    -- The same, always to a `claude -p` of its own, whatever `inline.mode` is.
    inline_headless = "<leader>ah",
  },
  -- Mappings for claudecode.nvim's commands: true for the list under "Keys",
  -- a list of entries to change it, false for none.
  keys = true,
  -- claudecode.nvim's own options, passed to its setup() over the provider
  -- and diff options the float needs. false leaves claudecode.nvim to you.
  claudecode = {},
  -- Warn once per session when claudecode.nvim / Claude Code are older than
  -- the pair this plugin is built against. Set to false to silence.
  version_check = true,
})
```

### Highlights

The notification colours what it parsed. Claude's TUI colours the same pieces,
but none of that survives the trip: Neovim keeps a terminal buffer's cell
attributes inside libvterm's screen state rather than in the buffer, so the
scraped text arrives plain and there is nothing to copy. These groups are all
`default` links, so a colourscheme that defines them wins, and your own
`:highlight` wins over both. The last two paint the lines of
[inline mode](#inline-mode) rather than the notification. A headless review
paints with claudecode.nvim's own `ClaudeCodeInlineDiffAdd` and
`ClaudeCodeInlineDiffDelete`, which this plugin defines the same way, as
defaults, for when claudecode.nvim has not.

| Group                   | Links to         | Paints                                  |
| ----------------------- | ---------------- | --------------------------------------- |
| `FloatingClaudeStatus`  | `DiagnosticWarn` | the spinner glyph and Claude's verb     |
| `FloatingClaudeDetail`  | `Comment`        | the elapsed timer and the token count   |
| `FloatingClaudeWaiting` | `DiagnosticOk`   | the `❯` and "waiting for you"           |
| `FloatingClaudeDone`    | `DiagnosticOk`   | the `✓` and a finished turn's marker    |
| `FloatingClaudeTool`    | `Comment`        | the `⎿` in front of a running tool call |
| `FloatingClaudeBullet`  | `Title`          | Claude's `●` in front of a message      |
| `FloatingClaudePrompt`  | `Comment`        | the echo of what you typed              |
| `FloatingClaudeMore`    | `Comment`        | the `…` marking what did not fit        |
| `FloatingClaudeError`   | `DiagnosticError`| a turn that failed (rate limit, API error) |
| `FloatingClaudeInline`  | `DiagnosticVirtualTextInfo` | Claude's words on the [inline lines](#inline-mode) above your code (`inline.highlight` picks another group) |
| `FloatingClaudeInlinePrompt` | `DiagnosticVirtualTextHint` | the one of them with what you asked (`▸ …`) |
| `FloatingClaudeInlineNote` | `Comment`     | the plugin's own: the tool Claude runs, how the request ended, why it went headless |
| `FloatingClaudeInlineAsk` | `Question`     | the one of them where Claude asks you something |
| `FloatingClaudeInlineChanged` | `DiffChange` | the lines Claude's edit changed, for a moment after the file is reloaded |
| `FloatingClaudeInputPrompt` | `Comment`      | the `❯` at the start of the [inline input](#inline-mode) |

```lua
-- e.g. the timer without your colourscheme's italic comments
vim.api.nvim_set_hl(0, "FloatingClaudeDetail", { link = "LineNr" })
```

## Commands and API

| Command                        | Lua                                        | Does                                     |
| ------------------------------ | ------------------------------------------ | ---------------------------------------- |
| `:FloatingClaudeMinimize`      | `require("floating-claude").minimize()`     | Collapse the float into the notification |
| `:FloatingClaudeRestore`       | `require("floating-claude").restore()`      | Bring the full float back                |
| `:FloatingClaudeToggle`        | `require("floating-claude").toggle_mini()`  | Flip between the two                     |
| `:FloatingClaudeHide`          | `require("floating-claude").hide()`         | Take both off the screen (`<leader>aq`)  |
| `:FloatingClaudeEvents`        | `require("floating-claude").events()`       | Show what the plugin heard from Claude (`<leader>ae`) |
| `:FloatingClaudeInline [session\|headless\|clear]` | —                         | Ask Claude about the range, or the cursor line, as [inline mode](#inline-mode) does (`<leader>ai`), in `session` or [`headless`](#headless-mode) mode for this one request (`<leader>ah` is the key for headless); `clear` takes its lines down, and cancels the request |
| `:FloatingClaudeDemo [auto]`   | `require("floating-claude").demo(opts)`     | Run the [guided tour](#see-it-move)      |
| `:FloatingClaudeDemo stop`     | `require("floating-claude").demo_stop()`    | End the tour early                       |

`require("floating-claude").is_running()` reports whether Claude Code is live.

Hiding leaves Claude running with neither window up. It comes back as the
corner on its own when Claude asks you for something — a permission, a
question, a plan to approve, a turn that failed — and, with
`auto.show_hidden = "idle"`, when a turn simply finishes too. `:ClaudeCode` — the
`<leader>ac` among the [default keys](#keys) — brings back the full float
whenever you want it. `<leader>aq` is mapped in normal mode only: inside the
float your keys go to Claude, so step out with `<C-\><C-n>` first, or minimize
with `<C-x><C-m>` and hide from there.

Any of these can go on a key of your own through [`keys`](#keys):

```lua
keys = {
  { "<leader>an", function() require("floating-claude").toggle_mini() end, desc = "Minimize Claude" },
},
```

## How the auto-minimize works

### How it hears Claude

When Claude starts, the plugin adds `--settings <file>` to its command line.
The file registers HTTP hooks: Claude Code posts each lifecycle event — a
prompt, a tool call, a permission dialog, a paragraph it wrote, a finished or
failed turn — to a small listener the plugin runs on `127.0.0.1`. The listener
lives on a thread of its own, so it answers within a millisecond or two however
busy Neovim is, and it answers with an empty `200`: it never approves or
changes anything. The one exception is an [inline request](#inline-mode)'s turn,
where a tool that writes a file is answered with "ask", so it waits for you
(`inline.review_edits`). Your own hooks keep running alongside these.

Every event reaches the editor as it arrives, wherever Claude is, so the
corner is current the moment it opens; only drawing it waits until it is up. So
the corner takes its words from Claude's own events, and tells "Claude
finished" apart from "Claude needs a response" — which `auto.restore_on_input`
and `auto.show_hidden` use.

The screen is still read for one line. The title borrows Claude's live status
line — `✽ Infusing… 8m 24s ↓24.8k` — and that line is also the safety net:
pressing Esc fires no hook at all, so a corner that sees no live line after
Claude went quiet calls the turn over.

Claude is read off the screen instead, the way the rest of this section
describes, when hooks are unavailable: `hooks = false`, a Claude Code older than
2.1.301 (or one whose version cannot be read), a `claude` command that already
passes its own `--settings`, or a corner that sees Claude working while no event
has ever arrived (hooks disabled by a policy, say). `:checkhealth
floating-claude` says which and why.

### When it reads the screen

Claude Code is a TUI, so there is no API to ask what it is doing. A timer polls
two things:

- **A pending diff** — claudecode.nvim shows edit approvals as native diff
  buffers named `✻ [Claude Code] <file> … (proposed)`. Their presence means the
  float is covering something you need to see, so it minimizes.
- **The live status line** — Claude renders a spinner line (`✽ Infusing… (8m 24s
  · ↓ 24.8k tokens)`) just above its input prompt while it works. Its absence
  means Claude is idle. A duration alone does not make a line live: when the
  turn ends that same line freezes into `✻ Cooked for 1m 40s` and a summary
  lands under it, both carrying one. The parenthesised elapsed timer is what
  separates them.

A diff is a detour: once it closes, Claude goes back to what it was when the
diff opened. A float the diff took away comes straight back, even though Claude
is still working; a Claude that was in the corner stays there, and one you had
hidden stays hidden.

From the corner, Claude comes back as the float once it is waiting on you
(through the hooks: when it finishes a turn, after `restore_idle_ms`, or at once
when it asks you something). Reading the screen, that restore waits for _sustained_ idle (`restore_idle_ms`) after a busy→idle
transition, so the brief lull between approving a diff and Claude resuming
doesn't pop the float over your work. Because the clock only starts on a real
busy→idle edge, a manual minimize while Claude is already idle is never undone
by the watcher. A hidden Claude comes back on that same edge, but only as far
as the corner: enough to tell you it is waiting, without landing on your work.
The screen cannot tell a question from a finished turn, so there
`restore_on_input` and `auto.show_hidden` act on either; `false` still means
never.

The same scraping feeds the notification, refreshing every `refresh_ms`, and it
keeps the two apart. The title carries what Claude is *doing* — `✽ Infusing… 8m
24s ↓24.8k` — and only that, which leaves the body for what Claude is saying.
With nothing running there is no activity to report, so the title goes back to
the plain label and a line under the message says `❯ Waiting for you · Cooked
for 1m 40s`, where the TUI puts its own prompt. Idle is idle however Claude got
there: a turn it finished, a diff it is waiting on you to resolve, or a session
that has only just started — that last one has no marker to add. Set `waiting =
false` for the finished turn's marker on its own (`✓ Cooked for 1m 40s`), and
nothing at all when there is no turn.

Work moves and waiting holds still, so a glance tells you which one you are in.
Claude cycles its spinner glyph — `· ✢ * ✶ ✻ ✽` and back — about every 120ms,
and the title passes that glyph straight through, which is why `refresh_ms`
samples at the same rate: slower and a live turn looks stuck. A running tool
call flickers its `⎿` between grey and the working amber every `pulse_ms / 2`
on top of that. Only the glyph moves — the words beside it would be unreadable
if they blinked too — and a `⎿` left over from a tool call that has already
finished holds still, because pulsing it would claim work that is not
happening. So does the `❯` of a notification waiting on you: nothing is going
on, and the corner should look it.

```
running tool ⎿     ███···███···███···███···
waiting ❯          ████████████████████████
finished, idle     ························
```

`pulse_ms = false` holds the tool call still too. A refresh costs about 0.2ms, so the
default rate is roughly 0.2% of one core while the notification is up, and the
pulse itself is one extmark write on top of that.

The body is the **opening sentence** of the newest thing on screen (`body =
"sentence"`), because the corner is a few lines tall and the first sentence is
what says which of Claude's answers you are looking at. `body = "block"` shows
the whole paragraph instead, and the paragraph above it as `gaps` allows.
Finding where a sentence ends is the interesting part: prose is full of full
stops that end nothing — `parser.lua`, `0.10`, `e.g.` — so a stop only counts
when whitespace and then a capital (or a quote, or a backtick) follow it.

Either way the text is re-flowed first. Claude hard-wraps its prose at the
float's width, so the body undoes that wrap before re-wrapping it at the
notification's own; otherwise every paragraph arrives pre-broken at the wrong
column and stacks up ragged. A tool call collapses to the one line naming what
is running rather than spilling its output into the corner. The echo of your own
prompt bounds the tail, so one turn never shows the last one, and it stands in
as the body while Claude is working but has not said anything yet — what you
asked is what Claude is doing. Set `status_in_title = false` to put the state
back under the message instead.

Focus moves the float too, which is what makes the mouse work. Leaving the
float minimizes it (`minimize_on_leave`) and entering the notification restores
it (`restore_on_enter`) — so clicking away collapses Claude to the corner and
clicking the corner brings it back. Both react to focus rather than to the
mouse specifically, so Vim's own window commands do the same thing; the plugin
disarms them while moving windows itself, which is why launching Claude in the
background does not immediately minimize it. `restore_on_enter` is also what
makes the notification focusable: an unfocusable float never receives a click
at all.

The corner can also be dragged, by its body or its border, when it is sitting
on something you need to read — the end of a file, usually. Neovim drags
nothing but status lines and separators, so while the corner is up the plugin
takes the left button: a press inside the corner picks it up, anywhere else is
handed straight on, and a press and release that never moved is still a click
that brings the float back. It stays where you drop it for the rest of the
session, kept on screen if the editor shrinks. A global `<LeftMouse>`,
`<LeftDrag>` or `<LeftRelease>` mapping of your own is set aside while the
corner is up and put back when it goes; `notification.draggable = false` leaves
the button alone entirely.

## Privacy and security

Hearing Claude through its hooks means the plugin receives what Claude Code
posts, and it posts a lot: your prompts, Claude's replies, the input of every
tool call (commands, the contents of files it writes) and their output (command
output, the files it reads). The plugin cannot ask for less. What it does with
it:

- **Kept in memory only.** The listener keeps the last `hooks.keep` events
  (50) for `:FloatingClaudeEvents`, with long values cut at 2000 bytes, plus
  the few fields the corner needs. Nothing is written to disk, nothing leaves
  the machine, and it is all dropped when Claude exits. `hooks = { keep = 0 }`
  keeps no copies at all; `hooks = false` turns the listener off.
- **Look for yourself.** `<leader>ae` (`:FloatingClaudeEvents`) opens those
  events exactly as Claude sent them. A secret that passed through — a `cat
  .env` — shows up there, cut at the cap: in plain view rather than hidden.
- **Only Claude gets in.** The listener binds `127.0.0.1` on a random port and
  drops any request without the session's token, a fresh one each time Claude
  starts. Anything else that connects is hung up on: a request head past 16 KiB,
  a connection that goes quiet for 5 seconds, more than 64 at once. The token
  lives in the settings file, in Neovim's run directory with mode `0600` —
  never on the command line, which every user on the machine can read — and the
  file is deleted when Claude exits or Neovim quits.
- **It never approves anything.** Claude acts on what its hooks reply, so the
  listener replies with an empty `200`, except for one answer that can only
  hold Claude back: during an inline request's turn, a tool that writes a file
  is answered with "ask", so its diff waits for you (`inline.review_edits =
  false` turns that off). It never approves a call or changes one. For the same
  reason the port stays open for as long as Claude runs: a port given up early
  could be taken by another program that would answer in its place.

[Inline mode](#inline-mode) watches one more thing, for one purpose: telling a
draft you typed in Claude's input from the prompt Claude Code suggests there, so
that a request is never sent over your text. Nothing it sees is stored or sent
anywhere, and `inline.enabled = false` turns it all off, from the next time
Claude starts.

A [headless](#headless-mode) request goes to Claude, as any question does, and
carries what it needs to answer: the file name, your selected lines, the lines
around them and the diagnostics in them, from the buffer as it is. Nothing else
of your files, and nothing of your settings, goes with it; the process it runs
has no tools to read more. A request on the key with no session to take it is a
headless one too (`inline.fallback`), and the lines say so; `inline.fallback =
false` refuses it instead.

- **Keys typed into Claude's terminal.** While Claude runs, a `vim.on_key`
  callback is called for every key you press in Neovim. It ignores all of them
  but the keys you press in the Claude terminal buffer in terminal mode (and a
  put there from terminal-normal mode, or from `<C-\><C-o>`), and for those it
  keeps only that one was pressed, and when. The key is looked at only to leave
  out `Enter`, `Esc`, the mouse but for its middle button, the way out of
  terminal mode and the plugin's own minimize key, and to note whether it was
  `Tab` or the right arrow, which take the suggestion. Then it is dropped.
- **Pastes into it.** `vim.paste` is wrapped for the same reason: a paste into
  the Claude terminal sets the same flag, and goes on exactly as it would have.
  Anything else that wraps `vim.paste` after it is left in place, and passes
  through it.
- **claudecode.nvim's sends.** Its `send_at_mention` (behind `:ClaudeCodeSend`,
  `:ClaudeCodeAdd` and `<leader>as`) and its terminal's `send_to_terminal`
  (behind `:ClaudeCodeSendText`) are wrapped while Claude runs: a call sets the
  same flag, and goes on exactly as it would have. Both are put back when Claude
  exits, unless something wrapped them since, which is left in place.
- **The input box.** Read off the screen when you type into Claude's terminal
  (to see that there is a box, not a dialog, to type into), at the end of each
  of Claude's turns, as a request is about to go, and every 250 ms while one is
  in flight (to see whether the box or a dialog is on the screen). What it holds
  while you have typed nothing, usually Claude's suggestion, is kept in memory
  until the next read replaces it or Claude exits, only to tell whether a key
  you typed later changed it. Nothing else of what it holds is kept.

## Compatibility

The supported pair is pinned in `compat.lua` and checked the first time Claude
is spawned; `:checkhealth floating-claude` reports what you actually have.

| Dependency      | Minimum | Tested against                    |
| --------------- | ------- | --------------------------------- |
| Neovim          | 0.11    | 0.12.7                            |
| claudecode.nvim | 0.2.0   | `main` @ `b9a7edf` (v0.4.0 + 153) |
| Claude Code CLI | 2.1.0   | 2.1.337                           |

From claudecode.nvim we need `terminal.ensure_visible` — what lets a minimized
Claude *stay* minimized while you resolve a diff — and the `claudecode.diff`
buffer names `parser.diff_pending()` matches. Its in-source version field lags
its tags (the v0.3.0 tree still reports `0.2.0`), so the number is treated as a
floor and the rest is feature-detected. From the CLI we need the rule-framed
input prompt and, above it while a turn runs, a spinner line carrying its
elapsed time in parentheses — `✽ … (8m 24s · …)`, or the older `… (esc to
interrupt)`. A UI that renders neither parses as "always idle".

Hearing Claude through its hooks needs Claude Code 2.1.301 or newer — the first
verified to post the events the listener reads. An older CLI is read off the
screen, as above.

[Inline mode](#inline-mode) in session mode needs those hooks, and for its diff in
your window a claudecode.nvim whose config accepts `layout = "unified"`, whose unified layout
loads, and that still exports the table of diffs open right now
(`compat.unified_diff()` checks all three). The last is an internal: claudecode.nvim
has no event for an answered diff, so for the diff it hands to your window the
plugin wraps that diff's callback, to give your window its file back before
claudecode.nvim's cleanup closes it. With
a claudecode.nvim that fails the check the request still goes, and the edit
opens as any other does: in claudecode.nvim's own layout, in a new tab.
[Headless mode](#headless-mode) needs neither, only a `claude` it can run.

A mismatch is a warning, never a hard failure: the float still works, the
automatic minimize/restore is what degrades. To freeze the tested pair instead
of tracking `main`, pin it in your plugin spec
(`{ "coder/claudecode.nvim", commit = "b9a7edf" }`).

## Versioning

Tagged releases follow [Semver (Semantic Versioning)](https://semver.org/), with
the history in [CHANGELOG.md](CHANGELOG.md). The current version is readable at
runtime:

```lua
tostring(require("floating-claude").version)  --> "major.minor.patch"
```

The public surface is `setup()` options, the provider table, the commands and
the Lua API. The versions in the table above are not part of it, and they move
under two different rules:

- **Retarget** — claudecode.nvim or the Claude Code TUI changed and this plugin
  had to follow, usually in `parser.lua`. A **minor** bump: what the
  auto-minimize does changed, without a line of API changing.
- **Re-verify** — a newer version was tested and nothing here needed to change.
  A **patch** bump: the pin is a claim about what was tested, and the claim got
  refreshed.

Either way the pair moves only at release time. Between releases it says what
the last release was tested against, which is the useful thing for it to say.

To follow tagged releases instead of `main`:

```lua
dependencies = { { "hebercosfer/floating-claude.nvim", version = "*" } },
```

### Older Neovim

Neovim 0.11 is the floor. Neovim 0.10 stopped getting fixes upstream when 0.11
came out (0.10.4 is its last release), and nothing built here since 0.1.3 was
made for it.

The 0.1.x line, the one for 0.10, is **retired**, and 0.1.3 is its last release.
That is a decision, not a pause: nothing will be fixed on it, and nothing from a
newer release will be backported to it, now or later. Inline mode, and everything
after 0.1.3, is not on it and will not be. It stays installable, on the
`support/nvim-0.10` branch and under its tags, so a pin keeps working:

| Neovim | Plugin line | Status                     | Pin with             |
| ------ | ----------- | -------------------------- | -------------------- |
| 0.11+  | 0.6.x       | maintained, on `main`      | `version = "~0.6.0"` |
| 0.10   | 0.1.x       | retired, 0.1.3 is the last | `version = "~0.1.0"` |

```lua
dependencies = { { "hebercosfer/floating-claude.nvim", version = "~0.1.0" } },
```

`~0.1.0` keeps you on 0.1.x, so a release your Neovim cannot run never arrives
as an update. Without a pin, `version = "*"` takes the newest release, and that
one needs 0.11.

Raising the minimum Neovim is a breaking change, so it takes a minor bump. The
outgoing floor does not get a maintained line of its own, and nothing is
backported to it: the last release that runs on it stays installable with a `~`
pin, and that is all.

## Tests

Specs run on [plenary.nvim](https://github.com/nvim-lua/plenary.nvim), against a
runtimepath holding only this plugin and plenary:

```sh
make test                             # the whole suite
make test-file FILE=tests/parser_spec.lua
make lint                             # stylua --check
```

`make test` finds plenary in your lazy.nvim or `pack/vendor` directory, honours
`PLENARY_DIR`, and clones it into `.tests/` as a last resort. plenary is only
ever a test dependency — nothing under `lua/` requires it, so it does not belong
in your plugin spec.

claudecode.nvim is deliberately absent from that runtimepath: the specs stub it
into `package.loaded`, which keeps the "not installed" path reachable and stops
the suite depending on which version happens to be checked out. The cost is that
nothing in `make test` can notice upstream moving, so the contract is checked
separately, against a real one:

```sh
make test-compat                      # needs a claude on PATH
```

That clones claudecode.nvim into `.tests/` unless `CLAUDECODE_DIR` already points
at a checkout, and asserts what this plugin leans on beyond the documented
provider interface: `terminal.ensure_visible` and `claudecode.diff` still exist,
and upstream's `required_functions` is still satisfied by the provider. The
`Compat` workflow runs it weekly against the tip of claudecode.nvim and the
latest CLI, so drift surfaces there instead of in your editor.

claudecode.nvim is deliberately absent from that runtimepath — the specs stub it
into `package.loaded` instead, so the "not installed" path stays reachable and
the suite never depends on which version happens to be checked out. Claude Code
is stubbed the same way, by a shell script that prints a version string.

GitHub Actions runs the same `make test` on Neovim 0.11.7 (the floor above),
0.12.7 and nightly, plus `stylua --check`. A nightly failure is reported but
does not fail the run.

## Layout

| File                | Role                                                            |
| ------------------- | --------------------------------------------------------------- |
| `init.lua`          | `setup()`, which sets claudecode.nvim up too, and the Lua API   |
| `config.lua`        | Defaults and how options merge                                  |
| `provider.lua`      | The claudecode.nvim terminal provider interface                 |
| `terminal.lua`      | The big float, the job, minimize/restore                        |
| `notification.lua`  | The corner notification window                                  |
| `hooks/`            | Hearing Claude: the listener thread, its wire format, the session |
| `inline/`           | Inline mode: the input, the lines above your code, the request, the diff in your window, and `headless/`, a `claude -p` of its own |
| `attention.lua`     | What brings Claude back, and when                               |
| `watcher.lua`       | Diffs, and the poll loop when reading the screen                |
| `parser.lua`        | Reading Claude's screen: the status line, and the fallback      |
| `events_view.lua`   | `:FloatingClaudeEvents`, what the plugin heard                  |
| `keys.lua`          | The keys `setup()` maps to claudecode.nvim's commands           |
| `keymaps.lua`       | floating-claude's own keys                                      |
| `drag.lua`          | Dragging the corner with the mouse                              |
| `highlights.lua`    | The corner's highlight groups                                   |
| `state.lua`         | Shared buffer/window handles                                    |
| `compat.lua`        | Supported claudecode.nvim / Claude Code versions                |
| `version.lua`       | This plugin's own version                                       |
| `health.lua`        | `:checkhealth floating-claude`                                  |
| `demo/`             | The guided tour: a scripted Claude, a stand-in diff             |
| `tests/`            | plenary specs and their minimal init                            |
| `docs/`             | The recording at the top of this file, and how to remake it     |

## License

MIT
