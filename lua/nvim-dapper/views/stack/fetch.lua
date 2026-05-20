--- Fetch scheduler + session-event handler + generation counter for the
--- stack view.
---
--- Owns:
---   * the serial `stackTrace` fetch queue (at most one DAP request in
---     flight; pending requests drain FIFO on response or failure);
---   * the monotonic generation counter bumped on every consumed session
---     event so that a stale response from a previous stop cannot land in
---     the rendered tree;
---   * the per-thread tree-data model (frame list, expansion flag,
---     observed-frame ids, paging meta);
---   * a `vim.schedule`-deferred response handler so DAP requests are
---     never issued inside the session-manager dispatch loop.
---
--- All session-state reads (focused session/thread/frame, paused/running)
--- go through the session-manager pull accessors. `event.data` is never
--- read here (enforced by the session-manager isolation lint).

local M = {}

-- ─── External references (injected by init.lua at on_mount) ────────────────

---@type table|nil
local panel_ref = nil
---@type table|nil
local session_ref = nil
---@type table|nil
local config_ref = nil
local view_id = "stack"

function M._inject(refs)
  panel_ref   = refs.panel   or panel_ref
  session_ref = refs.session or session_ref
  config_ref  = refs.config  or config_ref
end

-- ─── Generation counter & serial queue ────────────────────────────────────

local generation = 0
local mount_epoch = 0

---@class dapper.stack.FetchTask
---@field issue fun()
---@field gen integer
---@field kind string            -- "stackTrace" | "page"
---@field thread_id integer

---@type dapper.stack.FetchTask[]
local pending = {}
---@type dapper.stack.FetchTask|nil
local in_flight = nil

local function thread_already_busy(thread_id)
  if in_flight and in_flight.thread_id == thread_id then return true end
  for _, t in ipairs(pending) do
    if t.thread_id == thread_id then return true end
  end
  return false
end

function M.bump_generation()
  generation = generation + 1
  -- Drop any not-yet-issued tasks from a superseded generation. The
  -- in-flight task is left alone — its response is filtered out by the
  -- per-task generation stamp on the response callback.
  pending = {}
  return generation
end

function M.current_generation() return generation end

-- ─── State ───────────────────────────────────────────────────────────────

---@class dapper.stack.ThreadRow
---@field thread_id integer
---@field frames    table[]                 -- list of DAP StackFrame
---@field expanded  boolean
---@field is_focused boolean
---@field total_frames integer|nil           -- from response `totalFrames`
---@field next_offset integer                -- next startFrame for paging
---@field has_more   boolean                 -- load-more affordance visible
---@field error      string|nil
---@field loading    boolean

---@class dapper.stack.State
local state = {
  ---@type table<integer, dapper.stack.ThreadRow>   thread_id -> row
  threads = {},
  ---@type integer[]                                 ordering: focused first, then by first-seen
  thread_order = {},
  ---@type "no-session"|"session-pending"|"tree"|"loading"|"no-data"
  render = "no-session",
  ---@type boolean                                  set on `continued`
  greyed = false,
  ---@type integer|nil
  source_win = nil,
}

function M.snapshot() return state end

function M._set_render_state(s) state.render = s end

local function request_redraw()
  if panel_ref then panel_ref.request_redraw(view_id) end
end

local function eager_window()
  return (config_ref and config_ref.eager_window) or 20
end

local function page_size()
  return (config_ref and config_ref.page_size) or 50
end

-- ─── Serial fetch queue helpers ────────────────────────────────────────────

local function drain()
  if in_flight ~= nil then return end
  local task = table.remove(pending, 1)
  if task == nil then return end
  in_flight = task
  task.issue()
end

local function complete()
  in_flight = nil
  drain()
end

