# Changelog

All notable changes to this project are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html)
over its public surface: `setup()` options, the provider table, the commands and
the Lua API. What counts as which bump — including how the claudecode.nvim /
Claude Code pair in `compat.lua` moves — is written out once, in the README's
[Versioning](README.md#versioning) section.

## [Unreleased]

## [0.6.1] - 2026-12-09

A `terminal_cmd` that starts with `~` now works, two claims about inline mode
are checked against a real Claude Code and stated exactly, and the 0.1.x line
is retired.

### Changed

- The 0.1.x line, for Neovim 0.10, is retired, and 0.1.3 is its last release.
  This is a decision, not a pause: it takes no more fixes, and nothing from a
  newer release will be backported to it, now or later, inline mode included.
  Neovim 0.10 has had no upstream fixes since 0.11, and nobody has asked for the
  line. The branch, the tags and the releases stay, so `~0.1.0` keeps working.
  A floor that moves up no longer leaves a maintained line behind either; the
  README's "Older Neovim" says so.
- `inline.review_edits` is now documented for `bypassPermissions` as well as
  `auto` and `acceptEdits`. Checked against a real Claude Code (2.1.340) with
  the hook answering "ask": a file write is made in each of those three modes
  without it, and is not made with it. In the other modes (the default,
  `dontAsk`, `plan`) an edit already asks or is refused, so there was nothing
  for the hook to add. Nothing changed in how it behaves; the docs, the
  `inline.review_edits` comment and `:checkhealth` now name the mode.
- The README now says a headless request loads none of your `CLAUDE.md` files
  either, user-level or project-level. That was the intent of
  `--setting-sources ""`, and it had not been checked. Run against a real
  `claude -p` with the plugin's own arguments, the request does not see them,
  while the same request without `--setting-sources ""` and
  `--disable-slash-commands` does. (`--bare` would also skip them, but it never
  reads OAuth or the keychain, so it would break the mode for anyone logged in
  with a subscription.)

### Fixed

- A `terminal_cmd` that starts with `~`, such as the README's
  `"~/.claude/local/claude"`, works. claudecode.nvim passes the command on as
  written and neither `vim.system` nor `jobstart` expands a `~` in an argv, so
  the version check could not run the binary and the hooks were refused with
  "the Claude Code version could not be read", leaving the corner to read the
  screen; the terminal itself failed to start the same path. The `~` of the
  command's binary is now expanded for both, and the rest of the command is
  left as it is.

### Compatibility

- The pinned pair is the one 0.6.0 shipped with; nothing in it moved.

## [0.6.0] - 2026-12-08

Inline mode: ask Claude about the code in front of you, from where it is, and
see what it does there. In the session you already have, or in a `claude -p` of
its own.

### Added

- Inline mode: ask Claude about the code in front of you, from where it is.
  Select lines, or stand on one, and press `<leader>ai` (`keymaps.inline`, normal
  and visual mode): an input opens under the code, and what you type is sent
  into the Claude the float is already running, so it joins that conversation
  with its context, tools and permissions. What follows shows as a few virtual
  lines above the code — what you asked, the tool Claude runs, the latest of
  what it says, and the question when it asks you one — and `<CR>` on them
  opens the float on Claude's prompt. `:FloatingClaudeInline` does the same on
  a range, and `:FloatingClaudeInline clear` takes the lines down. A modified
  buffer is written first, since Claude reads the file on disk.
- When Claude edits the file, claudecode.nvim's diff opens unified in the window
  you asked from, cursor on the change, and gives your file back once it is
  answered. Needs a claudecode.nvim that passes the new `compat.unified_diff()`
  check; without one, or with `inline.diff_in_window = false`, the edit opens in
  its own layout in a new tab, as other diffs do. A diff for another file during
  the turn also opens unified, where claudecode.nvim puts it, but is never moved
  into your window.
- `inline.when_busy` chooses what a request does while Claude is busy: `"wait"`
  (the default) holds it until Claude's turn ends, `"send"` sends it at once and
  lets Claude Code queue it. Either way inline mode never touches what you
  typed: with a draft in Claude's input, or Claude asking you something, the
  request is dropped and the lines say why. Also under `inline`: `enabled`,
  `lines`, `max_input_height`, `diff_layout` and `diff_in_window`.
- An "inline mode" section in `:checkhealth floating-claude` says whether
  Claude's hooks are active, whether claudecode.nvim can show an edit unified in
  your window, and which key is mapped, with what you lose in each case.
- The lines above the code are coloured by who said what, each a `default` link:
  `FloatingClaudeInlinePrompt` (`DiagnosticVirtualTextHint`) for what you asked,
  `FloatingClaudeInline` (`DiagnosticVirtualTextInfo`, not `Comment`, so
  Claude's words do not read as comments; `inline.highlight` names another group
  for them) for Claude's words, `FloatingClaudeInlineNote` (`Comment`) for the
  plugin's own notes, and `FloatingClaudeInlineAsk` (`Question`) for the one
  where Claude asks you something.
- `inline.review_edits` (default `true`): an inline request's edits ask first,
  whatever permission mode the session is in. During the request's turn, the
  hook the plugin already listens on answers a `PreToolUse` for an `Edit`,
  `MultiEdit`, `Write` or `NotebookEdit` with "ask", so the diff opens in your
  window even in Claude Code's `auto` or `acceptEdits` mode, and the rest of the
  session keeps its mode. The turn ends at the next prompt, `Stop`,
  `StopFailure` or `SessionEnd`. "ask" only adds a prompt: it never approves a
  call or changes its input. The listener used to answer every hook with an
  empty `200`; this is its one exception. It is read when Claude starts, and
  `false` leaves the decision to the session's mode (`:checkhealth` says so).
- When an edit is written without a diff to review (`inline.review_edits =
  false`, with Claude Code in its `auto` or `acceptEdits` permission mode), no
  diff opens and Claude writes the file on disk: during an inline request's turn, the `PostToolUse` of an `Edit`,
  `MultiEdit`, `Write` or `NotebookEdit` reloads the file's buffer at once,
  without a prompt, keeps the cursor and the lines on the code they were on, and
  flashes the lines that changed for a moment (`FloatingClaudeInlineChanged`,
  linked to `DiffChange`). A buffer you changed since it was saved is left
  alone, and the lines say `the file changed on disk · :e! loads Claude's edit,
  dropping your unsaved changes`. A diff handed to your window is reloaded the same way once it closes.
- The lines above the code go on their own once nothing is left for them to
  show (the request is over, and no review or diff of it waits for you): after
  `inline.linger_ms` (10000; `false` keeps them until cleared), or at once at
  your first change to the buffer. The plugin's own writes, an accepted review,
  a streamed edit or a reloaded diff, do not count as a change.
- A session request is typed into Claude as the `@file#L…` mention, one sentence
  saying it is an inline request about those lines (edit them if it asks for a
  change, otherwise answer briefly), and the instruction as written. Inside a
  conversation already about something else, a bare instruction was taken as
  more of that conversation.
- Headless inline mode: `inline.mode = "headless"` runs the request in a
  `claude -p` of its own instead of the Claude the float is running, and
  `:FloatingClaudeInline headless` or `session` runs one request the other way.
  It needs neither the float's Claude, nor hooks, nor claudecode.nvim. Each
  request is a fresh process with no tools and none of your settings, hooks,
  slash commands or MCP servers, so it only sees what it is sent: the file name,
  your lines, `inline.headless.context_lines` lines either side of them (40) and
  the diagnostics in them. Claude answers or edits: an answer shows its latest
  paragraph under the code, and `<CR>` opens the whole of it in a float.
- An edit lands as `inline.headless.apply` says. `"review"`, the default, leaves
  your file alone while Claude writes: the old lines are struck through, the new
  ones stream in below them as virtual lines, and `<leader>aa` accepts them as
  one undo block while `<leader>ad` rejects them (in that buffer only, for as long
  as the review waits). `"stream"` writes the lines into the buffer as they arrive,
  in one undo block, with the buffer locked in between; it stops if something else
  changes the buffer. `inline.headless.cmd` and `model` choose what runs.
  `:FloatingClaudeInline clear` cancels a request in flight, and Neovim quitting
  stops it.
- `:checkhealth floating-claude` checks that `inline.headless.cmd` can run. With
  `inline.mode = "headless"` that is the check that warns; what session mode needs
  (the hooks, the unified diff) is information.
- `inline.fallback` (default `"headless"`; `true` is accepted as the same): a
  request that would go to the session, by `inline.mode`, is asked of a
  `claude -p` of its own when Claude is not running or is not heard through its
  hooks, instead of being refused. The
  lines say why, in a last line the `inline.lines` cap cuts first (`no Claude
  session · asked a separate claude -p`, or `Claude isn't heard through its
  hooks · asked a separate claude -p`). It is decided for each request, when the
  input opens and again at the submit. `false` keeps the refusal, and
  `:FloatingClaudeInline session` always refuses, for it asks for the session by
  name; so do a request already running, a buffer that is not a file, a draft in
  Claude's input and a question Claude is asking. Any other value is read as
  `false`, and `:checkhealth` warns of it. `:checkhealth` says which of the two
  the key does without hooks, and warns when the fallback is on but
  `inline.headless.cmd` cannot run, for then the request still goes to a
  `claude -p` and fails on the lines.
- `ClaudeCodeInlineDiffAdd` and `ClaudeCodeInlineDiffDelete`, the groups the
  review paints with, are defined as defaults (claudecode.nvim's own colours), so
  they exist when claudecode.nvim has not defined them.
- The inline input has a title, `Claude Code - Inline (Session)` or `(Headless)`,
  placed on its border like the float's (`float.title_pos`): the mode a request typed into it would
  go in, which is the headless one when `inline.fallback` sends it there for want
  of a session. It is asked again at every change to the text, so it follows
  Claude starting or stopping while the input is open.
- The input starts with a `❯`, as Claude Code's own input box does. It is virtual
  text (a blank of its width starts each line after it, and a wrapped row), so it
  is never part of what is sent and the text lines up under itself;
  `FloatingClaudeInputPrompt`, linked to `Comment`, draws it.
- `keymaps.inline_headless` (default `<leader>ah`, normal and visual mode) asks
  the same about the cursor line or the selection, always of a `claude -p` of its
  own, as `:FloatingClaudeInline headless` does, whatever `inline.mode` is. Same
  rules as `keymaps.inline`: a mapping of your own is left alone, `false` maps
  nothing, and it is not mapped while `inline.enabled` is false. `:checkhealth`
  reports it beside the other.

### Changed

- While an inline request is in flight, `auto.restore_on_input` does not bring
  the big float back from the corner, since it would cover the code Claude is
  working on. The corner works as before. A diff in your window leaves the float
  alone, nothing being in its way; any other diff — another file's, or the
  request's own when it opens in a tab — minimizes and restores it as every diff
  does.
- With inline mode on, the plugin notes that you typed or pasted into Claude's
  terminal (never what), and reads Claude's input box off the screen before a
  request goes, so that it never sends over a draft of yours. It remembers what
  the box held before you typed (Claude's suggestion, or nothing), so a stray
  key that left it as it was, an arrow or `Ctrl-C` after a turn, no longer
  counts as a draft and blocks every request until the next prompt. A prompt
  brought back, a mention, text typed, or the suggestion taken with `Tab` or
  the right arrow still does. The middle mouse button, which pastes, counts as
  typing, and so does a put run by `<C-\><C-o>`.

### Compatibility

- Neovim 0.11+
- claudecode.nvim `main` @ `b9a7edf` (v0.4.0 + 153); minimum 0.2.0
- Claude Code CLI 2.1.337; minimum 2.1.0, and 2.1.301 to be heard through its
  hooks
- Inline mode in session mode needs Claude's hooks, so a Claude Code new enough
  to be heard through them, and for the diff in your window a claudecode.nvim
  that passes `compat.unified_diff()`. Headless mode needs only a `claude` it can
  run.
- The pinned pair moved, as a re-verify: nothing in the plugin had to change for
  it. The compatibility suite passes against both, and CI now runs Neovim 0.12.7
  in place of 0.12.6.
- float-claude.nvim maps the same default `<leader>ai`. If you install both,
  remap one of them.

## [0.5.0] - 2026-11-05

Claude is heard through its own events instead of read off its screen. The
corner's words no longer come from scraping the TUI, so box lines, tool traces
and the `/diff` panel have nowhere to leak in from, and a stuck "working" has
no status-line misread to come from. floating-claude can also be the one plugin
you configure now: `setup()` sets claudecode.nvim up and maps its commands.

### Added

- Claude Code is started with `--settings <file>`, registering HTTP hooks that
  post its lifecycle events to a listener the plugin runs on `127.0.0.1`, on a
  thread of its own. The corner takes its words from those events: your prompt,
  the tool running, the opening sentence of what Claude said, the question a
  request puts to you, a failed turn in the new `FloatingClaudeError`. The
  screen is still read for the title's live status line, and as the safety net
  for interrupts, which fire no event. Needs Claude Code 2.1.301 or newer; an
  older CLI, `hooks = false`, a `claude` command with its own `--settings`, or
  hooks that never arrive fall back to reading the screen.
- `:FloatingClaudeEvents` and `<leader>ae` (`keymaps.events`) open the latest
  events the plugin heard, as Claude sent them, so you can see what it listens
  to. `hooks = { keep = 0 }` keeps none.
- `auto.show_hidden` chooses what brings a hidden Claude back as the corner.
- `notification.content` chooses what the corner says: `"activity"` (the
  default) shows Claude's latest message and, under it, whatever came after it;
  `"messages"` keeps to Claude's words plus anything it needs you for;
  `"events"` labels each line with the event it came from.
- A "hooks" section in `:checkhealth floating-claude` says how Claude is heard,
  and why when it is not.
- floating-claude can be the one plugin you configure, with claudecode.nvim as
  its dependency: `setup()` sets claudecode.nvim up with this plugin as its
  terminal and each diff in a tab of its own, taking claudecode.nvim's own
  options under `claudecode = { … }`.
- The README shows the install with Neovim 0.12's own `vim.pack` as well as
  lazy.nvim: `vim.pack.add()` for both plugins, then `setup()`, bare or with
  options — floating-claude's own, `keys` and `claudecode`.
- `setup()` maps claudecode.nvim's commands to the keys its README suggests —
  `<leader>ac` to open Claude, `<leader>as` to send a selection, `<leader>aa` /
  `<leader>ad` to accept or deny a diff, and the rest. `keys` replaces, drops or
  adds entries, lazy.nvim-style, for any key and any command or function;
  `keys = false` maps none. A key you have mapped yourself is left alone.

### Changed

- A hidden Claude now comes back only when it asks you for something — a
  permission, a question, a plan to approve, a turn that failed — not every time
  a turn ends. `auto.show_hidden = "idle"` brings back the old behaviour.
- `auto.restore_on_input` takes `"idle"` (the default, as before: a finished
  turn or a request), `"request"` (requests only) or `false`; `true` still means
  `"idle"`. Through the hooks a request restores at once, and a finished turn
  after `restore_idle_ms`.
- Heard through its hooks, Claude is no longer polled: the corner redraws on
  events and runs its timer only while Claude works, and diffs are followed
  through window events. Nothing reads the screen while the float is up.
- The guided tour runs on the hooks path, and a hidden Claude in it comes back
  with a question rather than a finished turn. It also shows the corner keeping
  Claude's words up with the tool it runs under them, and opens the events view
  on the turn it has just played.
- If you call `setup()` and also set claudecode.nvim up yourself, the order
  matters now. `setup()` leaves claudecode.nvim alone when it is set up already
  or has `opts`/`config` in a lazy.nvim spec of its own — so floating-claude as
  claudecode.nvim's dependency works as before. Called first by other means, it
  sets claudecode.nvim up itself; pass `claudecode = false` to keep doing that
  by hand. `keys = false` keeps the new mappings off.

### Compatibility

- Neovim 0.11+
- claudecode.nvim `main` @ `af04fbf` (v0.3.0 + 142); minimum 0.2.0
- Claude Code CLI 2.1.318; minimum 2.1.0, and 2.1.301 to be heard through its
  hooks

## [0.4.0] - 2026-10-12

Claude gets out of the way more precisely and comes back to where it was. A
diff is now a detour: the float it took away returns the moment it closes, and
a Claude you had minimized or hidden stays that way. Hiding is new, behind
`<leader>aq`; the corner can be dragged off whatever it covers; it holds still
while it waits on you; and it reads past Claude's own `/diff` panel. The
guided tour, `:FloatingClaudeDemo`, ships here too.

### Added

- The corner notification can be dragged with the mouse, by its body or its
  border, off whatever it is covering — the bottom of a file, usually. It
  stays where it is dropped for the rest of the session, a click that does not
  move it still brings the float back, and clicks anywhere else are handed on
  untouched. The plugin holds the left button only while the corner is up,
  setting aside and then restoring any global mapping of your own on it.
  `notification.draggable = false` turns it off.

- `hide()`, `:FloatingClaudeHide` and a default normal-mode `<leader>aq`
  (`keymaps.hide`) to take Claude off the screen entirely — the float or the
  corner, whichever is up — while it keeps running. It comes back as the
  corner on its own once it is waiting on you, and `:ClaudeCode` brings back
  the full float. Hidden during a diff stays hidden after it. The mapping is
  skipped when the key already has a mapping of your own, and
  `keymaps.hide = false` turns it off.

- `:FloatingClaudeDemo`, a guided tour of the plugin: the float, the corner it
  collapses into, the two config shapes for the body, an edit approval it gets
  out of the way for and comes back from, and the corner dragged aside, hidden,
  and back when Claude is waiting. Interactive by default — it stops and asks
  you to press the minimize chord, to click the corner, to click away, to
  accept or reject the diff, to drag the corner and to hide it — and
  `:FloatingClaudeDemo auto` makes every one of those moves itself, for
  recording it unattended.
  `:FloatingClaudeDemo stop` ends one early.

  The Claude in that float is a scripted stand-in, and so is the diff: the
  plugin only ever knows Claude through the lines in a buffer and a diff
  through a window's name, so a demo owes it exactly that, and gets to run with
  neither claudecode.nvim nor the CLI installed and come out the same way
  twice. The float, the notification, the watcher and the provider are all the
  real ones — the diff teardown even calls `provider.ensure_visible()` in
  upstream's order, so the post-diff restore is the real one. The tour borrows the plugin's defaults for its
  duration and puts your own settings back when it ends.

### Changed

- A diff now puts Claude back the way it found it. If the float was up when the
  diff opened, it comes back as soon as the diff closes, rather than waiting in
  the corner until Claude has finished the whole turn — in a turn with several
  edits, it drops to the corner and comes back once per edit. A Claude that was
  in the corner stays there until it is waiting on you, as before, and a hidden
  one stays hidden.
- A hidden Claude — neither the float nor the corner up — comes back as the
  corner, not the full float, once it is waiting on you.
- A notification waiting on you holds still. Its `❯` used to blink between
  green and dim every `pulse_ms`, which made the one quiet state look like the
  busiest; now only a running tool call's `⎿` pulses. `pulse_ms` keeps its
  meaning for that flicker.

### Removed

- The `FloatingClaudeTick` highlight group, the dim half of the waiting blink.
  Nothing uses it any more.

### Fixed

- The corner reads Claude correctly while its `/diff` panel is open. The panel
  runs down the right of the screen and puts a `│` and a slice of itself on
  every row above the input box, so no row was blank any more and the whole
  screen read as one block, the title carried the panel's edge, and prose was
  unwrapped at the full width rather than at the divider it really wraps at.
  The panel is cut away before anything is read; a table, which has `│`s of
  its own, is told apart by needing the same column on every row up from the
  input box and at least one of them blank on the left.
- Bringing the float back while a diff is open now works on the first try. The
  diff opens in its own tab, so `minimize_on_leave` collapsed the float before
  the poll loop ever saw the diff — which left the poll thinking no diff had
  been reacted to, and minimizing the float straight back the first time it was
  asked for. The second attempt worked, which is what made it look like a
  timing quirk rather than a missed flag.

### Compatibility

- Neovim 0.11+
- claudecode.nvim `main` @ `2390c6e` (v0.3.0 + 53); minimum 0.2.0
- Claude Code CLI 2.1.296; minimum 2.1.0

## [0.3.0] - 2026-08-21

The first release with behaviour in it since 0.1.0. [0.2.0](#020---2026-08-10)
raised the Neovim floor to 0.11, split the 0.10 line off onto
`support/nvim-0.10`, and added the test suite and CI standing behind all of it
— packaging and infrastructure, with no new functionality and no fixes. This is
the release that carries them.

### Added

- Mouse-friendly focus handling. Leaving the float minimizes it
  (`auto.minimize_on_leave`) and entering the corner notification restores it
  (`auto.restore_on_enter`), so clicking away collapses Claude and clicking the
  corner brings it back. Both key off focus rather than the mouse specifically,
  so Vim's window commands behave the same way, and both are off with one
  option each. `restore_on_enter` also makes the notification focusable, which
  is what lets a click reach it.
- Colour in the corner notification, over a family of `FloatingClaude*`
  highlight groups — the status verb, the elapsed timer and token count, the
  finished turn's marker, the `⎿`/`●` markers, the echo of your own prompt and
  the `…` that marks what did not fit. Claude's TUI colours the same pieces,
  but none of it survives the trip: Neovim keeps a terminal buffer's cell
  attributes in libvterm's screen state rather than in the buffer, so the
  scraped text arrives plain and there is nothing to copy. Every group is a
  `default` link, so a colourscheme wins over the defaults and your
  `:highlight` wins over both; the table is in the README.

### Changed

- The corner notification now says what Claude is doing in its title and keeps
  the body for what Claude is saying. The title carries the status verb, how
  long the turn has been running and the tokens pulled down (`✽ Infusing… 8m
  24s ↓24.8k`), and nothing else: with nothing running there is no activity to
  report, so it goes back to the plain label.
- The notification moves while Claude does. Claude cycles its spinner glyph
  (`· ✢ * ✶ ✻ ✽` and back) about every 120ms and the title passes that glyph
  through, so `notification.refresh_ms` now samples at the same rate — at the
  old 250ms the glyph landed on aliased frames and a live turn looked stuck. On
  top of that the markers pulse, at two rhythms: a running tool call flickers
  its `⎿` between grey and the working amber every `pulse_ms / 2`, and a
  waiting notification blinks its `❯` between green and dim every `pulse_ms`
  (700ms by default), so the rhythm says which state you are in before you have
  read a word. Only the glyph moves, and a `⎿` from a tool call that has
  already finished holds still. `notification.pulse_ms = false` stops all of
  it. A refresh costs about 0.2ms — roughly 0.2% of one core at the default
  rate — and the pulse adds one extmark write to that.
- The notification says when Claude is waiting on you, on a line under the
  message where the TUI puts its own prompt: `❯ Waiting for you · Cooked for 1m
  40s`, with the finished turn's marker as the detail, or `❯ Waiting for you`
  alone when Claude has only just started and has no turn behind it. Idle is
  idle however Claude got there, a diff you have not resolved included.
  `notification.waiting = false` shows the finished turn's marker on its own
  and nothing when there is none; `notification.status_in_title = false` moves
  the working status down there too.
- The body is the opening sentence of the newest thing on screen, not the whole
  paragraph — the corner is a few lines tall, and the first sentence is what
  tells you which answer you are looking at. `notification.body = "block"`
  restores the paragraph (and the one above it, as `gaps` allows); `max_lines`
  and `gaps` shape that mode only. Where a sentence ends is the interesting
  part: prose is full of full stops that end nothing — `parser.lua`, `0.10`,
  `e.g.` — so a stop only counts when whitespace and then a capital, a quote or
  a backtick follow it.
- The body reads as prose rather than as terminal wreckage. Claude hard-wraps
  its output at the float's width, so tailing those lines into a 64-column
  notification re-wrapped fragments that were already broken — the ragged,
  half-aligned columns it used to show. The wrap is now undone before the
  notification re-wraps the paragraph at its own width, on word boundaries and
  with a column of padding off the border. Tool calls collapse to the single
  line naming what is running instead of spilling their output into the corner,
  and tips are skipped. The echo of your own prompt is the edge of the turn, so
  the paragraph `gaps` reaches for can never come from the previous one; while
  Claude is working and has not said anything yet, that echo is what the body
  shows, since what you asked is what Claude is doing.

### Fixed

- Sending to Claude while it is minimized (`:ClaudeCodeSend`, and anything else
  routed through `ensure_visible`) now brings the float back instead of leaving
  you with the corner notification. Staying minimized is still what happens
  while an edit-approval diff is on screen, which is the one case it was meant
  for.
- The float comes back after a **denied** diff. Denying does not tear the diff
  down — claudecode.nvim waits for the CLI's `close_tab` for that — so the tab
  lingers, and closing it by hand only hides its proposed buffer, which is
  scratch and stays loaded. The watcher counted that leftover as a live diff,
  which reset the idle clock on every poll, so the restore never fired at all.
  It now asks whether a diff is *on screen* rather than whether one exists.
- A finished turn no longer reads as a working one, which is what actually kept
  the float in the corner after a diff — and after anything else. Claude leaves
  a summary on screen when a turn ends (`● Ran the suite; two specs still red ·
  44s`, under a frozen `✻ Cooked for 1m 40s`), and both carry a duration; the
  status-line heuristic took a duration plus a mid-dot as proof of a running
  spinner. `is_working()` was then true forever, so the idle clock the restore
  waits on never started. It now keys off the live line's parenthesised elapsed
  timer (`✽ Infusing… (8m 24s · ↓ 24.8k tokens)`), which is what a finished turn
  drops.
- The corner notification no longer opens in the wrong tab with
  `diff_opts.open_in_new_tab = true`. claudecode.nvim's own `:tabnew` fires our
  focus-leave auto-minimize as a side effect, synchronously and before the tab
  switch settles, so the notification's editor-relative window bound to the
  tab being left rather than the diff's tab — invisible the moment focus
  actually landed. The minimize now runs a tick later, once the switch has
  settled.

### Compatibility

- Neovim 0.11+
- claudecode.nvim `main` @ `2390c6e` (v0.3.0 + 53); minimum 0.2.0
- Claude Code CLI 2.1.238; minimum 2.1.0

## [0.2.0] - 2026-08-10

### Changed

- **Neovim 0.11 is now the floor.** 0.10 is no longer tested or supported. The
  0.1.x line lives on in the `support/nvim-0.10` branch for anyone still there.
- The terminal spawns with `jobstart({ term = true })` instead of `termopen()`,
  which Neovim deprecated in 0.11. Raising the floor is what lets this happen
  without a version guard, and it is the reason the floor moved.
- The timers take `vim.uv` directly rather than falling back to `vim.loop`,
  deprecated since 0.10. The fallback was unreachable, and it widened the
  expression to an unknown type, which silenced field checking on every timer
  handle reached through it.

### Added

- Test suite on plenary.nvim covering the parser heuristics, the version
  compatibility checks, the provider contract, config merging and the version
  itself: `make test`, `make test-file FILE=…`, `make lint`.
- GitHub Actions CI running the suite on Neovim 0.11.7, 0.12.4 and nightly,
  plus a stylua formatting check.
- Compatibility specs that load a real claudecode.nvim instead of stubbing it,
  asserting the things this plugin leans on beyond the documented contract:
  `terminal.ensure_visible` and `claudecode.diff` still exist, upstream's
  `required_functions` is still satisfied by the provider, and the copy of that
  list `provider_spec.lua` keeps by hand still matches. `make test-compat`;
  skipped by `make test`, which has no claudecode.nvim on the runtimepath.
- A weekly `Compat` workflow running those specs against the tip of
  claudecode.nvim and the latest Claude Code CLI rather than the pair
  `compat.lua` pins, reporting version drift and opening an issue when the
  contract no longer holds.

### Compatibility

- Neovim 0.11+
- claudecode.nvim `main` @ `2390c6e` (v0.3.0 + 53); minimum 0.2.0
- Claude Code CLI 2.1.220; minimum 2.1.0

## [0.1.0] - 2026-07-31

First release.

### Added

- Floating-window terminal provider for claudecode.nvim: Claude Code opens in a
  centered float instead of a split.
- Automatic minimize to a corner notification when an edit-approval diff opens,
  and automatic restore once Claude has been idle for `restore_idle_ms`.
- The corner notification, tailing Claude's live status line plus the message
  paragraph above it.
- `:FloatingClaudeMinimize`, `:FloatingClaudeRestore`, `:FloatingClaudeToggle`,
  and the matching Lua API (`minimize`, `restore`, `toggle_mini`,
  `is_running`).
- Terminal-mode `<C-x><C-m>` to minimize without leaving insert mode.
- Version compatibility checking (`compat.lua`): one warning per session when
  claudecode.nvim or the Claude Code CLI is older than the pair this release
  targets, silenced with `version_check = false`.
- `:checkhealth floating-claude`.

### Compatibility

- Neovim 0.10+
- claudecode.nvim `main` @ `2390c6e` (v0.3.0 + 53); minimum 0.2.0
- Claude Code CLI 2.1.220; minimum 2.1.0

[Unreleased]: https://github.com/hebercosfer/floating-claude.nvim/compare/v0.6.1...HEAD
[0.6.1]: https://github.com/hebercosfer/floating-claude.nvim/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/hebercosfer/floating-claude.nvim/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/hebercosfer/floating-claude.nvim/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/hebercosfer/floating-claude.nvim/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/hebercosfer/floating-claude.nvim/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/hebercosfer/floating-claude.nvim/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/hebercosfer/floating-claude.nvim/releases/tag/v0.1.0