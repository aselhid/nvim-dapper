-- Mock nvim-dap adapter harness (D6 layer 1).
--
-- Constructs Session-shaped tables in memory and drives their listener tables
-- synthetically, so unit tests run without spawning Node or nvim-dap.
--
-- Usage:
--   local H = require("tests.session.mock_adapter")
--   H.setup()         -- installs mock dap global and loads the manager
--   H.start_session("s1")
--   H.init_session("s1")
--   H.stop_at("s1", 10, 1)   -- session s1, thread 10, frame 1
--   local evs = H.recorded_events()
--   H.reset()

local M = {}

-- ─── Stub dap global ─────────────────────────────────────────────────────────

local mock_dap = nil

local function make_mock_dap()
  local d = {
    listeners = {
      before = {},
      after  = {},
    },
  }
  function d.session()
    return d._active_session
  end
  for _, side in ipairs({ "before", "after" }) do
    for _, ev in ipairs({
      "event_initialized", "event_stopped", "event_continued", "event_exited",
      "event_terminated", "event_thread", "event_output",
      "stackTrace", "disconnect", "terminate", "attach", "launch",
      "event_breakpoint",
      "setBreakpoints", "setFunctionBreakpoints", "setExceptionBreakpoints",
    }) do
      d.listeners[side][ev] = {}
    end
  end
  return d
end

-- ─── Session-shaped table constructor ────────────────────────────────────────

-- Per-session state the harness tracks for coherent per-thread stopped maps.
local session_objects = {}   -- id -> session-shaped table
local session_thread_frames = {}  -- id -> { [thread_id] = frame_id }

local function make_session(id)
  return {
    id            = id,
    current_frame = nil,
    stopped_thread_id = nil,
    threads       = {},   -- [thread_id] -> { id, stopped }
    children      = {},
    parent        = nil,
    on_close      = {},
    closed        = false,
    -- Test helper: record DAP requests issued by the manager (should be zero).
    _requests     = {},
    _exception_calls = {},
    request = function(self, command, args, cb)
      table.insert(self._requests, { command = command, args = args })
      if cb then cb(nil, {}) end
    end,
    set_exception_breakpoints = function(self, filters, exception_options, cb)
      table.insert(self._exception_calls, {
        filters = filters,
        exceptionOptions = exception_options,
      })
      if cb then cb(nil, {}) end
    end,
  }
end

-- ─── Event recorder ──────────────────────────────────────────────────────────

local recorded = {}

local function record(event)
  table.insert(recorded, vim.deepcopy and vim.deepcopy(event) or event)
end

-- ─── Timer stub ──────────────────────────────────────────────────────────────
-- Replace vim.defer_fn with a deterministic stub so termination-dedupe tests
-- don't need real wall-clock waits.

local deferred_timers = {}

local function stub_defer_fn(fn, ms)
  local handle = { fn = fn, ms = ms, cancelled = false }
  -- Mirror uv_timer_t API so manager.cancel_timer can invoke :stop()/:close()
  -- on the stub without distinguishing it from a real timer handle.
  function handle:stop()  self.cancelled = true end
  function handle:close() self.cancelled = true end
  table.insert(deferred_timers, handle)
  return handle
end

-- Flush all pending deferred timers (simulates time passing past their deadline).
function M.flush_timers()
  local pending = deferred_timers
  deferred_timers = {}
  for _, handle in ipairs(pending) do
    if not handle.cancelled then
      handle.fn()
    end
  end
end

-- Flush only timers whose ms delay is <= threshold_ms.
function M.flush_timers_under(threshold_ms)
  local remaining = {}
  for _, handle in ipairs(deferred_timers) do
    if not handle.cancelled and handle.ms <= threshold_ms then
      handle.fn()
    else
      table.insert(remaining, handle)
    end
  end
  deferred_timers = remaining
end

-- ─── Fire listener helpers ────────────────────────────────────────────────────

