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

---@type dapper.SessionStatus|nil
local last_status = nil

---@type dapper.SessionId|nil
local last_status_root_id = nil

-- Map from session-object reference → generated session_id string.
-- Allows listener callbacks (which receive the raw session table) to produce
-- a stable, human-readable session_id without requiring nvim-dap internals.
local session_obj_to_id = {}
local next_session_seq = 0

local LISTENER_KEY = "nvim-dapper-session-manager"

-- Forward declarations for breakpoint-state helpers defined later in this
-- file. `fire_session_terminated` (defined above the helpers) needs to
-- call them on session termination to re-sync from `dap.breakpoints` and
-- dispatch a final `breakpoint` event with `session_id = vim.NIL`.
local reseed_source_breakpoints
local reseed_function_breakpoints
local reseed_exception_filters
local dispatch_breakpoint
local find_session_obj

-- Forward declarations for add-stack-view §2 known-frame helpers. The
-- thread_changed and session_terminated dispatch sites (defined above
-- the helper bodies) need to clear the relevant sets before
-- dispatching.
local clear_known_frames_for_thread
local clear_all_known_frames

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
    local sid = tostring(session.id)
    session_obj_to_id[session] = sid
    return sid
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
    parent_session_id = nil,
    root_session_id = session_id,
    is_child_session = false,
    focused_thread_id = nil,
    frame_id         = nil,
    last_frame_id_seen = false,
    stopped_threads  = {},
    stopped_thread_frames = {},
    stopped_thread_frame_details = {},
    initialized      = false,
    terminated_paths = {},
    exit_code        = nil,
    termination_timer = nil,
    init_timeout_timer = nil,
    is_attach        = false,
    status           = {
      state = "idle",
      label = "IDLE",
    },
  }
end

---@param status dapper.SessionStatus|nil
---@return dapper.SessionStatus
local function copy_status(status)
  local source = status or { state = "idle", label = "IDLE" }
  local out = {}
  for k, v in pairs(source) do out[k] = v end
  return out
end

---@param record table
---@return table
local function copy_record(record)
  local out = {}
  for k, v in pairs(record) do out[k] = v end
  return out
end

---@param state "idle"|"running"|"paused"|"stopped"
---@return "IDLE"|"RUNNING"|"PAUSED"|"STOPPED"
local function label_for_state(state)
  if state == "running" then return "RUNNING" end
  if state == "paused" then return "PAUSED" end
  if state == "stopped" then return "STOPPED" end
  return "IDLE"
end

---@param value any
---@return string|nil
local function display_string(value)
  if value == nil or value == vim.NIL then return nil end
  local s = tostring(value)
  if s == "" then return nil end
  return s
end

---@param args table|nil
---@param is_attach boolean|nil
---@return dapper.SessionStatus
local function status_from_request(args, is_attach)
  args = type(args) == "table" and args or {}
  local body = type(args.arguments) == "table" and args.arguments
    or type(args.configuration) == "table" and args.configuration
    or args
  local status = {
    state = "running",
    label = "RUNNING",
    profile = display_string(body.name),
    request = display_string(body.request) or display_string(args.command) or (is_attach and "attach" or "launch"),
    target = display_string(body.program)
      or display_string(body.url)
      or display_string(body.cwd)
      or display_string(body.processName),
    pid = body.processId,
  }

  local host = display_string(body.host) or display_string(body.address)
  local port = display_string(body.port)
  if host and port then
    status.connection = host .. ":" .. port
  else
    status.connection = host
  end

  return status
end

---@param source table|nil
---@param line any
---@return string|nil
local function format_location(source, line)
  if source == nil or line == nil then return nil end
  local source_name = display_string(source.path) or display_string(source.name)
  local line_text = display_string(line)
  if not source_name or not line_text then return nil end
  local basename = source_name:match("([^/\\]+)$") or source_name
  return "@ " .. basename .. ":" .. line_text
end

---@param entry dapper.SessionEntry
---@param state "idle"|"running"|"paused"|"stopped"
local function set_entry_state(entry, state)
  entry.status.state = state
  entry.status.label = label_for_state(state)
end

---@param entry dapper.SessionEntry
---@param frame table|nil
local function update_status_location(entry, frame)
  entry.status.location = frame and format_location(frame.source, frame.line) or nil
end

---@param session_id dapper.SessionId
---@return table|nil
local function current_frame_for_session(session_id)
  local obj = find_session_obj(session_id)
  return obj and obj.current_frame or nil
end

---@param entry dapper.SessionEntry
---@param thread_id integer|nil
---@param frame_id integer|nil
---@param frame table|nil
local function remember_stopped_frame(entry, thread_id, frame_id, frame)
  if thread_id == nil then return end
  entry.stopped_thread_frames[thread_id] = frame_id
  entry.stopped_thread_frame_details[thread_id] = frame and copy_record(frame) or nil
end

