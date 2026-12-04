-- Inline mode: ask Claude about the code in front of you.
--
-- This is the entry. The key and the command land in ask(), which opens the
-- input under the range and, once you submit, hands the instruction to
-- submit(). That is the seam: session mode (typed into the Claude the float is
-- running) and headless mode (a `claude -p` of its own) each start from there,
-- by `ctx.mode`.
--
-- Session mode is wired here. A request goes out as a paste into Claude's
-- terminal -- at once, or once its turn is over, by inline.when_busy -- and is
-- followed from then on by the session's hook records and by a regular look at
-- the clock and the screen, for the things no hook reports (an Esc, a dialog
-- declined, a prompt Claude never took). request.lua decides what each means;
-- this file feeds it and draws what it says, as the lines above the code.
--
-- The turn's edits ask first even when the session lets Claude edit without
-- asking: the listener answers their PreToolUse with "ask" (hooks/gate.lua,
-- inline.review_edits), so their diff opens as it would in the default mode.
--
-- A file Claude writes during the request's turn anyway is loaded into its
-- buffer at once (reload.lua), from the PostToolUse that says so: with no diff,
-- the buffer would keep the old text. A buffer you changed since is left
-- alone, and the lines say so.
--
-- Headless mode needs none of that. A request is a `claude -p` that is sent the
-- code (headless/process.lua, headless/reply.lua) and whose reply is read as it
-- arrives: an answer shows on the lines, an edit lands in the buffer
-- (headless/apply.lua) as a review to accept or as a stream.
--
-- A request that would go to session mode, by `inline.mode` and not by being
-- asked for it by name, goes to headless mode instead when there is no session
-- to take it -- Claude is not running, or is not heard through its hooks --
-- unless `inline.fallback` says otherwise. route() decides, before the input
-- opens and again at the submit, and the lines say why it went that way.
--
-- One request is in flight at a time, across both modes: `current`. It is taken
-- when a request goes out or waits, and let go when it ends -- whichever way --
-- or when its lines are cleared. The lines stay after it, and so does a review
-- that waits for you: that is not a request.
--
-- The lines go on their own once nothing is pending in their buffer: no request
-- in flight there, no review waiting, no diff of the request's open in your
-- window. From the moment the last of those ends, they go after
-- inline.linger_ms, or at once at your first change to the buffer (lines.release).
--
-- From the moment a request is sent until it ends, claudecode.nvim's diffs open
-- the inline way, and the one for the request's file in the window it was asked
-- from (diff.lua).

local apply_edit = require("floating-claude.inline.headless.apply")
local config = require("floating-claude.config")
local diff = require("floating-claude.inline.diff")
local input = require("floating-claude.inline.input")
local lines = require("floating-claude.inline.lines")
local parser = require("floating-claude.parser")
local process = require("floating-claude.inline.headless.process")
local record = require("floating-claude.hooks.record")
local reload = require("floating-claude.inline.reload")
local reply = require("floating-claude.inline.headless.reply")
local request = require("floating-claude.inline.request")
local send = require("floating-claude.inline.send")
local session = require("floating-claude.hooks.session")
local state = require("floating-claude.state")

local M = {}

-- How often, in ms, a request in flight looks at the clock and the screen.
local TICK_MS = 250

local EXITED = "Claude exited · start it with :ClaudeCode"

-- What the lines say of a request that was asked of a `claude -p` because
-- session mode had no session to take it (inline.fallback).
local NO_SESSION = "no Claude session · asked a separate claude -p"
local UNHEARD = "Claude isn't heard through its hooks · asked a separate claude -p"

---@class floating_claude.InlineContext
---@field buf integer the buffer the request is about
---@field win integer the window it was asked from
---@field first_row integer 0-based first row of the range
---@field row integer 0-based last row of the range
---@field mode "session"|"headless" where it was asked to go
---@field explicit boolean whether that was asked for by name, for this request alone

-- The request in flight, and what is following it.
---@class floating_claude.InlineRun
---@field req floating_claude.InlineRequest|nil a session request; a headless one has none
---@field buf integer
---@field win integer the window it was asked from
---@field timer uv.uv_timer_t|nil
---@field diff boolean whether its diffs are being looked after (diff.begin)
---@field cancel fun()|nil headless: stops the process and gives back what it holds

