-- Internal state machine and nvim-dap listener installation.
-- This file is private to lua/nvim-dapper/session/; do not import elsewhere.
--
-- nvim-dap listener hooks verified against nvim-dap commit d5b09c2 (2024-01).
-- Minimum supported nvim-dap version: 0.8.0 (see README for upgrade notes).

local events = require("nvim-dapper.session.events")

local M = {}

-- ─── Private state (task 2.1) ───────────────────────────────────────────────

---@type table<dapper.SessionId, dapper.SessionEntry>
local sessions = {}

---@type dapper.SessionId|nil
local focused_session_id = nil

---@type table<string, function[]>
local subscribers = {}

-- Map from session-object reference → generated session_id string.
-- Allows listener callbacks (which receive the raw session table) to produce
-- a stable, human-readable session_id without requiring nvim-dap internals.
local session_obj_to_id = {}
local next_session_seq = 0

local LISTENER_KEY = "nvim-dapper-session-manager"

-- ─── Internal helpers ────────────────────────────────────────────────────────

---Cancel a pending timer handle if it has not yet fired.  Accepts either a
---real `uv_timer_t` (as returned by `vim.defer_fn` in Neovim 0.10+) or the
---test harness stub (a plain table exposing `:stop()` / `:close()`).  Safe to
---call multiple times; subsequent calls are no-ops because the timer is
---closed and dropped by the caller.
local function cancel_timer(timer)
  if not timer then return end
  pcall(function() timer:stop() end)
  pcall(function() timer:close() end)
end

---Return the string session_id for a session object, generating one on first
---observation.  Falls back to session.id if nvim-dap exposes it directly.
---@param session table
---@return dapper.SessionId
local function get_session_id(session)
  if type(session.id) == "string" or type(session.id) == "number" then
    return tostring(session.id)
  end
  if session_obj_to_id[session] then
    return session_obj_to_id[session]
  end
  next_session_seq = next_session_seq + 1
  local sid = "session-" .. next_session_seq
  session_obj_to_id[session] = sid
  return sid
end

---Return the entry for a session, or nil.
---@param session_id dapper.SessionId
---@return dapper.SessionEntry|nil
local function get_entry(session_id)
  return sessions[session_id]
end

---Create a fresh SessionEntry.
---@param session_id dapper.SessionId
---@return dapper.SessionEntry
local function new_entry(session_id)
  return {
    session_id       = session_id,
    focused_thread_id = nil,
    frame_id         = nil,
    last_frame_id_seen = nil,
    stopped_threads  = {},
    initialized      = false,
    terminated_paths = {},
    exit_code        = nil,
    termination_timer = nil,
    init_timeout_timer = nil,
    is_attach        = false,
  }
end

-- ─── dispatch (tasks 2.4 + 2.5) ─────────────────────────────────────────────

---Internal dispatch: validates kind, then calls each subscriber in FIFO order
---with pcall isolation.  Takes a snapshot of the subscriber table at the start
---so that handlers may safely call subscribe/unsubscribe mid-dispatch.
---@param event dapper.SessionEvent
local function dispatch(event)
  if not events.is_valid_kind(event.kind) then
    vim.notify(
      string.format("[nvim-dapper] Unknown event kind %q — not dispatching", tostring(event.kind)),
      vim.log.levels.ERROR
    )
    return
  end

  -- Snapshot subscriber ids and their handler lists (task 2.4 / spec mutation contract).
  -- We retain the original list table reference per sid so we can detect
  -- "unsubscribe + re-subscribe under the same id mid-dispatch" — in that case
  -- subscribers[sid] is a NEW list and the old snapshot's handlers must NOT replay.
  local id_order = {}
  local snapshot = {}
  local list_ref = {}
  for sid, handlers in pairs(subscribers) do
    table.insert(id_order, sid)
    list_ref[sid] = handlers
    local copy = {}
    for _, h in ipairs(handlers) do
      table.insert(copy, h)
    end
    snapshot[sid] = copy
  end

  for _, sid in ipairs(id_order) do
    for _, handler in ipairs(snapshot[sid]) do
      -- Skip if (a) the subscriber was removed during this dispatch, or (b) the
      -- registration under this sid was replaced by an unsubscribe+subscribe pair
      -- in the same dispatch. Identity comparison catches both.
      if subscribers[sid] == list_ref[sid] then
        local ok, err = pcall(handler, event)
        if not ok then
          vim.notify(
            string.format(
              "[nvim-dapper] Handler error in subscriber %q: %s",
              sid, tostring(err)
            ),
            vim.log.levels.ERROR
          )
        end
      end
    end
  end