---@param entry dapper.SessionEntry
---@param thread_id integer|nil
local function forget_stopped_frame(entry, thread_id)
  if thread_id == nil then return end
  entry.stopped_thread_frames[thread_id] = nil
  entry.stopped_thread_frame_details[thread_id] = nil
end

---@param session table|nil
---@param entry dapper.SessionEntry
local function update_entry_hierarchy(session, entry)
  if type(session) ~= "table" or type(session.parent) ~= "table" then
    entry.parent_session_id = nil
    entry.root_session_id = entry.session_id
    entry.is_child_session = false
    return
  end

  local parent_id = get_session_id(session.parent)
  local parent_entry = sessions[parent_id]
  entry.parent_session_id = parent_id
  entry.root_session_id = parent_entry and parent_entry.root_session_id or parent_id
  entry.is_child_session = true
end

---@param entry dapper.SessionEntry
---@return dapper.SessionStatus
local function status_for_entry(entry)
  local out = copy_status(entry.status)
  local root_entry = entry.root_session_id and sessions[entry.root_session_id] or nil
  if root_entry and root_entry ~= entry then
    local root_status = root_entry.status
    out.profile = root_status.profile
    out.request = root_status.request
    out.target = root_status.target
    out.connection = root_status.connection
    out.pid = root_status.pid
  end
  return out
end

---@param excluding_session_id dapper.SessionId|nil
---@return boolean
local function has_live_top_level_session(excluding_session_id)
  for sid, entry in pairs(sessions) do
    if sid ~= excluding_session_id and not entry.is_child_session then
      return true
    end
  end
  return false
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

---@return dapper.SessionStatus
function M.current_status()
  if focused_session_id then
    local entry = sessions[focused_session_id]
    if entry then
      if last_status and last_status_root_id
         and entry.root_session_id == last_status_root_id
         and not has_live_top_level_session(nil) then
        return copy_status(last_status)
      end
      return status_for_entry(entry)
    end
  end
  if last_status then return copy_status(last_status) end
  return copy_status(nil)
end

-- ─── Subscribe / unsubscribe (task 2.3) ─────────────────────────────────────