-- nvim-dap dispatches event listeners (`after.event_*`, `before.event_*`)
-- as `(session, body)` and request-response listeners (`after.<command>`,
-- `before.<command>`) as `(session, err, body, request_args)`. The shape
-- depends on the event_name prefix, not the side. `err` defaults to nil
-- for success-path helpers; pass non-nil via the dedicated error-path
-- helpers below.
local function fire(side, event_name, session_obj, body, request_args, err)
  local tbl = mock_dap.listeners[side][event_name]
  if not tbl then return end
  -- Request-response listeners use the four-arg shape; event listeners use
  -- `(session, body)`.
  local is_event = event_name:sub(1, 6) == "event_"
  local new_shape = not is_event
  for _, fn in pairs(tbl) do
    if new_shape then
      fn(session_obj, err, body, request_args)
    else
      fn(session_obj, body)
    end
  end
end

-- ─── Public harness API ───────────────────────────────────────────────────────

---Set up: replace vim.defer_fn with stub, install mock dap, load manager.
---Call once per test file (or once in a before_each with reset()).
function M.setup()
  mock_dap = make_mock_dap()

  -- Inject into package.loaded so require("dap") returns our mock.
  package.loaded["dap"] = mock_dap

  -- Stub vim.defer_fn for deterministic timer tests.
  if vim and vim.defer_fn then
    M._original_defer_fn = vim.defer_fn
    vim.defer_fn = stub_defer_fn
  end

  -- (Re)load the manager so it installs its listeners into mock_dap.
  package.loaded["nvim-dapper.session.manager"] = nil
  package.loaded["nvim-dapper.session.events"]  = nil
  package.loaded["nvim-dapper.session.types"]   = nil
  package.loaded["nvim-dapper.session"]         = nil

  local manager = require("nvim-dapper.session.manager")
  M._manager = manager

  -- Subscribe a recorder so every dispatched event is captured.
  manager.subscribe("__harness_recorder__", record)
end

---Tear down and restore globals.
function M.teardown()
  if M._original_defer_fn then
    vim.defer_fn = M._original_defer_fn
    M._original_defer_fn = nil
  end
  package.loaded["dap"] = nil
  package.loaded["nvim-dapper.session.manager"] = nil
  package.loaded["nvim-dapper.session.events"]  = nil
  package.loaded["nvim-dapper.session.types"]   = nil
  package.loaded["nvim-dapper.session"]         = nil
end

---Reset manager state and recorded events between tests.
function M.reset()
  if M._manager then
    M._manager._reset()
    M._manager.subscribe("__harness_recorder__", record)
  end
  recorded = {}
  deferred_timers = {}
  session_objects = {}
  session_thread_frames = {}
end

---Return a copy of all recorded events.
function M.recorded_events()
  local copy = {}
  for _, e in ipairs(recorded) do
    table.insert(copy, e)
  end
  return copy
end

---Return recorded events whose kind matches.
function M.events_of_kind(kind)
  local out = {}
  for _, e in ipairs(recorded) do
    if e.kind == kind then table.insert(out, e) end
  end
  return out
end

---Return the count of DAP requests issued by the manager to the given session.
function M.request_count(session_id)
  local obj = session_objects[session_id]
  return obj and #obj._requests or 0
end

---Return the count of session-local exception breakpoint helper calls.
function M.exception_call_count(session_id)
  local obj = session_objects[session_id]
  return obj and #obj._exception_calls or 0
end