end

-- ─── Pull accessors (task 2.2) ───────────────────────────────────────────────

---@return dapper.SessionId|nil
function M.current_session()
  return focused_session_id
end

---@return integer|nil
function M.current_thread()
  if not focused_session_id then return nil end
  local entry = sessions[focused_session_id]
  return entry and entry.focused_thread_id or nil
end

---@return boolean
function M.is_paused()
  if not focused_session_id then return false end
  local entry = sessions[focused_session_id]
  if not entry then return false end
  local tid = entry.focused_thread_id
  if tid == nil then return false end
  return entry.stopped_threads[tid] == true
end

---@return integer|nil
function M.current_frame()
  if not M.is_paused() then return nil end
  local entry = sessions[focused_session_id]
  return entry and entry.frame_id or nil
end

---@return boolean
function M.is_running()
  if not focused_session_id then return false end
  local entry = sessions[focused_session_id]
  if not entry or not entry.initialized then return false end
  return not M.is_paused()
end

-- ─── Subscribe / unsubscribe (task 2.3) ─────────────────────────────────────

---Register a handler under subscriber_id.  Multiple handlers under the same
---subscriber_id are allowed; unsubscribe removes all of them atomically.
---@param subscriber_id string  non-empty caller-chosen key, e.g. "variables-view"
---@param handler fun(event: dapper.SessionEvent)
function M.subscribe(subscriber_id, handler)
  assert(
    type(subscriber_id) == "string" and subscriber_id ~= "",
    "subscriber_id must be a non-empty string"
  )
  assert(type(handler) == "function", "handler must be a function")
  if not subscribers[subscriber_id] then
    subscribers[subscriber_id] = {}
  end
  table.insert(subscribers[subscriber_id], handler)
end

---Remove every handler registered under subscriber_id.  No-op if not found.
---@param subscriber_id string
function M.unsubscribe(subscriber_id)
  assert(
    type(subscriber_id) == "string" and subscriber_id ~= "",
    "subscriber_id must be a non-empty string"
  )
  subscribers[subscriber_id] = nil
end

-- ─── focus-shift helpers (task 2.6) ─────────────────────────────────────────

---Pick the next live session to focus after the current focused session ends.
---Prefers the session that has a thread in stopped state; otherwise any live
---session; returns nil if no other sessions exist.
---@return dapper.SessionId|nil
local function pick_next_focused_session()
  local any_sid = nil
  for sid, entry in pairs(sessions) do
    if sid ~= focused_session_id then
      any_sid = any_sid or sid
      -- prefer sessions with at least one stopped thread
      for _ in pairs(entry.stopped_threads) do
        return sid
      end
    end
  end
  return any_sid
end

-- ─── frame_changed emission helper (task 3.3) ────────────────────────────────

---Check whether the frame for `session_id` has changed compared to
---last_frame_id_seen; emit frame_changed if so.  Skips when last_frame_id_seen
---is nil (initial-pause exception — the stopped event already carries the frame).
---@param session_id dapper.SessionId
---@param new_frame_id integer|nil
local function maybe_emit_frame_changed(session_id, new_frame_id)
  local entry = sessions[session_id]
  if not entry then return end
  if entry.last_frame_id_seen == nil then return end  -- initial-pause exception
  if new_frame_id == entry.last_frame_id_seen then return end
  entry.frame_id = new_frame_id
  entry.last_frame_id_seen = new_frame_id
  dispatch(events.make(events.FRAME_CHANGED, {
    session_id = session_id,
    thread_id  = entry.focused_thread_id,
    frame_id   = new_frame_id,
  }))
end

-- ─── stopped handling (task 3.4) ─────────────────────────────────────────────