---Register a handler under subscriber_id.  Multiple handlers under the same
---subscriber_id are invoked FIFO. Cross-subscriber ordering is unspecified;
---unsubscribe removes every handler under the id atomically.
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
  if entry.last_frame_id_seen == false then return end  -- initial-pause exception
  if new_frame_id == entry.last_frame_id_seen then return end
  entry.frame_id = new_frame_id
  entry.last_frame_id_seen = new_frame_id
  update_status_location(entry, find_session_obj(session_id) and find_session_obj(session_id).current_frame or nil)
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

  if thread_id == nil then
    set_entry_state(entry, "paused")
    entry.status.reason = reason
    dispatch(events.make(events.STOPPED, {
      session_id = session_id,
      thread_id  = nil,
      frame_id   = nil,
      reason     = reason,
      data       = raw_body,
    }))
    return
  end

  local frame = current_frame_for_session(session_id)
  entry.stopped_threads[thread_id] = true
  remember_stopped_frame(entry, thread_id, frame_id, frame)
  set_entry_state(entry, "paused")
  entry.status.reason = reason
  update_status_location(entry, frame)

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
    -- add-stack-view §2.5: clear the previous thread's known-frame set
    -- before dispatching so a `focus_frame` validation inside the
    -- thread_changed handler cannot satisfy against the wrong thread.
    clear_known_frames_for_thread(session_id, prev_focused)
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
    entry.stopped_thread_frames = {}
    entry.stopped_thread_frame_details = {}
  elseif thread_id ~= nil then
    entry.stopped_threads[thread_id] = nil
    forget_stopped_frame(entry, thread_id)
  end

  if entry.focused_thread_id == thread_id or all_threads_continued then
    -- Clear current frame; focus id stays (sticky).
    -- Retain last_frame_id_seen as the pre-continue baseline so the backup
    -- check in handle_stopped can detect frame changes on re-stop even when
    -- after.stackTrace does not fire.
    entry.frame_id = nil
  end
  set_entry_state(entry, "running")
  entry.status.location = nil
  entry.status.reason = nil

  -- When all threads continued, body.threadId is meaningless; emit nil so
  -- consumers can distinguish "one thread continued" from "all threads continued".
  local continued_thread_id = thread_id
  if all_threads_continued then continued_thread_id = nil end
  dispatch(events.make(events.CONTINUED, {
    session_id = session_id,
    thread_id  = continued_thread_id,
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
  forget_stopped_frame(entry, thread_id)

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
    set_entry_state(entry, "running")
    entry.status.location = nil
    entry.status.reason = nil
  else
    entry.frame_id = entry.stopped_thread_frames[next_thread]
    entry.last_frame_id_seen = entry.frame_id
    set_entry_state(entry, "paused")
    update_status_location(entry, entry.stopped_thread_frame_details[next_thread])
  end

  -- add-stack-view §2.5: clear the previous thread's known-frame set.
  clear_known_frames_for_thread(session_id, prev_focused)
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
  local root_terminated = not entry.is_child_session
  local no_other_top_level = root_terminated and not has_live_top_level_session(session_id)
  if was_focused or no_other_top_level then
    local stopped = copy_status(entry.status)
    stopped.state = "stopped"
    stopped.label = "STOPPED"
    stopped.location = nil
    stopped.reason = reason
    last_status = stopped
    last_status_root_id = entry.root_session_id or session_id
  end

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

  -- add-stack-view §2.5: clear every per-thread known-frame set for
  -- the terminating session before dispatching so handlers inside the
  -- dispatch can rely on that session's clean slate without disturbing
  -- other live sessions.
  clear_all_known_frames(session_id)

  dispatch(events.make(events.SESSION_TERMINATED, {
    session_id = session_id,
    reason     = reason,
    text       = text,
  }))

  -- add-breakpoints-view §2.5 / D8: re-sync breakpoint state from the
  -- canonical `dap.breakpoints` accessor (which survives session
  -- termination), then dispatch a `breakpoint` event whose `session_id`
  -- is `vim.NIL` if no session remains focused.
  reseed_source_breakpoints()
  reseed_function_breakpoints()
  -- Pass the new focused session explicitly so we read from the correct
  -- session's capabilities, not from whatever dap.session() happens to return
  -- (which may still be the just-terminated session in multi-session setups).
  reseed_exception_filters(find_session_obj(focused_session_id))
  dispatch_breakpoint()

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

---Complete termination immediately for request paths where nvim-dap closes the
---session after the response and no adapter event is guaranteed to follow.
---@param session_id dapper.SessionId
---@param path string  "exited" | "terminated"
---@param exit_code integer|nil
local function complete_termination_now(session_id, path, exit_code)
  local entry = sessions[session_id]
  if not entry then return end

  entry.terminated_paths[path] = true
  if exit_code then entry.exit_code = exit_code end

  cancel_timer(entry.termination_timer)
  entry.termination_timer = nil
  fire_session_terminated(session_id)
end

---@param session table|nil
---@param session_id dapper.SessionId
local function attach_close_hook(session, session_id)
  if type(session) ~= "table" or type(session.on_close) ~= "table" then return end
  if session.on_close[LISTENER_KEY] ~= nil then return end

  session.on_close[LISTENER_KEY] = function(closed_session)
    local sid = session_id
    if type(closed_session) == "table" then
      sid = get_session_id(closed_session)
    end
    local function finish_closed_session()
      local entry = sessions[sid]
      if not entry or not entry.initialized then return end
      schedule_termination(sid, "terminated", nil)
    end
    if vim.in_fast_event and vim.in_fast_event() then
      vim.schedule(finish_closed_session)
    else
      finish_closed_session()
    end
  end
end

-- ─── Per-thread known-frame tracking (add-stack-view §2) ───────────────────
--
-- The manager observes `after.stackTrace` responses (under the same
-- LISTENER_KEY used for breakpoint observation) and projects the returned
-- frame ids into a per-thread `known_frames` set. This set is the sole
-- source of truth used by `focus_frame(frame_id)` validation. The
-- listener dispatches no event and issues no DAP request; it is pure
-- observation.
--
-- The set is keyed by session_id and thread_id (DAP `threadId` from the
-- `stackTrace` request args), with values `{ [frame_id] = true, ... }`.
-- A paged response accumulates frame ids into the existing set so a later
-- `focus_frame` against any previously-fetched frame still validates;
-- the set is cleared per-thread on `thread_changed` (away from that
-- thread) and per-session on `session_terminated`.

---@type table<dapper.SessionId, table<integer, table<integer, boolean>>>
local known_frames = {}

clear_known_frames_for_thread = function(session_id, thread_id)
  if thread_id == nil then return end
  local by_thread = known_frames[session_id]
  if not by_thread then return end
  by_thread[thread_id] = nil
  if next(by_thread) == nil then known_frames[session_id] = nil end
end

clear_all_known_frames = function(session_id)
  if session_id == nil then
    known_frames = {}
    return
  end
  known_frames[session_id] = nil
end

-- ─── focus_frame mutator (add-stack-view §2) ───────────────────────────────

---Validate `frame_id` against the known-frame set for the currently
---focused thread, then update focused-frame state and dispatch exactly
---one `frame_changed` event. Raises a clear error on invalid input;
---returns silently if the frame is already focused. Never issues a DAP
---request, creates a buffer, or calls `nvim_create_namespace`.
---@param frame_id integer
function M.focus_frame(frame_id)
  if frame_id == nil then
    error("[nvim-dapper.session.manager] focus_frame: frame_id is required", 2)
  end
  if type(frame_id) ~= "number" then
    error(string.format(
      "[nvim-dapper.session.manager] focus_frame: frame_id must be a number (got %s)",
      type(frame_id)
    ), 2)
  end
  local sid = focused_session_id
  if sid == nil then
    error("[nvim-dapper.session.manager] focus_frame: no focused session", 2)
  end
  local entry = sessions[sid]
  if entry == nil then
    error("[nvim-dapper.session.manager] focus_frame: focused session not found", 2)
  end
  local thread_id = entry.focused_thread_id
  if thread_id == nil then
    error("[nvim-dapper.session.manager] focus_frame: no focused thread", 2)
  end
  if entry.frame_id == frame_id then
    return  -- no-op per spec
  end
  local known = known_frames[sid] and known_frames[sid][thread_id] or nil
  if known == nil or not known[frame_id] then
    error(string.format(
      "[nvim-dapper.session.manager] focus_frame: frame_id %s is not a known frame for the focused session %s thread %s",
      tostring(frame_id), tostring(sid), tostring(thread_id)
    ), 2)
  end
  -- Update state BEFORE dispatching, per "Push and pull are synchronised".
  entry.frame_id = frame_id
  entry.last_frame_id_seen = frame_id
  dispatch(events.make(events.FRAME_CHANGED, {
    session_id = sid,
    thread_id  = thread_id,
    frame_id   = frame_id,
  }))
end

-- ─── Breakpoint state tracking (add-breakpoints-view §2) ───────────────────
--
-- The manager OBSERVES `dap.listeners` for `event_breakpoint` and the
-- responses of `setBreakpoints` / `setFunctionBreakpoints` /
-- `setExceptionBreakpoints`, projects them into the three breakpoint state
-- tables below, and dispatches `breakpoint` events carrying a `session_id`
-- (the focused session, or `vim.NIL` when no session is focused).
--
-- The manager does NOT issue any DAP request for breakpoint tracking —
-- accessors are pull-only and the listeners are observational.

---@type table<string, table[]>   source_path -> array of source-breakpoint records
local bp_by_path = {}

---@type table[]                  function breakpoints
local fn_bps = {}

---@type table<string, table>     filter_id -> exception filter record
local exception_filters = {}

---@type table<string, boolean>   filter_id -> enabled (from last setExceptionBreakpoints request)
local enabled_exception_filters = {}

---@type table<string, string>    filter_id -> condition (from last setExceptionBreakpoints request)
local exception_filter_conditions = {}

---Return the focused session_id, or `vim.NIL` when no session is focused.
local function breakpoint_session_id()
  if focused_session_id ~= nil then return focused_session_id end
  return vim.NIL
end

---Project a `dap.breakpoints.get()` table into our internal shape.
---`dap.breakpoints.get()` returns `{ [bufnr] = { { line, condition?, ... }, ... } }`.
---Tests stub this; in production it reads the canonical nvim-dap accessor.
local function dap_breakpoints_module()
  local ok, mod = pcall(require, "dap.breakpoints")
  if not ok then return nil end
  return mod
end

local function read_dap_breakpoints()
  local mod = dap_breakpoints_module()
  if not mod or type(mod.get) ~= "function" then return {} end
  local ok, tbl = pcall(mod.get)
  if not ok or type(tbl) ~= "table" then return {} end
  return tbl
end

local function bufnr_to_path(bufnr)
  if type(bufnr) ~= "number" then return nil end
  if not vim or not vim.api then return nil end
  local ok, name = pcall(vim.api.nvim_buf_get_name, bufnr)
  if not ok or name == nil or name == "" then return nil end
  return name
end

---Re-seed `bp_by_path` from `require("dap.breakpoints").get()`. Used at
---session_started, session_terminated, and on demand via the public
---`sync_breakpoints()` accessor (for out-of-session keymap-driven
---mutations that we cannot observe via listeners).
reseed_source_breakpoints = function()
  bp_by_path = {}
  local by_buf = read_dap_breakpoints()
  for bufnr, bps in pairs(by_buf) do
    local path = bufnr_to_path(bufnr)
    if path ~= nil and type(bps) == "table" then
      local arr = {}
      for _, bp in ipairs(bps) do
        if type(bp) == "table" then
          arr[#arr + 1] = {
            id            = bp.id,
            source_path   = path,
            line          = bp.line,
            column        = bp.column,
            condition     = bp.condition,
            hit_condition = bp.hitCondition or bp.hit_condition,
            log_message   = bp.logMessage or bp.log_message,
            enabled       = (bp.enabled == nil) and true or bp.enabled,
            verified      = bp.verified,
            message       = bp.message,
          }
        end
      end
      if #arr > 0 then bp_by_path[path] = arr end
    end
  end
end

---Re-seed `fn_bps` from the dap.breakpoints function-breakpoint accessor.
reseed_function_breakpoints = function()
  fn_bps = {}
  local mod = dap_breakpoints_module()
  if not mod then return end
  -- Try a few possible accessor names; nvim-dap exposes them under
  -- different names across versions.
  local candidates = {
    "get_function_breakpoints",
    "function_breakpoints",
  }
  for _, name in ipairs(candidates) do
    if type(mod[name]) == "function" then
      local ok, list = pcall(mod[name])
      if ok and type(list) == "table" then
        for _, bp in ipairs(list) do
          fn_bps[#fn_bps + 1] = {
            id            = bp.id,
            name          = bp.name,
            condition     = bp.condition,
            hit_condition = bp.hitCondition or bp.hit_condition,
            enabled       = (bp.enabled == nil) and true or bp.enabled,
            verified      = bp.verified,
            message       = bp.message,
          }
        end
        return
      end
    end
  end
  vim.notify(
    "[nvim-dapper.session] could not read function breakpoints: no known"
    .. " accessor found on dap.breakpoints (tried "
    .. table.concat(candidates, ", ") .. ")",
    vim.log.levels.WARN
  )
end

---Return the DAP session object for `session_id`, or nil.
---Used to pass an explicit session to reseed_exception_filters so that it
---reads capabilities from the correct session rather than dap.session() which
---may return a stale object (e.g. the just-terminated session in multi-session).
find_session_obj = function(session_id)
  if session_id == nil then return nil end
  for obj, id in pairs(session_obj_to_id) do
    if id == session_id then return obj end
  end
  return nil
end

---Re-seed `exception_filters` from `session.capabilities` and our tracked
---enabled-set.
---@param explicit_session table|nil  when provided, read capabilities from this
---  session object rather than calling dap.session(). Pass the new focused
---  session at termination time to avoid reading a stale session object.
reseed_exception_filters = function(explicit_session)
  exception_filters = {}
  local sess = explicit_session
  if sess == nil then
    local fok, dap = pcall(require, "dap")
    if not fok or not dap or type(dap.session) ~= "function" then return end
    local sok, s = pcall(dap.session)
    if not sok then return end
    sess = s
  end
  if not sess or not sess.capabilities then return end
  local caps = sess.capabilities.exceptionBreakpointFilters
  if type(caps) ~= "table" then return end
  for _, f in ipairs(caps) do
    if type(f) == "table" and f.filter then
      local enabled = enabled_exception_filters[f.filter] == true
      exception_filters[f.filter] = {
        filter_id          = f.filter,
        label              = f.label or f.filter,
        enabled            = enabled,
        supports_condition = f.supportsCondition == true,
        condition          = exception_filter_conditions[f.filter],
      }
    end
  end
end

---Project the `setBreakpoints` response body for source path `path`
---into `bp_by_path[path]`. Preserves the request's order.
local function project_set_breakpoints_response(path, request_args, response_body)
  if path == nil then return end
  local response_bps = response_body and response_body.breakpoints or {}
  local request_bps  = request_args and request_args.breakpoints or {}
  local out = {}
  for i, rbp in ipairs(request_bps) do
    local server_bp = response_bps[i] or {}
    out[#out + 1] = {
      id            = server_bp.id,
      source_path   = path,
      line          = server_bp.line or rbp.line,
      column        = server_bp.column or rbp.column,
      condition     = rbp.condition,
      hit_condition = rbp.hitCondition or rbp.hit_condition,
      log_message   = rbp.logMessage or rbp.log_message,
      enabled       = true,
      verified      = server_bp.verified,
      message       = server_bp.message,
    }
  end
  -- Merge back disabled breakpoints. When toggle-disabled excludes a bp from
  -- the request, it vanishes from request_args but still exists in
  -- dap.breakpoints.get() with enabled=false. Without this merge,
  -- show_disabled=true would lose them after the first toggle.
  local by_buf = read_dap_breakpoints()
  for bufnr, bps in pairs(by_buf) do
    if bufnr_to_path(bufnr) == path then
      for _, bp in ipairs(bps) do
        if bp.enabled == false then
          out[#out + 1] = {
            id            = bp.id,
            source_path   = path,
            line          = bp.line,
            column        = bp.column,
            condition     = bp.condition,
            hit_condition = bp.hitCondition or bp.hit_condition,
            log_message   = bp.logMessage or bp.log_message,
            enabled       = false,
            verified      = bp.verified,
            message       = bp.message,
          }
        end
      end
      break
    end
  end
  if #out == 0 then
    bp_by_path[path] = nil
  else
    bp_by_path[path] = out
  end
end

local function project_set_function_breakpoints_response(request_args, response_body)
  local response_bps = response_body and response_body.breakpoints or {}
  local request_bps  = request_args and request_args.breakpoints or {}
  local out = {}
  for i, rbp in ipairs(request_bps) do
    local server_bp = response_bps[i] or {}
    out[#out + 1] = {
      id            = server_bp.id,
      name          = rbp.name,
      condition     = rbp.condition,
      hit_condition = rbp.hitCondition or rbp.hit_condition,
      enabled       = true,
      verified      = server_bp.verified,
      message       = server_bp.message,
    }
  end
  fn_bps = out
end

local function project_set_exception_breakpoints_request(request_args)
  -- The server's response carries no per-filter info; the request itself
  -- is the source of truth for the new enabled set.
  enabled_exception_filters = {}
  exception_filter_conditions = {}
  local filters = request_args and request_args.filters or {}
  for _, fid in ipairs(filters) do
    enabled_exception_filters[fid] = true
  end
  local options = request_args and request_args.filterOptions or {}
  for _, opt in ipairs(options) do
    if opt.filterId then
      enabled_exception_filters[opt.filterId] = true
      if type(opt.condition) == "string" then
        exception_filter_conditions[opt.filterId] = opt.condition
      end
    end
  end
  local exception_options = request_args and request_args.exceptionOptions or {}
  for _, opt in ipairs(exception_options) do
    local path = type(opt) == "table" and opt.path or nil
    if type(path) == "table" then
      for _, segment in ipairs(path) do
        local names = type(segment) == "table" and segment.names or nil
        if type(names) == "table" then
          for _, name in ipairs(names) do
            enabled_exception_filters[name] = true
            if type(opt.condition) == "string" then
              exception_filter_conditions[name] = opt.condition
            end
          end
        end
      end
    end
  end
end

dispatch_breakpoint = function()
  dispatch(events.make(events.BREAKPOINT, {
    session_id = breakpoint_session_id(),
  }))
end

---Project a single `event_breakpoint` payload into our state. The DAP
---spec says the payload is `{ reason, breakpoint }` where `reason` is
---one of "changed" | "new" | "removed". The breakpoint has an id and
---optionally a source.
local function apply_event_breakpoint(body)
  if type(body) ~= "table" then return end
  local bp = body.breakpoint
  if type(bp) ~= "table" then return end
  local reason = body.reason
  local source_path = bp.source and bp.source.path or nil
  if source_path == nil then
    -- function-breakpoint or filter — re-seed both from canonical accessors.
    reseed_function_breakpoints()
    return
  end
  local list = bp_by_path[source_path]
  if reason == "removed" then
    if list == nil then return end
    local kept = {}
    for _, e in ipairs(list) do
      if e.id ~= bp.id then kept[#kept + 1] = e end
    end
    if #kept > 0 then bp_by_path[source_path] = kept
    else bp_by_path[source_path] = nil end
    return
  end
  -- "new" or "changed": find by id and patch, or append.
  if list == nil then list = {}; bp_by_path[source_path] = list end
  local found = false
  for i, e in ipairs(list) do
    if e.id == bp.id then
      list[i].line     = bp.line     or e.line
      list[i].column   = bp.column   or e.column
      list[i].verified = bp.verified
      list[i].message  = bp.message
      found = true
      break
    end
  end
  if not found and bp.line ~= nil then
    -- Fallback: some adapters assign a different id in event_breakpoint than
    -- in the setBreakpoints response. Match by line to avoid appending a
    -- duplicate row for the same logical breakpoint.
    for i, e in ipairs(list) do
      if e.line == bp.line then
        list[i].id       = bp.id or e.id
        list[i].verified = bp.verified
        list[i].message  = bp.message
        found = true
        break
      end
    end
  end
  if not found then
    list[#list + 1] = {
      id          = bp.id,
      source_path = source_path,
      line        = bp.line,
      column      = bp.column,
      enabled     = true,
      verified    = bp.verified,
      message     = bp.message,
    }
  end
end

-- Public accessor surface (add-breakpoints-view §2.3 / capability spec)

---@return table[]
function M.current_breakpoints()
  local out = {}
  for _, list in pairs(bp_by_path) do
    for _, bp in ipairs(list) do out[#out + 1] = copy_record(bp) end
  end
  return out
end

---@return table[]
function M.current_function_breakpoints()
  local out = {}
  for _, bp in ipairs(fn_bps) do out[#out + 1] = copy_record(bp) end
  return out
end

---@return table[]
function M.current_exception_filters()
  local out = {}
  for _, f in pairs(exception_filters) do out[#out + 1] = copy_record(f) end
  table.sort(out, function(a, b)
    return tostring(a.filter_id) < tostring(b.filter_id)
  end)
  return out
end

---Re-read `require("dap.breakpoints").get()` and dispatch a `breakpoint`
---event. Used by the breakpoints-view at panel mount when no session is
---active (so out-of-session keymap-driven mutations become observable).
function M.sync_breakpoints()
  reseed_source_breakpoints()
  reseed_function_breakpoints()
  reseed_exception_filters()
  dispatch_breakpoint()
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
      "stackTrace", "disconnect", "terminate", "attach",
      "event_breakpoint",
      "setBreakpoints", "setFunctionBreakpoints", "setExceptionBreakpoints",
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
    attach_close_hook(session, sid)
    update_entry_hierarchy(session, sessions[sid])
    sessions[sid].is_attach = is_attach or false
    sessions[sid].status = status_from_request(body or session.config, is_attach)
    sessions[sid].status.state = "running"
    sessions[sid].status.label = "RUNNING"
    if not sessions[sid].is_child_session then
      last_status = nil
      last_status_root_id = nil
    end

    -- Init-timeout timer (D4 adapter_failed / init_timeout).
    local timeout_ms = ((vim.g.dap_initialize_timeout_sec or 4) + 0.5) * 1000
    sessions[sid].init_timeout_timer = vim.defer_fn(function()
      local entry = sessions[sid]
      if not entry or entry.initialized then return end
      local stopped = copy_status(entry.status)
      stopped.state = "stopped"
      stopped.label = "STOPPED"
      stopped.reason = "init_timeout"
      last_status = stopped
      dispatch(events.make(events.ADAPTER_FAILED, {
        session_id = sid,
        reason     = "init_timeout",
        text       = "Adapter did not send initialized event within timeout",
      }))
    end, timeout_ms)
  end

  dap.listeners.before.launch[LISTENER_KEY] = function(session, _err, _body, request_args)
    on_before_start(session, request_args, false)
  end

  dap.listeners.before.attach[LISTENER_KEY] = function(session, _err, _body, request_args)
    on_before_start(session, request_args, true)
  end

  -- ── after.event_initialized: emit session_started (task 3.1) ─────────────

  dap.listeners.after.event_initialized[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then
      sessions[sid] = new_entry(sid)
    end
    local entry = sessions[sid]
    attach_close_hook(session, sid)
    update_entry_hierarchy(session, entry)

    if entry.initialized then return end  -- idempotent
    entry.initialized = true
    if session.config and not entry.status.profile and not entry.status.target
       and not entry.status.connection and entry.status.pid == nil then
      entry.status = status_from_request(session.config, entry.is_attach)
    end
    set_entry_state(entry, "running")
    entry.status.location = nil
    entry.status.reason = nil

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

    -- add-breakpoints-view §2.4 / D8: seed breakpoint state from the
    -- canonical `dap.breakpoints` accessor synchronously, then dispatch a
    -- `breakpoint` event so the panel re-renders any already-armed list.
    -- The accessors `current_*` return the seeded state on the same
    -- event-loop tick (the "Push and pull are synchronised" invariant).
    reseed_source_breakpoints()
    reseed_function_breakpoints()
    reseed_exception_filters(session)
    dispatch_breakpoint()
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
    local all_threads        = not (body and body.allThreadsContinued == false)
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
      local stopped = copy_status(entry.status)
      stopped.state = "stopped"
      stopped.label = "STOPPED"
      stopped.reason = "early_exit"
      last_status = stopped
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

  -- ── after.terminate (DAP request response used by dap.terminate()) ────────

  dap.listeners.after.terminate[LISTENER_KEY] = function(session, err, _body, _request_args)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    if err ~= nil then
      vim.notify(
        "[nvim-dapper.session] terminate failed: " .. tostring(err.message or err),
        vim.log.levels.WARN
      )
    end

    complete_termination_now(sid, "terminated", nil)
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
      source     = body.source,
      line       = body.line,
      column     = body.column,
    }))
  end

  -- ── after.stackTrace: primary frame_changed hook (task 3.3 / D2) ─────────
  -- Verified hook: nvim-dap fires after.stackTrace after processing a
  -- stackTrace response, which updates session.current_frame.

  dap.listeners.after.stackTrace[LISTENER_KEY] = function(session, err, body, request_args)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    if err ~= nil then
      vim.notify(
        "[nvim-dapper.session] stackTrace failed: " .. tostring(err.message or err),
        vim.log.levels.WARN
      )
      return
    end

    local new_frame_id = session.current_frame and session.current_frame.id or nil
    maybe_emit_frame_changed(sid, new_frame_id)

    -- add-stack-view §2.1: project the response into the per-thread
    -- known-frame set. The threadId is on the request args (the
    -- response body itself does not carry it). Accumulate paged
    -- responses into the existing set so a subsequent `focus_frame`
    -- against any previously-rendered frame still validates.
    local thread_id = request_args and request_args.threadId
    if thread_id == nil then return end
    local frames = (body and body.stackFrames) or {}
    local start_frame = request_args and request_args.startFrame or 0
    local set
    if start_frame == 0 then
      -- Fresh page-zero response replaces any prior set for this thread
      -- (a new request sequence starts here). Accumulation across pages
      -- is the responsibility of the *paged* response branch (below).
      set = {}
    else
      set = (known_frames[sid] and known_frames[sid][thread_id]) or {}
    end
    for _, f in ipairs(frames) do
      if type(f) == "table" and f.id ~= nil then set[f.id] = true end
    end
    known_frames[sid] = known_frames[sid] or {}
    known_frames[sid][thread_id] = set
  end

  -- ── after.disconnect (tasks 3.2 + 3.6 connection_closed_pre_init) ─────────

  dap.listeners.after.disconnect[LISTENER_KEY] = function(session, err, body, _request_args)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    if err ~= nil then
      vim.notify(
        "[nvim-dapper.session] disconnect failed: " .. tostring(err.message or err),
        vim.log.levels.WARN
      )
      -- The remote session is gone whether or not the ack succeeded; route
      -- removal through the normal termination pipeline rather than the
      -- pre-init or schedule_termination branches below.
      schedule_termination(sid, "terminated", nil)
      return
    end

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
      local stopped = copy_status(entry.status)
      stopped.state = "stopped"
      stopped.label = "STOPPED"
      stopped.reason = "connection_closed_pre_init"
      last_status = stopped
      sessions[sid] = nil
      return
    end

    -- Normal disconnect feeds into the termination dedupe path.
    schedule_termination(sid, "terminated", nil)
  end

  -- ── after.event_breakpoint (add-breakpoints-view §2.2 / §2.5) ─────────────

  dap.listeners.after.event_breakpoint[LISTENER_KEY] = function(session, body)
    local sid = get_session_id(session)
    if not sessions[sid] then return end
    apply_event_breakpoint(body)
    dispatch_breakpoint()
  end

  -- ── after.setBreakpoints (add-breakpoints-view §2.2 / §2.5) ───────────────

  dap.listeners.after.setBreakpoints[LISTENER_KEY] = function(session, err, body, request_args)
    local sid = get_session_id(session)
    if not sessions[sid] then return end
    if err ~= nil then
      vim.notify(
        "[nvim-dapper.session] setBreakpoints failed: " .. tostring(err.message or err),
        vim.log.levels.WARN
      )
      return
    end
    local path = request_args and request_args.source and request_args.source.path or nil
    if path == nil and body and body.source and body.source.path then
      path = body.source.path
    end
    if path ~= nil then
      project_set_breakpoints_response(path, request_args, body)
    end
    dispatch_breakpoint()
  end

  -- ── after.setFunctionBreakpoints ──────────────────────────────────────────

  dap.listeners.after.setFunctionBreakpoints[LISTENER_KEY] = function(session, err, body, request_args)
    local sid = get_session_id(session)
    if not sessions[sid] then return end
    if err ~= nil then
      vim.notify(
        "[nvim-dapper.session] setFunctionBreakpoints failed: " .. tostring(err.message or err),
        vim.log.levels.WARN
      )
      return
    end
    project_set_function_breakpoints_response(request_args, body)
    dispatch_breakpoint()
  end

  -- ── after.setExceptionBreakpoints ─────────────────────────────────────────

  dap.listeners.after.setExceptionBreakpoints[LISTENER_KEY] = function(session, err, _body, request_args)
    local sid = get_session_id(session)
    if not sessions[sid] then return end
    if err ~= nil then
      vim.notify(
        "[nvim-dapper.session] setExceptionBreakpoints failed: " .. tostring(err.message or err),
        vim.log.levels.WARN
      )
      return
    end
    project_set_exception_breakpoints_request(request_args)
    reseed_exception_filters(session)
    dispatch_breakpoint()
  end

  -- ── after.attach: attach_error_response (task 3.6) ───────────────────────

  dap.listeners.after.attach[LISTENER_KEY] = function(session, err, _body, _request_args)
    local sid = get_session_id(session)
    if not sessions[sid] then return end

    if err ~= nil then
      vim.notify(
        "[nvim-dapper.session] attach failed: " .. tostring(err.message or err),
        vim.log.levels.WARN
      )
      return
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

---Install or remove a raw nvim-dap on_session listener.
---This keeps direct `dap.listeners` mutation inside the session boundary while
---still allowing integration modules to observe active session changes.
---@param key string
---@param handler fun(old_session: table|nil, new_session: table|nil)|nil
---@return boolean
function M.set_dap_on_session_listener(key, handler)
  if type(key) ~= "string" or key == "" then
    error("[nvim-dapper.session.manager] set_dap_on_session_listener: key must be a non-empty string", 2)
  end
  local ok, dap = pcall(require, "dap")
  if not ok or type(dap) ~= "table" then return false end
  dap.listeners = dap.listeners or {}
  dap.listeners.on_session = dap.listeners.on_session or {}
  dap.listeners.on_session[key] = handler
  return true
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
  last_status = nil
  last_status_root_id = nil
  subscribers = {}
  session_obj_to_id = {}
  next_session_seq = 0
  -- Breakpoint state (add-breakpoints-view §2).
  bp_by_path = {}
  fn_bps = {}
  exception_filters = {}
  enabled_exception_filters = {}
  exception_filter_conditions = {}
  -- Stack-view §2 known-frame sets.
  known_frames = {}
end

---PRIVATE. Test-only.
function M._known_frames_for(thread_id, session_id)
  local sid = session_id or focused_session_id
  return sid and known_frames[sid] and known_frames[sid][thread_id] or nil
end

---Expose sessions table for testing (read-only intent).
function M._sessions()
  return sessions
end

install_listeners()

return M