---Return the most recent session-local exception breakpoint helper call.
function M.last_exception_call(session_id)
  local obj = session_objects[session_id]
  if not obj then return nil end
  return obj._exception_calls[#obj._exception_calls]
end

-- ─── Session lifecycle helpers ────────────────────────────────────────────────

---Register a new session and fire before.launch.
---@param id string  session id
---@param is_attach boolean|nil  true if attach-based
---@param request_args table|nil
function M.start_session(id, is_attach, request_args)
  local obj = make_session(id)
  obj.config = request_args or {}
  session_objects[id] = obj
  mock_dap._active_session = obj
  session_thread_frames[id] = {}

  local side = is_attach and "attach" or "launch"
  fire("before", side, obj, nil, request_args or {})
end

---Set capabilities on an existing synthetic session.
---@param id string
---@param capabilities table
function M.set_session_capabilities(id, capabilities)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  obj.capabilities = capabilities
end

---Make `require("dap").session()` return nil without removing the synthetic
---session object used by listener dispatch.
function M.clear_active_session_accessor()
  mock_dap._active_session = nil
end

---Make `require("dap").session()` return an existing synthetic session.
---@param id string
function M.set_active_session(id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  mock_dap._active_session = obj
end

---Create a session object without firing launch/attach listeners.
---Used to exercise nvim-dap timing where initialized is observed before
---the launch/attach request-response listener has populated metadata.
---@param id string
---@param config table|nil
function M.create_session_without_start(id, config)
  local obj = make_session(id)
  obj.config = config or {}
  session_objects[id] = obj
  session_thread_frames[id] = {}
end

---Fire after.event_initialized for session id.
function M.init_session(id)
  local obj = session_objects[id]
  assert(obj, "start_session(id) must be called before init_session(id)")
  fire("after", "event_initialized", obj, {})
end

---Simulate a thread stopping at a frame (sets current_frame then fires stopped).
---@param id string
---@param thread_id integer
---@param frame_id integer
---@param reason string|nil
---@param frame table|nil
function M.stop_at(id, thread_id, frame_id, reason, frame)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))

  session_thread_frames[id] = session_thread_frames[id] or {}
  session_thread_frames[id][thread_id] = frame_id

  -- nvim-dap sets current_frame before after.event_stopped fires (in the
  -- pinned version).  The harness mirrors this.
  frame = frame or {}
  obj.current_frame      = {
    id = frame_id,
    name = frame.name or ("frame-" .. frame_id),
    source = frame.source,
    line = frame.line,
    column = frame.column,
  }
  obj.stopped_thread_id  = thread_id
  obj.threads[thread_id] = obj.threads[thread_id] or { id = thread_id, name = "T" .. thread_id }
  obj.threads[thread_id].stopped = true

  fire("after", "event_stopped", obj, {
    threadId = thread_id,
    reason   = reason or "breakpoint",
  })
end

---Simulate a thread continuing.
function M.continue(id, thread_id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))

  if obj.threads[thread_id] then
    obj.threads[thread_id].stopped = false
  end
  if obj.stopped_thread_id == thread_id then
    obj.stopped_thread_id = nil
    obj.current_frame = nil
  end

  fire("after", "event_continued", obj, {
    threadId = thread_id,
    allThreadsContinued = false,
  })
end

---Simulate event_continued with an exact body shape.
---@param id string
---@param body table
function M.continue_with_body(id, body)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  body = body or {}

  local thread_id = body.threadId
  local all_threads = body.allThreadsContinued
  if all_threads ~= false then
    for _, t in pairs(obj.threads) do t.stopped = false end
    obj.stopped_thread_id = nil
    obj.current_frame = nil
  elseif thread_id ~= nil then
    if obj.threads[thread_id] then
      obj.threads[thread_id].stopped = false
    end
    if obj.stopped_thread_id == thread_id then
      obj.stopped_thread_id = nil
      obj.current_frame = nil
    end
  end

  fire("after", "event_continued", obj, body)
end

---Simulate all threads continuing.
function M.continue_all(id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))

  for _, t in pairs(obj.threads) do t.stopped = false end
  obj.stopped_thread_id = nil
  obj.current_frame = nil

  fire("after", "event_continued", obj, {
    threadId = 0,
    allThreadsContinued = true,
  })
end