---Handle a stopped event body for the given session.
---Implements design D8 sticky-focus rules.
---@param session_id dapper.SessionId
---@param thread_id integer
---@param frame_id integer|nil
---@param reason string|nil
---@param raw_body table
local function handle_stopped(session_id, thread_id, frame_id, reason, raw_body)
  local entry = sessions[session_id]
  if not entry then return end

  entry.stopped_threads[thread_id] = true

  local prev_focused = entry.focused_thread_id

  if prev_focused == nil then
    -- First stop for this session: set focus, no thread_changed.
    entry.focused_thread_id = thread_id
    entry.frame_id = frame_id
    entry.last_frame_id_seen = frame_id   -- record so next stackTrace comparison works
    dispatch(events.make(events.STOPPED, {
      session_id = session_id,
      thread_id  = thread_id,
      frame_id   = frame_id,
      reason     = reason,
      data       = raw_body,
    }))
    -- No backup frame_changed (initial-pause exception; last_frame_id_seen now set).

  elseif prev_focused == thread_id then
    -- Stopping thread IS the focused thread.
    entry.frame_id = frame_id
    dispatch(events.make(events.STOPPED, {
      session_id = session_id,
      thread_id  = thread_id,
      frame_id   = frame_id,
      reason     = reason,
      data       = raw_body,
    }))
    -- Backup frame_changed check (D2).
    maybe_emit_frame_changed(session_id, frame_id)

  elseif entry.stopped_threads[prev_focused] then
    -- Non-focused thread stopped but focused thread is still stopped: no refocus.
    dispatch(events.make(events.STOPPED, {
      session_id = session_id,
      thread_id  = thread_id,
      frame_id   = frame_id,
      reason     = reason,
      data       = raw_body,
    }))

  else
    -- Non-focused thread stopped and focused thread is no longer stopped: refocus.
    entry.focused_thread_id = thread_id
    entry.frame_id = frame_id
    entry.last_frame_id_seen = frame_id
    dispatch(events.make(events.STOPPED, {
      session_id = session_id,
      thread_id  = thread_id,
      frame_id   = frame_id,
      reason     = reason,
      data       = raw_body,
    }))
    dispatch(events.make(events.THREAD_CHANGED, {
      session_id        = session_id,
      thread_id         = thread_id,
      previous_thread_id = prev_focused,
    }))
    dispatch(events.make(events.FRAME_CHANGED, {
      session_id = session_id,
      thread_id  = thread_id,
      frame_id   = frame_id,
    }))
  end
end

-- ─── continued handling (task 3.4a) ──────────────────────────────────────────

---@param session_id dapper.SessionId
---@param thread_id integer
---@param all_threads_continued boolean|nil
local function handle_continued(session_id, thread_id, all_threads_continued, raw_body)
  local entry = sessions[session_id]
  if not entry then return end

  if all_threads_continued then
    entry.stopped_threads = {}
  else
    entry.stopped_threads[thread_id] = nil
  end

  if entry.focused_thread_id == thread_id or all_threads_continued then
    -- Clear current frame; focus id stays (sticky).
    -- Retain last_frame_id_seen as the pre-continue baseline so the backup
    -- check in handle_stopped can detect frame changes on re-stop even when
    -- after.stackTrace does not fire.
    entry.frame_id = nil
  end

  -- When all threads continued, body.threadId is meaningless; emit nil so
  -- consumers can distinguish "one thread continued" from "all threads continued".
  dispatch(events.make(events.CONTINUED, {
    session_id = session_id,
    thread_id  = all_threads_continued and nil or thread_id,
    data       = raw_body,
  }))
  -- No backup frame_changed check needed after continued: entry.frame_id is nil
  -- (focused thread is no longer paused), so current_frame() returning nil is
  -- already correct.  The next stopped event will run the backup check.
end

-- ─── thread_exited handling (task 3.4b) ──────────────────────────────────────