---@param task dapper.stack.FetchTask
local function enqueue(task)
  pending[#pending + 1] = task
  drain()
end

-- ─── Thread row helpers ────────────────────────────────────────────────────

local function get_or_create_row(thread_id, is_focused)
  local row = state.threads[thread_id]
  if row == nil then
    row = {
      thread_id   = thread_id,
      frames      = {},
      expanded    = is_focused and true or false,
      is_focused  = is_focused and true or false,
      total_frames = nil,
      next_offset  = 0,
      has_more     = false,
      error        = nil,
      loading      = false,
    }
    state.threads[thread_id] = row
    state.thread_order[#state.thread_order + 1] = thread_id
  end
  if is_focused then
    row.is_focused = true
    row.expanded   = true
  end
  return row
end

local function clear_all_threads()
  state.threads = {}
  state.thread_order = {}
end

local function set_focused_thread(thread_id)
  for tid, row in pairs(state.threads) do
    if tid == thread_id then
      row.is_focused = true
      row.expanded   = true
    else
      row.is_focused = false
    end
  end
end

-- ─── DAP request issuer ────────────────────────────────────────────────────

---Issue one `stackTrace` request for `thread_id`. The response callback
---is guarded by `gen` so a response that arrives after a generation bump
---(new stopped, thread_changed, frame_changed, continued, terminated) is
---dropped.
---@param thread_id integer
---@param gen integer
---@param opts { start: integer, count: integer, append: boolean }
local function issue_stack_trace(thread_id, gen, opts)
  local ok, err = pcall(function()
    require("dap").session():request("stackTrace", {
      threadId   = thread_id,
      startFrame = opts.start,
      levels     = opts.count,
    }, function(resp_err, body)
      complete()
      if gen ~= generation then return end
      local row = state.threads[thread_id]
      if row == nil then return end
      row.loading = false
      if resp_err then
        row.error  = tostring(resp_err)
        row.frames = opts.append and row.frames or {}
        request_redraw()
        return
      end
      if not body then body = {} end
      local frames = body.stackFrames or {}
      if opts.append then
        for _, f in ipairs(frames) do row.frames[#row.frames + 1] = f end
      else
        row.frames = {}
        for _, f in ipairs(frames) do row.frames[#row.frames + 1] = f end
      end
      row.total_frames = body.totalFrames
      row.next_offset  = #row.frames
      row.error        = nil
      if row.total_frames ~= nil then
        row.has_more = #row.frames < row.total_frames
      else
        row.has_more = (#frames == opts.count and opts.count > 0)
      end
      state.render = "tree"
      request_redraw()
    end)
  end)
  if not ok then
    complete()
    local row = state.threads[thread_id]
    if row then
      row.loading = false
      row.error   = tostring(err)
    end
    request_redraw()
  end
end

local function build_stack_trace_task(thread_id, gen, opts)
  return {
    gen       = gen,
    thread_id = thread_id,
    kind      = opts.append and "page" or "stackTrace",
    issue     = function() issue_stack_trace(thread_id, gen, opts) end,
  }
end

-- ─── Public scheduler entry points ────────────────────────────────────────

---Issue exactly one `stackTrace` for the currently focused thread on the
---next `vim.schedule` tick. The generation guard lives on the response
---callback (per the "Stale-response rejection via generation counter"
---requirement), not on the issue path — so a burst of events that all
---want the focused thread refetched collapses into a single issued
---request whose response correctly observes the final generation.
function M.request_focused_stack_trace()
  if session_ref == nil then return end
  local thread_id = session_ref.current_thread()
  if thread_id == nil then return end
  local epoch = mount_epoch
  local row = get_or_create_row(thread_id, true)
  set_focused_thread(thread_id)
  row.loading = true
  state.render = "tree"
  request_redraw()
  vim.schedule(function()
    if mount_epoch ~= epoch then return end
    if thread_already_busy(thread_id) then return end
    enqueue(build_stack_trace_task(thread_id, generation, {
      start  = 0,
      count  = eager_window(),
      append = false,
    }))
  end)
end

---Issue one `stackTrace` for an arbitrary thread on expand.
---@param thread_id integer
function M.request_thread_stack_trace(thread_id)
  if state.threads[thread_id] == nil then
    get_or_create_row(thread_id, false)
  end
  local row = state.threads[thread_id]
  if thread_already_busy(thread_id) then return end
  if #row.frames > 0 and row.error == nil then return end
  row.loading = true
  local gen = generation
  enqueue(build_stack_trace_task(thread_id, gen, {
    start  = 0,
    count  = eager_window(),
    append = false,
  }))
end

---Issue the next paged `stackTrace` for `thread_id` on `load-more`.
---@param thread_id integer
function M.request_next_page(thread_id)
  local row = state.threads[thread_id]
  if row == nil or not row.has_more then return end
  if thread_already_busy(thread_id) then return end
  local gen = generation
  enqueue(build_stack_trace_task(thread_id, gen, {
    start  = row.next_offset,
    count  = page_size(),
    append = true,
  }))
end

---Re-issue the failed stackTrace request for `thread_id`.
---@param thread_id integer
function M.retry_thread(thread_id)
  local row = state.threads[thread_id]
  if row == nil then return end
  row.error = nil
  if #row.frames == 0 then
    M.request_thread_stack_trace(thread_id)
  else
    if not thread_already_busy(thread_id) then
      local gen = generation
      enqueue(build_stack_trace_task(thread_id, gen, {
        start  = row.next_offset,
        count  = page_size(),
        append = true,
      }))
    end
  end
end

function M.expand_thread(thread_id)
  local row = state.threads[thread_id]
  if row == nil then return end
  row.expanded = true
  request_redraw()
  if #row.frames == 0 and row.error == nil then
    M.request_thread_stack_trace(thread_id)
  end
end

function M.collapse_thread(thread_id)
  local row = state.threads[thread_id]
  if row == nil then return end
  row.expanded = false
  request_redraw()
end

-- ─── Session-event handler (§5) ───────────────────────────────────────────

---@param event { kind: string }
function M.on_session_event(event)
  local kind = event.kind
  if kind ~= "stopped"
     and kind ~= "frame_changed"
     and kind ~= "thread_changed"
     and kind ~= "continued"
     and kind ~= "session_terminated" then
    -- All other kinds are no-ops.
    return
  end

  M.bump_generation()

  if kind == "session_terminated" then
    clear_all_threads()
    state.greyed = false
    state.render = "no-session"
    request_redraw()
    return
  end

  if kind == "continued" then
    state.greyed = (next(state.threads) ~= nil)
    if state.greyed then
      state.render = "tree"
    else
      state.render = "session-pending"
    end
    request_redraw()
    return
  end

  if kind == "frame_changed" then
    -- No re-fetch. Re-emphasis happens at render time using
    -- session.current_frame() against the rendered frames.
    state.greyed = false
    request_redraw()
    return
  end

  if kind == "thread_changed" then
    -- Use the event's `previous_thread_id` (a promoted field on the
    -- event payload, not `event.data`): this is the only reliable
    -- source of "which thread is being unfocused" because a `stopped`
    -- event in the same dispatch sequence may have already mutated
    -- our local `is_focused` flags.
    local prev_focused = event.previous_thread_id
    local new_focused = session_ref and session_ref.current_thread() or nil
    if prev_focused ~= nil and state.threads[prev_focused] then
      state.threads[prev_focused].is_focused = false
      state.threads[prev_focused].expanded = false
    end
    if new_focused ~= nil then
      get_or_create_row(new_focused, true)
      set_focused_thread(new_focused)
    end
    state.greyed = false
    if new_focused ~= nil then
      M.request_focused_stack_trace()
    else
      request_redraw()
    end
    return
  end

  -- kind == "stopped"
  state.greyed = false
  local focused_thread = session_ref and session_ref.current_thread() or nil
  if focused_thread == nil then
    request_redraw()
    return
  end
  -- `event.thread_id` is the stopping thread's id (a named event field
  -- promoted from the raw payload by the manager). It is NOT
  -- `event.data` (which is the raw escape hatch the session-isolation
  -- lint forbids). Reading the promoted field is the documented
  -- contract for stopped events.
  local stopping_thread = event.thread_id
  if stopping_thread ~= nil and stopping_thread ~= focused_thread then
    -- Non-focused thread stopped while the focused thread is sticky.
    -- Render the new thread as a collapsed top-level row; do NOT
    -- auto-fetch its frames (lazy: fetch on expand only).
    get_or_create_row(stopping_thread, false)
    request_redraw()
    return
  end
  -- Stopped on focused thread → re-fetch focused.
  M.request_focused_stack_trace()
end

-- ─── Window-of-interest recompute (§6.2/§6.3) ──────────────────────────────

local paging_rows = {}

function M._set_paging_rows(rows)
  paging_rows = rows or {}
end

function M.recompute_window_of_interest(_ctx)
  -- Per spec: the window of interest does NOT cause unexpanded thread
  -- rows to auto-fetch their frames. Paging across the load-more
  -- affordance is *always explicit*. So the recompute is a no-op for
  -- the stack view today — it exists for parity with the watches/
  -- variables views' WoI debounce shape, and so future affordances can
  -- hook in without re-plumbing the event surface.
  local _ = paging_rows
end

-- ─── Test introspection ───────────────────────────────────────────────────

function M._queue_depth()
  return #pending, in_flight ~= nil
end

function M._state() return state end

---PRIVATE. Test-only / unmount.
function M._reset()
  mount_epoch = mount_epoch + 1
  generation = 0
  clear_all_threads()
  state.render = "no-session"
  state.greyed = false
  state.source_win = nil
  pending = {}
  in_flight = nil
  paging_rows = {}
end

return M