---Simulate event_stopped with an exact body shape.
---@param id string
---@param body table
---@param frame table|nil
function M.stop_with_body(id, body, frame)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  body = body or {}
  frame = frame or {}

  local thread_id = body.threadId
  if thread_id ~= nil then
    local frame_id = frame.id or frame.frame_id
    session_thread_frames[id] = session_thread_frames[id] or {}
    session_thread_frames[id][thread_id] = frame_id
    obj.current_frame = frame_id and {
      id = frame_id,
      name = frame.name or ("frame-" .. frame_id),
      source = frame.source,
      line = frame.line,
      column = frame.column,
    } or nil
    obj.stopped_thread_id = thread_id
    obj.threads[thread_id] = obj.threads[thread_id] or { id = thread_id, name = "T" .. thread_id }
    obj.threads[thread_id].stopped = true
  else
    obj.stopped_thread_id = nil
    obj.current_frame = nil
  end

  fire("after", "event_stopped", obj, body)
end

---Simulate event_thread reason="started".
function M.thread_started(id, thread_id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  obj.threads[thread_id] = { id = thread_id, name = "T" .. thread_id, stopped = false }
  fire("after", "event_thread", obj, { threadId = thread_id, reason = "started" })
end

---Simulate event_thread reason="exited".
function M.thread_exited(id, thread_id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  if obj.threads[thread_id] then
    obj.threads[thread_id].stopped = false
  end
  fire("after", "event_thread", obj, { threadId = thread_id, reason = "exited" })
end

---Simulate dap.up / dap.down: mutate current_frame then fire after.stackTrace.
function M.move_frame(id, new_frame_id, frame)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  frame = frame or {}
  obj.current_frame = {
    id = new_frame_id,
    name = frame.name or ("frame-" .. new_frame_id),
    source = frame.source,
    line = frame.line,
    column = frame.column,
  }
  fire("after", "stackTrace", obj, {})
end

---Simulate after.stackTrace without changing current_frame (no-op frame check).
function M.stacktrace_noop(id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "stackTrace", obj, {})
end

---Simulate event_exited.
function M.exit(id, exit_code)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "event_exited", obj, { exitCode = exit_code or 0 })
end

---Simulate event_terminated.
function M.terminate(id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "event_terminated", obj, {})
end

---Simulate disconnect.
function M.disconnect(id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "disconnect", obj, {})
end

---Simulate the response listener path used by dap.terminate().
function M.terminate_request(id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "terminate", obj, {})
end

---Simulate nvim-dap closing a session without a response/event listener.
function M.close_session(id)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  obj.closed = true
  for _, on_close in pairs(obj.on_close) do
    on_close(obj)
  end
  obj.on_close = {}
end

---Simulate output event.
function M.output(id, category, text)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "event_output", obj, { category = category, output = text })
end

---Simulate adapter spawn failure (fires init_timeout path immediately).
---The harness short-circuits: marks session as non-initialised and flushes timer.
function M.adapter_spawn_fail(id, text)
  -- Record a pending session that never initialises, then flush timers.
  M.start_session(id, false)
  -- Override the init_timeout_timer to fire immediately.
  M.flush_timers()
end

---Fire after.stackTrace with the supplied request args + response body.
---Used by add-stack-view §2 tests to drive the manager's internal
---known-frame projection without needing a real stackTrace round-trip.
---@param id string
---@param request_args table   { threadId, startFrame, levels }
---@param response_body table  { stackFrames = { ... }, totalFrames? }
function M.fire_stack_trace_response(id, request_args, response_body)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "stackTrace", obj, response_body, request_args)
end

---Fire after.event_breakpoint for `session_id` with the supplied body.
---@param id string
---@param body table  { reason = "new"|"changed"|"removed", breakpoint = {...} }
function M.fire_event_breakpoint(id, body)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "event_breakpoint", obj, body)
end