---@param session_id dapper.SessionId
---@param thread_id integer
local function handle_thread_exited(session_id, thread_id)
  local entry = sessions[session_id]
  if not entry then return end

  entry.stopped_threads[thread_id] = nil

  if entry.focused_thread_id ~= thread_id then
    -- Non-focused thread death is silent.
    return
  end

  -- Focused thread died.
  local prev_focused = thread_id

  -- Find the lowest-numbered stopped thread to refocus (deterministic, D8).
  local next_thread = nil
  for tid in pairs(entry.stopped_threads) do
    if next_thread == nil or tid < next_thread then
      next_thread = tid
    end
  end

  entry.focused_thread_id = next_thread
  if next_thread == nil then
    entry.frame_id = nil
    entry.last_frame_id_seen = nil
  end

  dispatch(events.make(events.THREAD_CHANGED, {
    session_id         = session_id,
    thread_id          = next_thread,
    previous_thread_id = prev_focused,
  }))

  if next_thread ~= nil then
    -- Emit frame_changed for the new focused thread's frame (if known).
    local new_frame = entry.frame_id
    dispatch(events.make(events.FRAME_CHANGED, {
      session_id = session_id,
      thread_id  = next_thread,
      frame_id   = new_frame,
    }))
  end
end

-- ─── termination deduplication (task 3.1 / design D4) ───────────────────────

---Fire session_terminated after dedup window expires.
---@param session_id dapper.SessionId
local function fire_session_terminated(session_id)
  local entry = sessions[session_id]
  if not entry then return end

  local reason
  local has_exited     = entry.terminated_paths["exited"]
  local has_terminated = entry.terminated_paths["terminated"]
  if has_exited and has_terminated then
    reason = "exited+terminated"
  elseif has_exited then
    reason = "exited"
  else
    reason = "terminated"
  end

  local exit_code = entry.exit_code
  local text = exit_code and ("exited with code " .. tostring(exit_code)) or nil

  local was_focused = (session_id == focused_session_id)
  local prev_focused = focused_session_id

  -- Remove session entry before dispatch so pull accessors reflect terminated state.
  sessions[session_id] = nil
  -- termination_timer just fired (we are inside its callback) — it has already
  -- stopped itself, but close the handle defensively to release the libuv resource.
  cancel_timer(entry.termination_timer)
  entry.termination_timer = nil
  -- Any pending init_timeout_timer is now moot (session is gone) — cancel it
  -- so it does not fire later and observe a stale sid mapped to a different session.
  cancel_timer(entry.init_timeout_timer)
  entry.init_timeout_timer = nil

  if was_focused then
    focused_session_id = pick_next_focused_session()
  end

  dispatch(events.make(events.SESSION_TERMINATED, {
    session_id = session_id,
    reason     = reason,
    text       = text,
  }))

  -- Only fire focus_changed when focus actually moved to another live session.
  -- When the last session terminates, focus becomes nil — that is implied by
  -- session_terminated and does not warrant a separate focus_changed event.
  if was_focused and focused_session_id ~= nil then
    dispatch(events.make(events.FOCUS_CHANGED, {
      session_id          = focused_session_id,
      previous_session_id = prev_focused,
    }))
  end
end

---Schedule termination dispatch (D4 50 ms dedup window).
---@param session_id dapper.SessionId
---@param path string  "exited" | "terminated"
---@param exit_code integer|nil
local function schedule_termination(session_id, path, exit_code)
  local entry = sessions[session_id]
  if not entry then return end

  if entry.terminated_paths[path] then return end  -- already seen
  entry.terminated_paths[path] = true
  if exit_code then entry.exit_code = exit_code end

  if entry.termination_timer then
    -- Second event arrived inside window — fold in and let the pending timer fire.
    return
  end

  -- First termination signal: start 50 ms window.
  entry.termination_timer = vim.defer_fn(function()
    fire_session_terminated(session_id)
  end, 50)
end

-- ─── nvim-dap listener installation (task 3.1) ───────────────────────────────

