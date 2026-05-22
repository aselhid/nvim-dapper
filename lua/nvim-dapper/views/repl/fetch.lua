--- Fetch scheduler, session-event handler, and per-entry state for the REPL view.
---
--- Owns:
---   * the monotonic generation counter (bumped on session events + clear-transcript)
---   * transcript entries (echoed expression, loading/value/error/subtree per entry)
---   * the single-in-flight DAP request queue (spans evaluate AND variables)
---   * per-entry frame/session capture for stale-response rejection (D2/D4)
---   * transcript bounding and FIFO eviction (D7)
---   * history ring buffer (D8/D9)

local M = {}

-- ─── External refs (injected by init.lua at on_mount) ───────────────────────

local panel_ref   = nil
local session_ref = nil
local config_ref  = nil
local view_id     = "repl"

function M._inject(refs)
  panel_ref   = refs.panel   or panel_ref
  session_ref = refs.session or session_ref
  config_ref  = refs.config  or config_ref
end

-- Unconditionally clears external refs. Called from on_unmount so in-flight
-- DAP callbacks arriving after unmount do not call request_redraw on a
-- detached panel. The `or` guard in _inject makes passing nil a no-op there.
function M._clear_refs()
  panel_ref   = nil
  session_ref = nil
  config_ref  = nil
end

-- ─── Generation counter & serial queue (forward declarations) ──────────────

local generation = 0

---@type dapper.repl.FetchTask[]
local pending = {}

function M.bump_generation()
  generation = generation + 1
  pending = {}  -- drop queued (not-yet-issued) tasks
  return generation
end

function M.current_generation() return generation end

-- ─── Serial single-in-flight queue ──────────────────────────────────────────

---@class dapper.repl.FetchTask
---@field issue fun()
---@field gen   integer
---@field kind  string     "evaluate" | "variables"
---@field entry_id integer|nil
---@field ref   integer|nil
---@type dapper.repl.FetchTask|nil
local in_flight = nil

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

