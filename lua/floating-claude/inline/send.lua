-- Getting an inline request into Claude: whether now is a good time, how it
-- goes in, and whether the text sitting in Claude's input box is something you
-- typed.

local parser = require("floating-claude.parser")
local record = require("floating-claude.hooks.record")

local M = {}

--- Whether to send now, given how inline.when_busy is set and what Claude is
--- doing. Pure.
---
---   "send"   -- send now (with `send`, mid-turn too: Claude Code queues it).
---   "asking" -- Claude is waiting on you: a dialog, a question, a failure.
---   "starting" -- Claude has not drawn its input box yet: send once it has.
---   "draft"  -- there is text in the input box that a paste would mix with.
---   "wait"   -- Claude is mid-turn: send on Stop.
---
--- `when_busy = "send"` skips only the waiting. A half-written prompt is never
--- sent over, nor a question answered, whichever way it is set, so `send` is
--- `wait` that never returns "wait".
---
--- `draft` is parser.input_draft(): "" for an empty box, nil when it could not
--- be read -- which counts as a draft, since pasting over one is the one thing
--- that cannot be taken back. Claude Code also fills an empty box with a
--- suggested next prompt, which reads exactly like a draft on the screen. A paste
--- replaces that, so it is safe, and it would otherwise refuse after nearly every
--- turn. So text in the box is only a draft if you put it there: `typed` is
--- send.typed() (see watch_typing), and with no word on it (nil) the text is
--- taken as typed.
---
--- A Claude just started has no box on the screen yet, so the box cannot be read
--- there either; but there is nothing to paste over, nor anything to paste into.
--- `starting` (not send.box_seen()) says so, and the request waits for the box,
--- however `when_busy` is set. Once the box has been seen, one that cannot be read
--- is something over it, a dialog or a panel: a draft, as before.
---@param when_busy "wait"|"send"
---@param session_phase "idle"|"working"|"request"
---@param draft string|nil
---@param typed boolean|nil
---@param starting boolean|nil
---@return "send"|"wait"|"starting"|"draft"|"asking"
function M.gate(when_busy, session_phase, draft, typed, starting)
  if session_phase == "request" then
    return "asking"
  end
  if draft == nil and starting then
    return "starting"
  end
  if draft == nil or (draft ~= "" and typed ~= false) then
    return "draft"
  end
  if session_phase == "working" and when_busy ~= "send" then
    return "wait"
  end
  return "send"
end

--- Type the text into Claude's terminal and press Enter. It goes in as one
--- bracketed paste, so a line break in it is a line break in the prompt and not
--- a submit. The Enter is a write of its own: it submitted the paste whether it
--- came with it or after it (the spike's finding), and this way it never has to
--- be waited for.
---@param jobid integer
---@param text string
function M.paste(jobid, text)
  -- An escape would close the paste early and leave the rest to be read as keys.
  text = text:gsub("\27", "")
  vim.fn.chansend(jobid, "\27[200~" .. text .. "\27[201~")
  vim.fn.chansend(jobid, "\r")
end

local ns = vim.api.nvim_create_namespace("floating-claude-inline-typing")
local typed = false
-- When something was last put into the terminal (record.now_ms()); nil with
-- nothing typed.
local typed_at = nil
-- What the box held when last read with nothing typed: Claude Code's
-- suggestion, or "". A box that still holds it after a key was typed holds no
-- draft (see note_box). nil until read.
local quiet = nil
-- A key since then took the suggestion (Tab, the right arrow): the box reads the
-- same, but the text is yours now.
local took = false
-- The box has been read since the watch began: until it has, Claude is starting.
local seen = false
-- The buffer being watched, and our hold on vim.paste while it is.
local watched = nil
local original_paste, wrapper = nil, nil
-- The keys, as typed, of floating-claude's own terminal-mode mappings in the
-- watched buffer (see watch_typing): a set.
local own_keys = {}
-- Our hold on claudecode.nvim's sends (see wrap_sends): { tbl, name, original,
-- wrapper } each.
local sends = {}

local CR, ESC, CTRL_BSL = "\r", "\27", "\28"

--- How long, in ms, after a key the screen is not believed to show it yet: a
--- read of the box in that time does not forget what was typed.
M.SETTLE_MS = 500

-- Whether a key that reaches the terminal is still not typing: Enter sends the
-- box and Esc leaves it, the mouse types nothing -- but for the middle button,
-- which pastes -- and Ctrl-\ Ctrl-N (or Ctrl-O) takes you out of terminal mode
-- without a byte reaching it. `prev` is the key typed before this one.
---@param pressed string
---@param prev string|nil
---@return boolean
local function is_quiet(pressed, prev)
  if pressed == CR or pressed == ESC or pressed == CTRL_BSL or own_keys[pressed] then
    return true
  end
  if prev == CTRL_BSL and (pressed == "\14" or pressed == "\15") then
    return true
  end
  local ok, name = pcall(vim.fn.keytrans, pressed)
  if not ok then
    return false
  end
  -- The key's name without its modifiers and click count: <C-2-LeftMouse> is LeftMouse.
  local base = name:match("^<(.*)>$")
  base = base and base:gsub("^.*%-", "")
  if not base then
    return false
  end
  return base == "LeftMouse"
    or base == "RightMouse"
    or base == "MouseMove"
    or base:find("Release$") ~= nil
    or base:find("Drag$") ~= nil
    or base:find("^ScrollWheel") ~= nil