---@type floating_claude.InlineRun|nil
local current = nil

-- <CR> on the lines: the float, focused on Claude's prompt.
local function open_claude()
  require("floating-claude").restore()
end

-- Whether something in `buf` still needs its lines: a request in flight, a
-- review waiting for you, a diff of the request's open in your window.
---@param buf integer
---@return boolean
local function pending(buf)
  return (current ~= nil and current.buf == buf) or apply_edit.waiting(buf) or diff.active(buf)
end

-- Let the lines in `buf` go, once nothing there needs them.
---@param buf integer
local function release(buf)
  if not pending(buf) then
    lines.release(buf)
  end
end

-- Draw the request as it stands. With `at`, where the range is; without it, the
-- lines stay where the code has moved them to.
---@param run floating_claude.InlineRun
---@param at { row: integer, first_row: integer }|nil
local function draw(run, at)
  lines.render(run.buf, at and at.row, request.items(run.req), {
    first_row = at and at.first_row,
    -- On every render: the <CR> exists only while it is passed.
    on_enter = open_claude,
  })
  if run.diff then
    diff.redraw()
  end
end

-- Let go of the request: nothing follows it any more, and the float may come
-- back for Claude as it does for anything else.
---@param run floating_claude.InlineRun
local function finish(run)
  if current ~= run then
    return
  end
  current = nil
  if run.cancel then
    -- Headless: no timer, no listener, no diff.
    run.cancel()
    return
  end
  if run.timer then
    run.timer:stop()
    if not run.timer:is_closing() then
      run.timer:close()
    end
    run.timer = nil
  end
  session.on_record("inline", nil)
  session.set_inline(false)
  if run.diff then
    diff.finish()
  end
end