local function install_listeners()
  local ok, dap = pcall(require, "dap")
  if not ok then
    vim.notify("[nvim-dapper] nvim-dap not found — session manager disabled", vim.log.levels.WARN)
    return
  end

  -- Ensure listener sub-tables exist.
  dap.listeners.after  = dap.listeners.after  or {}
  dap.listeners.before = dap.listeners.before or {}
  for _, tbl in ipairs({ "after", "before" }) do
    for _, ev in ipairs({
      "event_initialized", "event_stopped", "event_continued", "event_exited",
      "event_terminated", "event_thread", "event_output",
      "stackTrace", "disconnect", "attach",
    }) do
      dap.listeners[tbl][ev] = dap.listeners[tbl][ev] or {}
    end
  end

  -- ── before.launch / before.attach: track expected sessions (task 3.5 / 3.8) ──

  local function on_before_start(session, body, is_attach)
    local sid = get_session_id(session)
    if not sessions[sid] then
      sessions[sid] = new_entry(sid)
    end
    sessions[sid].is_attach = is_attach or false

    -- Init-timeout timer (D4 adapter_failed / init_timeout).
    local timeout_ms = ((vim.g.dap_initialize_timeout_sec or 4) + 0.5) * 1000
    sessions[sid].init_timeout_timer = vim.defer_fn(function()
      local entry = sessions[sid]
      if not entry or entry.initialized then return end
      dispatch(events.make(events.ADAPTER_FAILED, {
        session_id = sid,
        reason     = "init_timeout",
        text       = "Adapter did not send initialized event within timeout",
      }))
    end, timeout_ms)
  end

  dap.listeners.before.launch[LISTENER_KEY] = function(session, body)
    on_before_start(session, body, false)
  end

  dap.listeners.before.attach[LISTENER_KEY] = function(session, body)
    on_before_start(session, body, true)
  end

  -- ── after.event_initialized: emit session_started (task 3.1) ─────────────

  dap.listeners.after.event_initialized[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then
      sessions[sid] = new_entry(sid)
    end
    local entry = sessions[sid]

    if entry.initialized then return end  -- idempotent
    entry.initialized = true

    -- Cancel init-timeout timer (the `initialized` flag above also makes the
    -- callback a no-op as a defence-in-depth guard, but stop/close releases
    -- the libuv handle immediately).
    cancel_timer(entry.init_timeout_timer)
    entry.init_timeout_timer = nil

    -- Set focus if no session is currently focused.
    if focused_session_id == nil then
      focused_session_id = sid
    end

    dispatch(events.make(events.SESSION_STARTED, {
      session_id = sid,
    }))
  end

  -- ── after.event_stopped (task 3.1 + 3.4) ──────────────────────────────────

  dap.listeners.after.event_stopped[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    local thread_id = body and body.threadId
    local reason    = body and body.reason
    local frame_id  = session.current_frame and session.current_frame.id or nil

    -- Focus shift: if a different session emits stopped, it becomes focused.
    local prev_focused = focused_session_id
    if focused_session_id ~= sid then
      focused_session_id = sid
    end

    handle_stopped(sid, thread_id, frame_id, reason, body)

    -- Emit focus_changed after stopped (task 2.6 / spec "Focus shifts on stopped").
    if prev_focused ~= sid then
      dispatch(events.make(events.FOCUS_CHANGED, {
        session_id          = sid,
        previous_session_id = prev_focused,
      }))
    end
  end

  -- ── after.event_continued (task 3.1 + 3.4a) ───────────────────────────────

  dap.listeners.after.event_continued[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    local thread_id          = body and body.threadId
    local all_threads        = body and body.allThreadsContinued
    handle_continued(sid, thread_id, all_threads, body)
  end

  -- ── after.event_exited (task 3.1 + 3.5 early_exit) ───────────────────────

  dap.listeners.after.event_exited[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    local entry = sessions[sid]
    if not entry.initialized then
      -- Adapter exited before initialized → adapter_failed (D4 early_exit).
      cancel_timer(entry.init_timeout_timer)
      entry.init_timeout_timer = nil
      dispatch(events.make(events.ADAPTER_FAILED, {
        session_id = sid,
        reason     = "early_exit",
        text       = string.format(
          "Adapter exited before initialized (exit code: %s)",
          tostring(body and body.exitCode)
        ),
        data       = body,
      }))
      sessions[sid] = nil
      return
    end

    schedule_termination(sid, "exited", body and body.exitCode)
  end

  -- ── after.event_terminated (task 3.1) ────────────────────────────────────

  dap.listeners.after.event_terminated[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    schedule_termination(sid, "terminated", nil)
  end

  -- ── after.event_thread (task 3.1 / D8) ───────────────────────────────────

  dap.listeners.after.event_thread[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] or not body then return end

    local thread_id = body.threadId
    local reason    = body.reason

    if reason == "exited" then
      handle_thread_exited(sid, thread_id)
    end
    -- reason == "started" is informational; ignored per D8.
  end

  -- ── after.event_output (task 3.1) ────────────────────────────────────────

  dap.listeners.after.event_output[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not body or not sessions[sid] then return end

    dispatch(events.make(events.OUTPUT, {
      session_id = sid,
      reason     = body.category,
      text       = body.output,
      data       = body,
    }))
  end

  -- ── after.stackTrace: primary frame_changed hook (task 3.3 / D2) ─────────
  -- Verified hook: nvim-dap fires after.stackTrace after processing a
  -- stackTrace response, which updates session.current_frame.

  dap.listeners.after.stackTrace[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    local new_frame_id = session.current_frame and session.current_frame.id or nil
    maybe_emit_frame_changed(sid, new_frame_id)
  end

  -- ── after.disconnect (tasks 3.2 + 3.6 connection_closed_pre_init) ─────────

  dap.listeners.after.disconnect[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    local entry = sessions[sid]
    if not entry.initialized then
      -- Disconnected before init.  Event kind depends on session type:
      --   attach session → attach_failed (adapter we connected to went away)
      --   launch session → adapter_failed (adapter we spawned closed its end)
      -- Both share reason="connection_closed_pre_init".
      cancel_timer(entry.init_timeout_timer)
      entry.init_timeout_timer = nil
      local kind = entry.is_attach and events.ATTACH_FAILED or events.ADAPTER_FAILED
      dispatch(events.make(kind, {
        session_id = sid,
        reason     = "connection_closed_pre_init",
        text       = "Connection closed before initialized event",
        data       = body,
      }))
      sessions[sid] = nil
      return
    end

    -- Normal disconnect feeds into the termination dedupe path.
    schedule_termination(sid, "terminated", nil)
  end

  -- ── after.attach: attach_error_response (task 3.6) ───────────────────────

  dap.listeners.after.attach[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    if body and body.error then
      -- Mirror the disconnect-pre-init branch: cancel the init_timeout_timer
      -- so it cannot fire a spurious second adapter_failed event, then drop
      -- the entry before dispatch so pull accessors reflect the terminal state.
      local entry = sessions[sid]
      cancel_timer(entry.init_timeout_timer)
      entry.init_timeout_timer = nil
      sessions[sid] = nil
      dispatch(events.make(events.ATTACH_FAILED, {
        session_id = sid,
        reason     = "attach_error_response",
        text       = tostring(body.error.message or body.error),
        data       = body,
      }))
    end
  end
end

-- ─── Module initialisation ───────────────────────────────────────────────────

---Remove every nvim-dap listener installed by this module and clear state.
---Intended for plugin reload / explicit shutdown.  After teardown the manager
---is inert until install_listeners() is invoked again (which happens on
---require, so reloading the module reinstalls).
function M.teardown()
  local ok, dap = pcall(require, "dap")
  if ok and dap and dap.listeners then
    for _, side in ipairs({ "after", "before" }) do
      local side_tbl = dap.listeners[side]
      if type(side_tbl) == "table" then
        for _, ev_tbl in pairs(side_tbl) do
          if type(ev_tbl) == "table" and ev_tbl[LISTENER_KEY] ~= nil then
            ev_tbl[LISTENER_KEY] = nil
          end
        end
      end
    end
  end
  M._reset()
end

---Reset all internal state.  Used by the test harness between tests and by
---teardown().  Cancels pending timers so they cannot fire against a fresh
---session table after reload (which could happen with reused session ids).
function M._reset()
  for _, entry in pairs(sessions) do
    cancel_timer(entry.init_timeout_timer)
    cancel_timer(entry.termination_timer)
  end
  sessions = {}
  focused_session_id = nil
  subscribers = {}
  session_obj_to_id = {}
  next_session_seq = 0
end

---Expose sessions table for testing (read-only intent).
function M._sessions()
  return sessions
end

install_listeners()

return M