end

--- Whether a key counts as typing into the terminal of `buf`: one you pressed
--- (not one a macro or feedkeys made) with that buffer current and in terminal
--- mode.
---
--- Any such key, and not only text: Claude Code makes a draft out of others
--- too -- the up arrow and Ctrl-R bring back an earlier prompt, Tab and the
--- right arrow take its suggestion -- and so may a mapping of yours, which is
--- why a key a mapping took counts as well (`pressed` is what you typed, `key`
--- what the mapping made of it). All but Enter, Esc, the mouse (not its middle
--- button, which pastes), the way out of terminal mode and floating-claude's
--- own mappings (the key that minimizes the float): see is_quiet. Taking a key
--- too many for typing costs a request that says there is a draft; one too few,
--- a paste into your text.
---
--- A put (`p`, `P`) in terminal-normal mode counts as well -- or as the one
--- command `<C-\><C-o>` runs -- for it sends the register to the terminal.
---@param buf integer
---@param key string
---@param pressed string
---@param mode string
---@param current integer
---@param prev string|nil the key typed before this one
---@return boolean
function M.is_typing(buf, key, pressed, mode, current, prev)
  if current ~= buf or pressed == "" then
    return false
  end
  -- "ntT": the one command <C-\><C-o> runs from terminal mode.
  if mode == "nt" or mode == "ntT" then
    return pressed == key and (key == "p" or key == "P")
  end
  return mode == "t" and not is_quiet(pressed, prev)
end

--- Whether Claude's input box is on the screen now. A key typed while it is
--- not -- a dialog is up, a panel has taken the screen -- is not going into the
--- box, so it is not a draft. A function of its own so a spec can say.
---
--- It is read just before a key goes in, so it is also where the box is seen as
--- it was before you typed (note_box).
---@return boolean
function M.box_readable()
  local draft = parser.input_draft()
  M.note_box(draft)
  return draft ~= nil
end

local function mark_typed()
  typed, typed_at = true, record.now_ms()
end

local function forget_typed()
  typed, typed_at, took = false, nil, false
end

-- Whether a key takes Claude Code's suggestion into the box as text.
---@param pressed string
---@return boolean
local function takes_suggestion(pressed)
  local ok, name = pcall(vim.fn.keytrans, pressed)
  return ok and (name == "<Tab>" or name == "<Right>")
end

local function has_text(lines)
  for _, line in ipairs(lines) do
    if line ~= "" then
      return true
    end
  end
  return false
end

-- A paste from outside (the terminal's bracketed paste, which Neovim hands to
-- vim.paste) puts text in Claude's box without a key being read. Count it, and
-- go on to the paste that would have happened.
local function wrap_paste()
  if wrapper and vim.paste == wrapper then
    return
  end
  -- Held by the wrapper itself, which may outlive our hold on it (see
  -- unwatch_typing).
  local inner = vim.paste
  original_paste = inner
  wrapper = function(lines, ...)
    if
      watched
      and vim.api.nvim_get_current_buf() == watched
      and has_text(lines)
      and M.box_readable()
    then
      mark_typed()
    end
    return inner(lines, ...)
  end
  vim.paste = wrapper
end

-- What follows a send of claudecode.nvim's: it counts, once it is made -- a
-- mention that has to start Claude first lands under the watch of the Claude it
-- started -- and its answer goes back as it was.
local function after_send(...)
  if watched then
    mark_typed()
  end
  return ...
end

-- claudecode.nvim puts text into Claude's box with no key pressed: an
-- @-mention (`:ClaudeCodeSend`, `:ClaudeCodeAdd`) and the text its terminal
-- sends (`:ClaudeCodeSendText!` leaves it unsent). Each counts as typed. Only
-- what is loaded, under the names this version has; anything else is left as
-- it is.
local function wrap_sends()
  for _, target in ipairs({
    { "claudecode", "send_at_mention" },
    { "claudecode.terminal", "send_to_terminal" },
  }) do
    local tbl, name = package.loaded[target[1]], target[2]
    if type(tbl) == "table" and type(tbl[name]) == "function" then
      local held = false
      for _, hold in ipairs(sends) do
        if hold.tbl == tbl and hold.name == name and tbl[name] == hold.wrapper then
          held = true
        end
      end
      if not held then
        local inner = tbl[name]
        local hold = { tbl = tbl, name = name, original = inner }
        hold.wrapper = function(...)
          return after_send(inner(...))
        end
        tbl[name] = hold.wrapper
        table.insert(sends, hold)
      end
    end
  end