local function enqueue(task)
  pending[#pending + 1] = task
  drain()
end

-- ─── State ───────────────────────────────────────────────────────────────────

local next_entry_id = 1

local function alloc_entry_id()
  local id = next_entry_id
  next_entry_id = next_entry_id + 1
  return id
end

---@class dapper.repl.Entry
---@field id         integer
---@field expr       string
---@field frame_id   integer|nil
---@field session_id string|nil
---@field gen        integer
---@field result     table|nil         DAP EvaluateResponse body
---@field error      string|nil
---@field variables_by_ref table<integer, table[]>
---@field children_meta    table<integer, table>
---@field expanded         table<integer, boolean>

local state = {
  ---@type dapper.repl.Entry[]
  entries      = {},
  ---@type table<integer, dapper.repl.Entry>
  entries_by_id = {},
  ---@type "no-session"|"active"|"running"
  prompt_state = "no-session",
  ---@type string   prompt text preserved across focus/blur cycles
  prompt_text  = "",
}

function M.snapshot() return state end

function M._set_prompt_state(s) state.prompt_state = s end

function M.set_prompt_text(text) state.prompt_text = text end

-- ─── Transcript helpers ──────────────────────────────────────────────────────

local function max_entries()
  return (config_ref and config_ref.max_transcript_entries) or 500
end

local function evict_oldest()
  if #state.entries == 0 then return end
  local old = table.remove(state.entries, 1)
  state.entries_by_id[old.id] = nil
end

local function add_entry(entry)
  local max = max_entries()
  while #state.entries >= max do evict_oldest() end
  state.entries[#state.entries + 1] = entry
  state.entries_by_id[entry.id] = entry
end

local function remove_entry(id)
  state.entries_by_id[id] = nil
  for i, e in ipairs(state.entries) do
    if e.id == id then table.remove(state.entries, i); return end
  end
end

-- ─── Request redraw ─────────────────────────────────────────────────────────

local function request_redraw()
  if panel_ref then panel_ref.request_redraw(view_id) end
end

local function page_size()
  return (config_ref and config_ref.page_size) or 100
end

-- ─── DAP request issuers ────────────────────────────────────────────────────

local function issue_evaluate(entry_id, expr, frame_id, session_id, gen)
  require("dap").session():request("evaluate", {
    expression = expr,
    frameId    = frame_id,
    context    = "repl",
  }, function(err, body)
    complete()
    -- Stale-response checks (D2/spec):
    if gen ~= generation then return end
    local entry = state.entries_by_id[entry_id]
    if entry == nil then return end  -- evicted
    if session_id ~= (session_ref and session_ref.current_session()) then return end

    if err then
      entry.error  = tostring(err)
      entry.result = nil
    else
      entry.result = body
      entry.error  = nil
    end
    request_redraw()
  end)
end

local function issue_variables(entry_id, variables_reference, gen, opts)
  require("dap").session():request("variables", {
    variablesReference = variables_reference,
    start              = opts.start,
    count              = opts.count,
  }, function(err, body)
    complete()
    if gen ~= generation then return end
    local entry = state.entries_by_id[entry_id]
    if entry == nil then return end

    if err then
      entry.children_meta[variables_reference] = {
        error = tostring(err), has_more = false,
      }
      request_redraw()
      return
    end
    if not body or not body.variables then return end
    if opts.append then
      local existing = entry.variables_by_ref[variables_reference] or {}
      for _, v in ipairs(body.variables) do existing[#existing + 1] = v end
      entry.variables_by_ref[variables_reference] = existing
    else
      entry.variables_by_ref[variables_reference] = body.variables
    end
    local items = entry.variables_by_ref[variables_reference]
    local total = opts.total
    local has_more
    if total ~= nil then
      has_more = #items < total
    else
      has_more = #body.variables == opts.count and opts.count > 0
    end
    entry.children_meta[variables_reference] = {
      next_offset = #items,
      total       = total,
      has_more    = has_more,
      error       = nil,
    }
    request_redraw()
  end)
end

-- ─── Public scheduler API ───────────────────────────────────────────────────

---Submit an expression for evaluation. Returns the new entry id or nil on no-op.
---@param expr string
---@return integer|nil
function M.submit(expr)
  if type(expr) ~= "string" or vim.trim(expr) == "" then return nil end
  local sess = session_ref and session_ref.current_session()
  if sess == nil then
    vim.notify("[nvim-dapper] REPL: no active session", vim.log.levels.WARN)
    return nil
  end
  if not (session_ref and session_ref.is_paused()) then
    vim.notify("[nvim-dapper] REPL: session running", vim.log.levels.WARN)
    return nil
  end
  local frame_id    = session_ref and session_ref.current_frame()
  local session_id  = sess
  local entry_id    = alloc_entry_id()
  local gen         = generation

  local entry = {
    id              = entry_id,
    expr            = expr,
    frame_id        = frame_id,
    session_id      = session_id,
    gen             = gen,
    result          = nil,
    error           = nil,
    variables_by_ref = {},
    children_meta   = {},
    expanded        = {},
  }
  add_entry(entry)

  enqueue({
    gen      = gen,
    kind     = "evaluate",
    entry_id = entry_id,
    issue    = function()
      issue_evaluate(entry_id, expr, frame_id, session_id, gen)
    end,
  })

  return entry_id
end

---Expand a child variable row inside an entry's subtree.
---@param entry_id integer
---@param variables_reference integer
---@param indexed_variables integer|nil
function M.expand_node(entry_id, variables_reference, indexed_variables)
  local entry = state.entries_by_id[entry_id]
  if entry == nil then return end
  if entry.expanded[variables_reference] and entry.variables_by_ref[variables_reference] ~= nil then
    -- Already fetched and expanded; just redraw.
    request_redraw(); return
  end
  entry.expanded[variables_reference] = true
  -- Check if a fetch is already in queue for this ref.
  for _, t in ipairs(pending) do
    if t.ref == variables_reference and t.entry_id == entry_id then
      return
    end
  end
  if in_flight and in_flight.ref == variables_reference and in_flight.entry_id == entry_id then
    return
  end
  if entry.variables_by_ref[variables_reference] == nil then
    local gen = generation
    enqueue({
      gen      = gen,
      kind     = "variables",
      entry_id = entry_id,
      ref      = variables_reference,
      issue    = function()
        issue_variables(entry_id, variables_reference, gen, {
          start = 0, count = page_size(), total = indexed_variables, append = false,
        })
      end,
    })
  else
    request_redraw()
  end
end

---Collapse a child variable row inside an entry's subtree.
---@param entry_id integer
---@param variables_reference integer
function M.collapse_node(entry_id, variables_reference)
  local entry = state.entries_by_id[entry_id]
  if entry == nil then return end
  if entry.expanded[variables_reference] then
    entry.expanded[variables_reference] = nil
    request_redraw()
  end
end

local function expand_ref_recursive(entry, ref)
  if type(ref) ~= "number" or ref <= 0 then return end
  entry.expanded[ref] = true
  local children = entry.variables_by_ref[ref]
  if children then
    for _, child in ipairs(children) do
      expand_ref_recursive(entry, child.variablesReference)
    end
  end
end

local function collapse_ref_recursive(entry, ref)
  if type(ref) ~= "number" or ref <= 0 then return end
  entry.expanded[ref] = nil
  local children = entry.variables_by_ref[ref]
  if children then
    for _, child in ipairs(children) do
      collapse_ref_recursive(entry, child.variablesReference)
    end
  end
end

---Recursively expand `node` and all already-fetched descendants within its entry.
---@param node { __entry_id: integer, variablesReference: integer }|nil
function M.expand_all_children(node)
  if node == nil then return end
  local entry_id = node.__entry_id
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 or entry_id == nil then return end
  local entry = state.entries_by_id[entry_id]
  if entry == nil then return end
  expand_ref_recursive(entry, ref)
  request_redraw()
end

---Recursively collapse `node` and all already-fetched descendants within its entry.
---@param node { __entry_id: integer, variablesReference: integer }|nil
function M.collapse_all_children(node)
  if node == nil then return end
  local entry_id = node.__entry_id
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 or entry_id == nil then return end
  local entry = state.entries_by_id[entry_id]
  if entry == nil then return end
  collapse_ref_recursive(entry, ref)
  request_redraw()
end

---Fetch the next page of children for a `load-more` row.
---@param entry_id integer
---@param variables_reference integer
function M.load_more(entry_id, variables_reference)
  local entry = state.entries_by_id[entry_id]
  if entry == nil then return end
  local meta = entry.children_meta[variables_reference]
  if not meta or not meta.has_more then return end
  -- Avoid duplicate in-flight fetch for the same ref.
  for _, t in ipairs(pending) do
    if t.ref == variables_reference and t.entry_id == entry_id then return end
  end
  if in_flight and in_flight.ref == variables_reference and in_flight.entry_id == entry_id then
    return
  end
  local gen = generation
  enqueue({
    gen      = gen,
    kind     = "variables",
    entry_id = entry_id,
    ref      = variables_reference,
    issue    = function()
      issue_variables(entry_id, variables_reference, gen, {
        start  = meta.next_offset,
        count  = page_size(),
        total  = meta.total,
        append = true,
      })
    end,
  })
end

---Retry a failed evaluate or variables fetch.
---@param entry_id integer
---@param variables_reference integer|nil  nil = retry top-level evaluate
function M.retry(entry_id, variables_reference)
  local entry = state.entries_by_id[entry_id]
  if entry == nil then
    vim.notify("[nvim-dapper] REPL: retry: entry no longer in transcript", vim.log.levels.WARN)
    return
  end
  if variables_reference then
    -- Retry variables fetch.
    local meta = entry.children_meta[variables_reference]
    if meta then meta.error = nil end
    local gen = generation
    enqueue({
      gen      = gen,
      kind     = "variables",
      entry_id = entry_id,
      ref      = variables_reference,
      issue    = function()
        local start = (meta and meta.next_offset and meta.next_offset > 0)
          and meta.next_offset or 0
        issue_variables(entry_id, variables_reference, gen, {
          start  = start,
          count  = page_size(),
          total  = meta and meta.total,
          append = start > 0,
        })
      end,
    })
  else
    -- Retry top-level evaluate — must use originally captured frame/session (D4).
    if entry.session_id ~= (session_ref and session_ref.current_session()) then
      vim.notify("[nvim-dapper] REPL: retry: original session no longer active", vim.log.levels.WARN)
      return
    end
    entry.error  = nil
    entry.result = nil
    local gen = generation
    local frame_id   = entry.frame_id
    local session_id = entry.session_id
    local entry_id2  = entry_id
    enqueue({
      gen      = gen,
      kind     = "evaluate",
      entry_id = entry_id2,
      issue    = function()
        issue_evaluate(entry_id2, entry.expr, frame_id, session_id, gen)
      end,
    })
  end
end

-- ─── Session-event handler ──────────────────────────────────────────────────

---@param event { kind: string }
function M.on_session_event(event)
  local kind = event.kind

  if kind == "session_started" then
    M.bump_generation()
    state.entries      = {}
    state.entries_by_id = {}
    state.prompt_state = "active"
    -- prompt_text is intentionally preserved: the draft a user typed before
    -- a fast re-launch should survive into the new session (D8 / history ring).
    request_redraw()

  elseif kind == "stopped" then
    M.bump_generation()
    state.prompt_state = "active"
    request_redraw()

  elseif kind == "continued" then
    M.bump_generation()
    state.prompt_state = "running"
    request_redraw()

  elseif kind == "session_terminated" then
    -- Guard against the 50 ms termination-dedup race: session_started for the
    -- new session can fire before session_terminated for the old one. Skip the
    -- state reset only when the event carries an explicit session_id AND a
    -- *different* session is now focused (meaning a new session took over).
    local terminated_id = event.session_id
    local focused_id    = session_ref and session_ref.current_session()
    local replaced = terminated_id ~= nil
                  and focused_id ~= nil
                  and terminated_id ~= focused_id
    if not replaced then
      M.bump_generation()
      state.prompt_state = "no-session"
      local clear = config_ref and config_ref.clear_on_terminate
      if clear then
        state.entries      = {}
        state.entries_by_id = {}
      end
    end
    request_redraw()
  end
  -- All other event kinds are intentional no-ops.
end

-- ─── History ring ────────────────────────────────────────────────────────────

local history      = {}    -- insertion-ordered array of submitted expressions
local history_ptr  = 0     -- 0 = draft position; 1 = newest; #history = oldest

local function history_size()
  return (config_ref and config_ref.history_size) or 100
end

function M.history_push(expr)
  history[#history + 1] = expr
  while #history > history_size() do
    table.remove(history, 1)
  end
  history_ptr = 0
end

---@return string|nil  nil means "clear prompt (draft position)"
function M.recall_previous()
  if #history == 0 then return "" end
  if history_ptr < #history then
    history_ptr = history_ptr + 1
  end
  return history[#history - history_ptr + 1]
end

---@return string|nil  nil means "clear prompt (draft position)"
function M.recall_next()
  if history_ptr <= 0 then return nil end
  history_ptr = history_ptr - 1
  if history_ptr == 0 then return "" end
  return history[#history - history_ptr + 1]
end

function M.reset_history_ptr() history_ptr = 0 end

-- ─── Clear-transcript ────────────────────────────────────────────────────────

function M.clear_transcript()
  M.bump_generation()
  state.entries      = {}
  state.entries_by_id = {}
  request_redraw()
end

-- ─── Test introspection ──────────────────────────────────────────────────────

function M._queue_depth()
  return #pending, in_flight ~= nil
end

function M._entries() return state.entries end

function M._history() return history end

-- ─── Reset (test-only) ───────────────────────────────────────────────────────

function M._reset()
  generation  = 0
  pending     = {}
  in_flight   = nil
  next_entry_id = 1
  state.entries       = {}
  state.entries_by_id = {}
  state.prompt_state  = "no-session"
  state.prompt_text   = ""
  history     = {}
  history_ptr = 0
  panel_ref   = nil
  session_ref = nil
  config_ref  = nil
end

return M