-- The lines' note for a file Claude wrote that was left on disk.
---@param run floating_claude.InlineRun
---@param buf integer
---@return string
local function on_disk_note(run, buf)
  if buf == run.buf then
    return request.ON_DISK
  end
  return request.ON_DISK_NAMED:format(vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t"))
end

-- A diff handed to the request's window has closed, and the file has been
-- reloaded (reload.lua has moved the lines with the code) -- or, `how` says,
-- left alone for a change of yours, which the lines then say.
---@param run floating_claude.InlineRun
---@param how "reloaded"|"unchanged"|"modified"|nil
local function diff_changed(run, how)
  if not vim.api.nvim_buf_is_valid(run.buf) then
    return
  end
  if current and current ~= run then
    -- A later request has the lines if it is in this buffer; if it is not,
    -- these are free to go.
    release(run.buf)
    return
  end
  if how == "modified" then
    request.on_disk(run.req, request.ON_DISK)
  end
  draw(run)
  -- After the reload, which is not a change of yours.
  release(run.buf)
end

-- A record of Claude writing a file during the request's turn: the file is
-- loaded into its buffer, if it has one. True when what the lines show has
-- changed. Never throws: a reload that fails is said, and the record is still
-- the request's to take in.
---@param run floating_claude.InlineRun
---@param rec floating_claude.Record
---@return boolean
local function on_write(run, rec)
  local ok, result = pcall(function()
    local path = reload.written(rec)
    local buf = path and reload.buffer_for(path, state.cwd)
    if not buf then
      return false
    end
    if reload.reload(buf) == "modified" then
      return request.on_disk(run.req, on_disk_note(run, buf))
    end
    return false
  end)
  if not ok then
    vim.notify(
      "floating-claude: couldn't load Claude's edit: " .. tostring(result),
      vim.log.levels.WARN
    )
    return false
  end
  return result
end

-- The request's diffs, from the moment it goes out: claudecode.nvim's own
-- options are swapped back when it ends (finish).
---@param run floating_claude.InlineRun
local function begin_diff(run)
  if run.diff then
    return
  end
  run.diff = true
  diff.begin({
    file = vim.api.nvim_buf_get_name(run.buf),
    win = run.win,
    buf = run.buf,
    on_change = function(how)
      diff_changed(run, how)
    end,
    items = function()
      return request.items(run.req)
    end,
  })
end

-- Draw what changed, and let go of the request once it is over.
---@param run floating_claude.InlineRun
---@param changed boolean
---@param at { row: integer, first_row: integer }|nil
local function settle(run, changed, at)
  if changed then
    draw(run, at)
  end
  if request.ended(run.req) then
    finish(run)
    release(run.buf)
  end
end

-- What Claude's input box holds, and whether you typed it, for the gate.
--
-- A box that reads as it did before you typed -- empty, or Claude's suggestion
-- untouched -- a moment after a key is not believed: the screen may not have
-- caught up with the key. It counts as a draft, which is the side to err on:
-- pasting into a half-typed prompt cannot be taken back. Nor does it forget
-- what was typed. Past that moment, such a box holds no draft (send.note_box).
--
-- A box that cannot be read before it has ever been read is one Claude has not
-- drawn yet: it is starting (send.box_seen()).
---@return string|nil draft
---@return boolean typed
---@return boolean starting
local function read_box()
  local draft = parser.input_draft()
  local starting = draft == nil and not send.box_seen()
  local at = send.typed_at()
  if at and send.as_before(draft) and record.now_ms() - at < send.SETTLE_MS then
    return nil, true, starting
  end
  send.note_box(draft)
  return draft, send.typed(), starting
end

-- Whether to send now, from what the box holds and what Claude is doing.
--
-- Claude is busy when the session says so OR the screen does: the session can
-- say idle while Claude works (the corner opening a moment after a prompt, before
-- its status line is drawn, settles the phase to idle), and a prompt sent then is
-- queued mid-turn and its reply cannot be told from the turn's own. A live status
-- line means working, whatever the records say -- the session's own rule when the
-- corner opens (hooks/session.lua). A waiting request is sent only when both agree
-- Claude is idle. `when_busy = "send"` never waits, so it skips the screen's say;
-- the box is read for it all the same, for a draft is never sent over.
---@return "send"|"wait"|"starting"|"draft"|"asking"
local function verdict()
  local when_busy = config.options.inline.when_busy
  local draft, typed, starting = read_box()
  local phase = session.state().phase
  if when_busy ~= "send" and phase == "idle" and parser.status().working then
    phase = "working"
  end
  return send.gate(when_busy, phase, draft, typed, starting)
end

-- Do what the gate said.
---@param run floating_claude.InlineRun
---@param what "send"|"wait"|"starting"|"draft"|"asking"
local function apply(run, what)
  local req = run.req
  req.starting = what == "starting" or nil
  if what == "send" then
    send.paste(state.jobid, req.prompt)
    req.phase, req.sent_at = "sent", record.now_ms()
    -- At the send, not while the request waits: the turn ahead's diffs are
    -- not this request's.
    begin_diff(run)
  elseif what == "wait" or what == "starting" then
    req.phase = "waiting"
  else
    -- Dropped, never retried: your text is not touched, and nothing sent.
    req.phase = "dropped"
    req.note = what == "asking" and request.ASKING or request.DRAFT
  end
end

-- Claude's turn is over, so a waiting request is gated again: sent if the box
-- is still clear, dropped with the reason if not.
---@param run floating_claude.InlineRun
local function resume(run)
  local what = verdict()
  if what == "wait" or what == "starting" then
    -- Still waiting, but maybe for something else now: the lines say which.
    local was = run.req.starting
    apply(run, what)
    if run.req.starting ~= was then
      settle(run, true)
    end
    return
  end
  apply(run, what)
  settle(run, true)
end

-- A live record, after the session has taken it in.
---@param rec floating_claude.Record
local function on_record(rec)
  local run = current
  if not run then
    return
  end
  local req = run.req
  if req.phase == "waiting" then
    if rec.event == "SessionEnd" then
      req.phase, req.note = "failed", EXITED
      settle(run, true)
    elseif session.state().phase == "idle" or rec.event == "StopFailure" then
      resume(run)
    end
    return
  end
  -- Only a write in the request's own turn: one before its prompt was taken is
  -- the turn ahead's.
  local wrote = req.phase == "running" and on_write(run, rec)
  local changed = request.on_record(req, rec)
  if rec.event == "SessionEnd" and req.phase == "failed" and not req.note then
    req.note = EXITED
  end
  settle(run, changed or wrote)
end

local function hooks_needed()
  return "Inline mode needs Claude's hooks: "
    .. (session.reason() or "this Claude is not heard through them")
end

-- Why a request in flight can never hear the end of its turn: Claude is gone,
-- or no longer reports.
---@return string|nil
local function lost()
  if not state.buf_valid() then
    return EXITED
  end
  if not session.active() then
    return hooks_needed()
  end
end

-- The clock and the screen's say, while the request is out.
---@param run floating_claude.InlineRun
local function tick(run)
  if current ~= run then
    return
  end
  local req = run.req
  local gone = lost()
  if gone then
    req.phase, req.note = "failed", gone
    settle(run, true)
    return
  end
  if req.phase == "waiting" then
    -- The turn ahead settled with no record to say so: an Esc the session's
    -- safety net has found, or the status line leaving the screen after a Stop.
    -- The design says an interrupt DROPS a waiting request; this sends it
    -- instead: Claude is idle and the box clear, which is what it waited for.
    -- The gate looks at the screen too, and sends only when both agree.
    if session.state().phase == "idle" then
      resume(run)
    end
    return
  end
  local status = parser.status()
  settle(
    run,
    request.on_tick(req, record.now_ms(), {
      working = status.working,
      box = parser.input_draft() ~= nil,
    })
  )
end

-- Take the one place in flight.
---@param buf integer
---@param win integer
---@param req floating_claude.InlineRequest
---@return floating_claude.InlineRun
local function acquire(buf, win, req)
  local run = { req = req, buf = buf, win = win, diff = false }
  current = run
  -- From here Claude works on the code in front of you, which the float would
  -- cover: it does not come back for this (attention.lua).
  session.set_inline(true)
  session.on_record("inline", on_record)
  run.timer = vim.uv.new_timer()
  run.timer:start(
    TICK_MS,
    TICK_MS,
    vim.schedule_wrap(function()
      tick(run)
    end)
  )
  return run
end

-- What session mode lacks to take a request now, if anything: why it cannot,
-- and what the lines say if the request is asked of a `claude -p` instead.
---@return string|nil why
---@return string|nil note
local function session_gap()
  if not require("floating-claude").is_running() then
    return "Claude isn't running · start it with :ClaudeCode", NO_SESSION
  end
  if not session.active() then
    return hooks_needed(), UNHEARD
  end
end

---@class floating_claude.InlineRoute
---@field mode "session"|"headless"|nil nil when the request cannot go
---@field note string|nil
---@field why string|nil

-- Where a request goes now: the mode it runs in, with the note the lines carry
-- if it was sent there for want of a session, or why it cannot go at all.
---@param ctx floating_claude.InlineContext
---@return floating_claude.InlineRoute
local function route(ctx)
  if current then
    return { why = "An inline request is already running · " .. request.CANCEL .. " it" }
  end
  if ctx.mode ~= "session" then
    return { mode = "headless" }
  end
  local why, note = session_gap()
  if not why then
    return { mode = "session" }
  end
  -- Asked for the session by name, a request gets it or is told why not. Left
  -- to `inline.mode`, it goes to a `claude -p` if `inline.fallback` allows.
  if ctx.explicit or not config.inline_fallback() then
    return { why = why }
  end
  return { mode = "headless", note = note }
end

-- What the input wears on its border: where a request typed into it would go,
-- as route() sees it now. A request that cannot go at all is refused, saying
-- why, at the submit; its title keeps the mode that was asked for.
---@param ctx floating_claude.InlineContext
---@return string
local function input_title(ctx)
  local mode = route(ctx).mode or ctx.mode
  return (" Claude Code - Inline (%s) "):format(mode == "headless" and "Headless" or "Session")
end

-- Where the request goes, or nil if it cannot, having said why.
---@param ctx floating_claude.InlineContext
---@return floating_claude.InlineRoute|nil
local function routed(ctx)
  local where = route(ctx)
  if where.why then
    vim.notify(where.why, vim.log.levels.WARN)
    return nil
  end
  return where
end

-- Write the buffer, since Claude reads the file on disk and would otherwise be
-- asked about lines that are not in it. nil when it was written (or needed no
-- writing), else why not.
---@param buf integer
---@return string|nil
local function save(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" or vim.bo[buf].buftype ~= "" then
    return "Inline mode needs a file: this buffer is not one on disk"
  end
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
    vim.cmd("silent update")
  end)
  if not ok then
    err = tostring(err):match("Vim%(update%):(.*)$") or tostring(err)
    return ("Inline mode couldn't save %s for Claude: %s"):format(
      vim.fn.fnamemodify(name, ":~:."),
      vim.trim(err)
    )
  end
end

-- Session mode: type the request into the Claude the float is running.
---@param ctx floating_claude.InlineContext
---@param instruction string
local function start_session(ctx, instruction)
  -- The lines go up before the save, for their mark is what follows the code:
  -- saving runs BufWritePre, where a formatter may move it, and Claude is asked
  -- about the lines where the save has left them.
  lines.render(ctx.buf, ctx.row, { "▸ " .. vim.trim((instruction:gsub("%s+", " "))) }, {
    first_row = ctx.first_row,
    on_enter = open_claude,
  })
  local unsaved = save(ctx.buf)
  if unsaved then
    lines.clear(ctx.buf)
    vim.notify(unsaved, vim.log.levels.WARN)
    return
  end
  local first, last = lines.range(ctx.buf)
  first, last = first or ctx.first_row, last or ctx.row
  local req = request.new({
    file = vim.api.nvim_buf_get_name(ctx.buf),
    cwd = state.cwd,
    line1 = first + 1,
    line2 = last + 1,
    instruction = instruction,
  })
  local run = acquire(ctx.buf, ctx.win, req)
  apply(run, verdict())
  settle(run, true, { row = last, first_row = first })
end

-- What the lines say of a headless request, besides the instruction and Claude's words.
local THINKING = "thinking… · " .. request.CANCEL
local EDITING = "editing…"
local NO_REPLY = "no reply"
local EDITED = "edited · u undoes it"
local REJECTED = "rejected"
local STALE = "the lines changed since Claude was asked · nothing written"
local STOPPED = "stopped: the buffer changed under the edit · u undoes what was written"
local PARTLY = "partly written · u undoes it"
local READ_ONLY = "can't edit: the buffer is not modifiable"
local REVIEW = ("accept %s · reject %s"):format(apply_edit.KEYS.accept, apply_edit.KEYS.reject)

-- The last paragraph of `body`, on one line: what the lines show of an answer
-- that is still being written.
---@param body string
---@return string
local function latest_paragraph(body)
  local last
  for paragraph in (body .. "\n\n"):gmatch("(.-)\n%s*\n") do
    if paragraph:match("%S") then
      last = paragraph
    end
  end
  return last and vim.trim((last:gsub("%s+", " "))) or ""
end

-- The lines of an edit's body. While the reply is arriving the last of them is
-- a line still being written, so it is left out until a newline follows it; once
-- the reply is whole every line counts, minus the empty one a final newline
-- leaves.
---@param body string
---@param whole boolean
---@return string[]
local function edit_lines(body, whole)
  local out = vim.split(body, "\n", { plain = true })
  if not whole or out[#out] == "" then
    table.remove(out)
  end
  return out
end

-- The whole answer, in a scratch float: `q` or <Esc> closes it.
---@param text string
local function open_answer(text)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(vim.trim(text), "\n", { plain = true }))
  vim.bo[buf].modifiable = false
  local width = math.max(20, math.min(100, math.floor(vim.o.columns * 0.8)))
  local most = math.max(3, math.floor(vim.o.lines * 0.8))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = most,
    row = math.floor((vim.o.lines - most) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " Claude ",
    title_pos = "center",
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  -- No taller than the answer is.
  local rows = vim.api.nvim_win_text_height(win, {}).all
  vim.api.nvim_win_set_height(win, math.max(1, math.min(rows, most)))
  for _, lhs in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", lhs, function()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
    end, { buffer = buf, nowait = true, desc = "Close the answer" })
  end
end

-- What is sent with the instruction: the selection, the lines around it, and the
-- diagnostics in it. The buffer as it is, saved or not.
---@param ctx floating_claude.InlineContext
---@param instruction string
---@return table
local function headless_context(ctx, instruction)
  local buf = ctx.buf
  local count = vim.api.nvim_buf_line_count(buf)
  local last = math.min(ctx.row, count - 1)
  local first = math.min(ctx.first_row, last)
  local around = math.max(0, config.options.inline.headless.context_lines)
  local name = vim.api.nvim_buf_get_name(buf)

  local diagnostics = vim.tbl_filter(function(d)
    return d.lnum >= first and d.lnum <= last
  end, vim.diagnostic.get(buf))
  table.sort(diagnostics, function(a, b)
    return a.lnum < b.lnum or (a.lnum == b.lnum and a.col < b.col)
  end)

  return {
    file = name ~= "" and vim.fn.fnamemodify(name, ":.") or "[No Name]",
    filetype = vim.bo[buf].filetype,
    line1 = first + 1,
    line2 = last + 1,
    lines = vim.api.nvim_buf_get_lines(buf, first, last + 1, false),
    before = vim.api.nvim_buf_get_lines(buf, math.max(0, first - around), first, false),
    after = vim.api.nvim_buf_get_lines(buf, last + 1, math.min(count, last + 1 + around), false),
    diagnostics = vim.tbl_map(function(d)
      local severity = vim.diagnostic.severity[d.severity or vim.diagnostic.severity.ERROR]
      return ("%d:%d %s: %s"):format(
        d.lnum + 1,
        d.col + 1,
        (severity or "ERROR"):lower(),
        vim.trim((d.message:gsub("%s+", " ")))
      )
    end, diagnostics),
    instruction = instruction,
  }
end

-- Headless mode: a `claude -p` of its own, sent the code in front of you.
---@param ctx floating_claude.InlineContext
---@param instruction string
---@param note string|nil why it is a request of its own, when session mode could not take it
local function start_headless(ctx, instruction, note)
  local options = config.options.inline.headless
  local buf = ctx.buf
  -- Before the place is taken: what cannot be built must not leave it held.
  local sent = headless_context(ctx, instruction)
  local prompt = reply.prompt(sent)

  local run = { buf = buf, win = ctx.win, diff = false }
  current = run

  -- What the reply has been so far, and what the lines show of it.
  local h = {
    asked = vim.trim((instruction:gsub("%s+", " "))),
    text = "", -- everything Claude said
    kind = "pending", -- as reply.parse reads it
    body = "",
    count = 0, -- the lines of the edit given to `edit`
    done = false,
    failed = nil, ---@type string|nil
    outcome = nil, ---@type string|nil what became of an edit
  }
  ---@type floating_claude.Review|floating_claude.Stream|nil
  local edit
  local handle
  local group

  local function items()
    local out = { "▸ " .. h.asked }
    if h.failed then
      table.insert(out, "Claude: " .. h.failed)
    elseif h.kind == "answer" and (h.done or h.body:match("%S")) then
      local paragraph = latest_paragraph(h.body)
      table.insert(out, paragraph ~= "" and ("Claude: " .. paragraph) or NO_REPLY)
    elseif h.kind == "edit" and not h.done then
      table.insert(out, EDITING)
    elseif not h.done then
      table.insert(out, THINKING)
    end
    if h.outcome then
      table.insert(out, h.outcome)
    end
    -- Last, so the cap cuts it before the instruction and Claude's words.
    if note then
      table.insert(out, note)
    end
    return out
  end

  -- The range the lines are about, when its code has moved on its own account:
  -- after a stream's writes, the rows it holds.
  local function place()
    if edit and options.apply == "stream" and not edit.stopped then
      local first, last = edit.range()
      return { row = last, first_row = first }
    end
  end

  local function show(at)
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    local enter
    if h.kind == "answer" and h.body:match("%S") then
      local whole = h.body
      enter = function()
        open_answer(whole)
      end
    end
    lines.render(buf, at and at.row, items(), { first_row = at and at.first_row, on_enter = enter })
    -- Once the request is over and no review waits: after an edit's writes,
    -- which are not changes of yours.
    release(buf)
  end

  -- Let go of the request, and of the process and the buffer lock it holds.
  run.cancel = function()
    if group then
      pcall(vim.api.nvim_del_augroup_by_id, group)
      group = nil
    end
    if handle then
      handle.stop()
    end
    if edit and options.apply == "stream" then
      edit.finish()
    end
  end

  local function review_ended(how)
    -- A request that failed says so; what became of its edit is not news.
    h.outcome = not h.failed
        and (how == "accepted" and EDITED or how == "rejected" and REJECTED or STALE)
      or nil
    -- Rejected while Claude was still writing: that is a cancel.
    finish(run)
    show()
  end

  -- Give what has been read of the edit to the review or the stream. `whole`: the
  -- reply is over, so the last line counts and an empty edit is one that deletes.
  ---@param whole boolean
  ---@return boolean ok false when the edit cannot go on
  local function step_edit(whole)
    local all = edit_lines(h.body, whole)
    if not edit then
      if not vim.bo[buf].modifiable then
        h.outcome = READ_ONLY
        return false
      end
      -- The range where the code is now, wherever the lines have followed it to.
      local first, last = lines.range(buf)
      first, last = first or ctx.first_row, last or ctx.row
      if options.apply == "stream" and not whole and #all == 0 then
        return true
      end
      -- An edit is over the lines Claude was sent, and only those: if they have
      -- been changed since -- a line typed over, or one put in among them, which
      -- the range above cannot tell -- a stream would overwrite what you did
      -- while it thought, and a review would offer to. (A review goes on looking
      -- after its own lines, and checks them again when you accept.)
      if
        not vim.deep_equal(vim.api.nvim_buf_get_lines(buf, first, last + 1, false), sent.lines)
      then
        h.outcome = STALE
        return false
      end
      if options.apply == "stream" then
        edit = apply_edit.stream(buf, first + 1, last + 1)
      else
        edit = apply_edit.review(buf, first + 1, last + 1, {
          can_accept = function()
            return h.done
          end,
          on_end = review_ended,
        })
      end
    end
    -- A reply can reshape what it has said (a fence closing), but never takes
    -- back a line already drawn: the whole reply settles it.
    if not whole and #all < h.count then
      return true
    end
    h.count = #all
    edit.update(all)
    if options.apply == "stream" and edit.stopped then
      h.outcome = STOPPED
      return false
    end
    return true
  end

  -- The request cannot go on: stop it, and show where it stands.
  local function abandon()
    h.done = true
    finish(run)
    show(place())
  end

  local function guard()
    if current ~= run then
      return false
    end
    if not vim.api.nvim_buf_is_valid(buf) then
      finish(run)
      return false
    end
    return true
  end

  show({ row = ctx.row, first_row = ctx.first_row })
  -- Without a buffer there is nowhere to show the reply, and nothing to edit.
  group = vim.api.nvim_create_augroup("FloatingClaudeInlineHeadless" .. buf, { clear = true })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        finish(run)
      end)
    end,
  })

  -- A command that cannot even be started (not a list, say) throws: it must not
  -- leave the place held.
  local ok, result = pcall(process.start, {
    cmd = options.cmd,
    model = options.model or false,
    system = reply.SYSTEM,
    prompt = prompt,
    on_delta = function(piece)
      if not guard() then
        return
      end
      h.text = h.text .. piece
      local parsed = reply.parse(h.text)
      h.kind, h.body = parsed.kind, parsed.body
      if h.kind == "edit" and not step_edit(false) then
        return abandon()
      end
      show(place())
    end,
    on_done = function()
      if not guard() then
        return
      end
      local parsed = reply.parse(h.text)
      if parsed.kind == "pending" then
        -- It never got past its first word: what there is, is an answer.
        parsed = { kind = "answer", body = h.text:match("%S") and h.text or "" }
      end
      h.kind, h.body = parsed.kind, parsed.body
      h.done = true
      if h.kind == "edit" then
        if not step_edit(true) then
          return abandon()
        end
        h.outcome = options.apply == "stream" and EDITED or REVIEW
      end
      -- The request is over; a review is still waiting for you.
      finish(run)
      show(place())
    end,
    on_error = function(msg)
      if not guard() then
        return
      end
      h.failed = msg
      if edit then
        if options.apply == "stream" then
          edit.finish()
          h.outcome = PARTLY
        else
          edit.reject()
        end
      end
      abandon()
    end,
  })
  if ok then
    handle = result
  else
    h.failed = "cannot start the request: " .. vim.trim((tostring(result):gsub("^.-:%d+: ", "")))
    abandon()
  end