end

-- Put claudecode.nvim's sends back as they were, but for one something wrapped
-- since: that stays, and passes through ours, now quiet.
local function unwrap_sends()
  for _, hold in ipairs(sends) do
    if hold.tbl[hold.name] == hold.wrapper then
      hold.tbl[hold.name] = hold.original
    end
  end
  sends = {}
end

--- Start watching for text put into the terminal in `buf` -- keys typed into
--- it, a paste, a put, claudecode.nvim's sends -- in place of any watch before
--- it. What was typed before is forgotten.
---@param buf integer
---@param opts { own_keys: string[]|nil }|nil `own_keys`: the lhs of floating-claude's
---  own terminal-mode mappings in `buf`, which are not typing.
function M.watch_typing(buf, opts)
  forget_typed()
  quiet, watched, seen = nil, buf, false
  own_keys = {}
  for _, lhs in ipairs(opts and opts.own_keys or {}) do
    own_keys[vim.keycode(lhs)] = true
  end
  vim.on_key(nil, ns)
  local prev = nil
  vim.on_key(function(key, pressed)
    -- Every key, not only the first: typed_at is when the last one went in. The
    -- box is looked at last, for it is the one test that reads the screen.
    local before = prev
    if pressed ~= "" then
      prev = pressed
    end
    if
      M.is_typing(
        buf,
        key,
        pressed,
        vim.api.nvim_get_mode().mode,
        vim.api.nvim_get_current_buf(),
        before
      ) and M.box_readable()
    then
      mark_typed()
      took = took or takes_suggestion(pressed)
    end
  end, ns)
  wrap_paste()
  wrap_sends()
end

--- Stop watching, and put vim.paste and claudecode.nvim's sends back as they
--- were -- unless something wrapped them since, which stays where it is and
--- passes through ours, now quiet. For when the terminal is gone, and for specs.
function M.unwatch_typing()
  vim.on_key(nil, ns)
  forget_typed()
  quiet, watched, seen = nil, nil, false
  own_keys = {}
  if wrapper and vim.paste == wrapper then
    vim.paste = original_paste
  end
  original_paste, wrapper = nil, nil
  unwrap_sends()
end

--- Whether anything has been put into the watched terminal since the last
--- reset_typed() (or since the watch began).
---@return boolean
function M.typed()
  return typed
end

--- When anything was last put into the watched terminal, in record.now_ms()'s
--- time: nil when nothing has been since the last reset_typed() (or since the
--- watch began). Whoever reads the box uses it to tell an empty read that is
--- true from one that is only the screen not yet redrawn after a key.
---@return integer|nil
function M.typed_at()
  return typed_at
end

--- Forget what was typed: Claude has taken the prompt, and the box is its own.
function M.reset_typed()
  forget_typed()
end

--- Take in a read of Claude's input box (parser.input_draft()). Call it with
--- each read.
---
--- With nothing typed, what the box holds is remembered: Claude Code's
--- suggestion, or "". Once something has been typed, a box that reads empty, or
--- exactly what was remembered, holds no draft -- the key was a stray one, an
--- arrow or Ctrl-C that left the suggestion where it was -- so what was typed is
--- forgotten. Anything else is a draft: a prompt brought back, an @-mention,
--- text typed, or the suggestion taken with Tab or the right arrow, which reads
--- the same but is yours now. A box that could not be read (nil) changes nothing.
---
--- The screen may not be redrawn yet a moment after a key, so within
--- SETTLE_MS of the last one nothing is forgotten (and see as_before, for the
--- gate's own read).
---@param draft string|nil
function M.note_box(draft)
  seen = seen or draft ~= nil
  if draft == nil or (typed_at and record.now_ms() - typed_at < M.SETTLE_MS) then
    return
  end
  if draft == "" then
    forget_typed()
    quiet = ""
  elseif not typed then
    quiet = draft
  elseif draft == quiet and not took then
    forget_typed()
  end
end

--- Take in a read of the box at the end of a turn: what it holds is remembered
--- when nothing is typed, as note_box does. Typing is never forgotten here: a key
--- that went in a moment before the Stop may not be on the screen yet, and the
--- next read of the box, by a key or a request, is soon enough.
---@param draft string|nil
function M.note_stop(draft)
  seen = seen or draft ~= nil
  if draft ~= nil and not typed then
    quiet = draft
  end
end

--- Whether Claude's input box has been read since the watch began (note_box,
--- note_stop). Until it has, Claude is still starting: a box that cannot be read
--- is one not drawn yet, not one a dialog covers.
---@return boolean
function M.box_seen()
  return seen
end

--- Whether the box reads as it did before you typed -- empty, or Claude's
--- suggestion untouched -- so that note_box would forget what was typed. A read
--- like that a moment after a key may only be the screen not redrawn yet.
---@param draft string|nil
---@return boolean
function M.as_before(draft)
  return draft == "" or (draft ~= nil and draft == quiet and not took)
end

return M