---Fire after.setBreakpoints with both the request args and the response body.
---@param id string
---@param request_args table  { source = { path = "..." }, breakpoints = { ... } }
---@param response_body table { breakpoints = { ... } }
function M.fire_set_breakpoints_response(id, request_args, response_body)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "setBreakpoints", obj, response_body, request_args)
end

---Fire after.setFunctionBreakpoints with both the request args and the response.
function M.fire_set_function_breakpoints_response(id, request_args, response_body)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "setFunctionBreakpoints", obj, response_body, request_args)
end

---Fire after.setExceptionBreakpoints with both the request args and the response.
function M.fire_set_exception_breakpoints_response(id, request_args, response_body)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "setExceptionBreakpoints", obj, response_body, request_args)
end

-- ─── Error-path fire helpers (request-response listeners) ────────────────────
-- nvim-dap delivers a non-nil `err` table on the second positional when a
-- request fails. These helpers drive that path so the manager's
-- WARN-and-early-return branch is reachable from tests.

---@param id string
---@param request_args table  { source = { path = "..." }, breakpoints = { ... } }
---@param err table           { message = "..." } (or anything stringifiable)
function M.fire_set_breakpoints_error(id, request_args, err)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "setBreakpoints", obj, nil, request_args, err)
end

function M.fire_set_function_breakpoints_error(id, request_args, err)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "setFunctionBreakpoints", obj, nil, request_args, err)
end

function M.fire_set_exception_breakpoints_error(id, request_args, err)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "setExceptionBreakpoints", obj, nil, request_args, err)
end

function M.fire_stack_trace_error(id, request_args, err)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "stackTrace", obj, nil, request_args, err)
end

function M.fire_disconnect_error(id, err)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "disconnect", obj, nil, nil, err)
end

function M.fire_attach_error(id, err)
  local obj = session_objects[id]
  assert(obj, "unknown session: " .. tostring(id))
  fire("after", "attach", obj, nil, nil, err)
end

---Install a stub `dap.breakpoints` module accessible via
---`require("dap.breakpoints").get()`. The stub returns `by_buf` (a table
---keyed by buffer number) verbatim. Tests can update the stub between
---events.
---@param by_buf table  { [bufnr] = { { line, ... }, ... } }
function M.install_dap_breakpoints_stub(by_buf, opts)
  opts = opts or {}
  by_buf = by_buf or {}
  package.loaded["dap.breakpoints"] = {
    get = function() return by_buf end,
    get_function_breakpoints = function() return opts.function_breakpoints or {} end,
    remove_by_id = function(id)
      for bufnr, bps in pairs(by_buf) do
        local kept = {}
        for _, bp in ipairs(bps) do
          if bp.id ~= id then kept[#kept + 1] = bp end
        end
        by_buf[bufnr] = kept
      end
    end,
    remove = function(bufnr, line)
      local bps = by_buf[bufnr]
      if type(bps) ~= "table" then return end
      local kept = {}
      for _, bp in ipairs(bps) do
        if bp.line ~= line then kept[#kept + 1] = bp end
      end
      by_buf[bufnr] = kept
    end,
  }
end

function M.uninstall_dap_breakpoints_stub()
  package.loaded["dap.breakpoints"] = nil
end

---Simulate a child session started via startDebugging.
---@param parent_id string
---@param child_id string
---@param capabilities table|nil
---@param request_args table|nil
function M.start_child_session(parent_id, child_id, capabilities, request_args)
  local parent = session_objects[parent_id]
  assert(parent, "unknown parent session: " .. tostring(parent_id))
  -- Child sessions appear as a new before.launch + after.event_initialized,
  -- with the parent link already present on the session object.
  local child = make_session(child_id)
  child.config = request_args or {}
  child.parent = parent
  session_objects[child_id] = child
  mock_dap._active_session = child
  session_thread_frames[child_id] = {}
  parent.children[child_id] = child
  if capabilities then
    child.capabilities = capabilities
  end
  fire("before", "launch", child, nil, request_args or {})
  M.init_session(child_id)
end

return M