end

---@param ctx floating_claude.InlineContext
---@param instruction string
local function submit(ctx, instruction)
  -- Asked again, for the input stayed open while things may have changed.
  local where = routed(ctx)
  if not where then
    return
  end
  -- A review this buffer was waiting on is rejected: this request replaces it.
  apply_edit.clear(ctx.buf)
  -- The lines it shows are this request's from here: they stay while it is pending.
  lines.hold(ctx.buf)
  if where.mode == "headless" then
    start_headless(ctx, instruction, where.note)
  else
    start_session(ctx, instruction)
  end
end

--- Open the input under the range, and dispatch what you type.
---@param opts { line1: integer, line2: integer, mode: "session"|"headless"|nil }
---  `line1`/`line2`: the 1-based lines, as a command's range gives them.
---  `mode`: for this request only, and asked for by name: "session" is never
---  handed to a `claude -p` for want of a session. Otherwise `inline.mode`,
---  which `inline.fallback` may send to headless.
function M.ask(opts)
  if not config.options.inline.enabled then
    vim.notify("Inline mode is turned off (inline.enabled = false)", vim.log.levels.INFO)
    return
  end
  local ctx = {
    buf = vim.api.nvim_get_current_buf(),
    win = vim.api.nvim_get_current_win(),
    first_row = math.min(opts.line1, opts.line2) - 1,
    row = math.max(opts.line1, opts.line2) - 1,
    mode = (opts.mode or config.options.inline.mode) == "headless" and "headless" or "session",
    explicit = opts.mode ~= nil,
  }
  -- Before the input, so you are not asked to type what cannot go.
  if not routed(ctx) then
    return
  end
  input.open({
    win = ctx.win,
    row = ctx.row,
    -- Asked again as you type: Claude can start or stop while the input is open.
    title = function()
      return input_title(ctx)
    end,
    on_submit = function(text)
      submit(ctx, text)
    end,
  })
end

--- Claude's job is gone (it exited, or was closed): a request in flight can
--- never hear its end, so it ends as failed, saying so, and lets go of the place
--- and of what it set (the timer, its listener, the session's inline flag). The
--- lines stay, and so does <CR> on them.
function M.claude_exited()
  local run = current
  -- A headless request has a process of its own: Claude in the float is not its job.
  if not run or run.cancel then
    return
  end
  run.req.phase, run.req.note = "failed", EXITED
  settle(run, true)
end

--- Take the inline lines down from a buffer, and let go of the request they
--- belong to, if one is in flight: it goes on in Claude, but nothing follows it
--- here, and the next request is free to go (waiting its turn if Claude is busy).
--- This is a choice beyond the spec, for a request stuck for any reason has no
--- other way out, in any phase. A headless request is stopped, which is how it is
--- cancelled, and a review waiting for you is rejected.
---@param buf integer|nil defaults to the current buffer
function M.clear(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if current and current.buf == buf then
    finish(current)
  end
  -- A review is rejected with the lines it was announced on.
  apply_edit.clear(buf)
  lines.clear(buf)
end

-- A headless request is a process of ours: it does not outlive Neovim.
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("FloatingClaudeInlineLeave", { clear = true }),
  desc = "Stop the headless inline request, if there is one",
  callback = function()
    if current and current.cancel then
      finish(current)
    end
  end,
})

return M
