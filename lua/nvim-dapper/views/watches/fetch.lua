--- Fetch scheduler + session-event handler + generation counter for the
--- watches view.
---
--- Owns:
---   * the serial fetch queue (at most one DAP request in flight; per-watch
---     `evaluate` requests drain FIFO on `stopped`/`frame_changed`, child
---     `variables` requests interleave on `expand`/`load-more`);
---   * the monotonic generation counter bumped on every consumed session
---     event AND on every list mutation (add/remove/edit) so that a stale
---     response for a watch whose expression has changed cannot land in
---     the rendered row;
---   * the window-of-interest debounce (same shape as variables-view: a
---     trailing-edge timer started by `CursorMoved`/`WinScrolled`, used
---     only for paged-children affordances; watches themselves are NOT
---     auto-fetched by lookahead).
---
--- All session-state reads (focused frame id, paused/running) go through
--- the session-manager pull accessors. `event.data` is never read here.

local M = {}

-- ─── External references (injected by init.lua at on_mount) ────────────────

---@type table|nil
local panel_ref = nil
---@type table|nil
local session_ref = nil
---@type table|nil
local config_ref = nil
local view_id = "watches"

function M._inject(refs)
  panel_ref   = refs.panel   or panel_ref
  session_ref = refs.session or session_ref
  config_ref  = refs.config  or config_ref
end

-- ─── Generation counter & serial queue ────────────────────────────────────

local generation = 0
local mount_epoch = 0

---@class dapper.watches.FetchTask
---@field issue fun()
---@field gen integer
---@field kind string             -- "evaluate" | "variables" | "page"
---@field watch_index integer|nil -- the owning watch slot (1-based)
---@field ref integer|nil         -- variablesReference for child fetches

---@type dapper.watches.FetchTask[]
local pending = {}
---@type dapper.watches.FetchTask|nil
local in_flight = nil

---@type table<integer, { ref: integer, total: integer|nil }>  populated by tree
local paging_rows = {}

local function ref_already_busy(ref)
  if in_flight and in_flight.ref == ref then return true end
  for _, t in ipairs(pending) do
    if t.ref == ref then return true end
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

---@class dapper.watches.WatchRow
---@field expr     string                -- the watch expression
---@field result   table|nil             -- the last evaluate response body (DAP EvaluateResponse.body)
---@field error    string|nil            -- non-nil if evaluate failed
---@field gen_at_issue integer|nil       -- generation at last evaluate-issue time

---@class dapper.watches.State
local state = {
  ---@type string[]                 the user-curated expressions
  watches = {},
  ---@type table<integer, dapper.watches.WatchRow>  per-row evaluate state
  rows = {},
  ---@type table<integer, table[]>  variables_by_ref for expanded child trees
  variables_by_ref = {},
  ---@type table<integer, { next_offset: integer, total: integer|nil, has_more: boolean, error: string|nil }>
  children_meta = {},
  ---@type table<integer, boolean>  expanded reference set (children layer)
  expanded = {},
  ---@type "no-session"|"session-pending"|"running"|"tree"|"no-data"
  render = "no-session",
  ---@type boolean                  set on `continued`; tree renderer overlays meta hl
  greyed = false,
  ---@type integer|nil
  source_win = nil,
}

function M.snapshot() return state end

function M._set_render_state(s) state.render = s end

function M._set_watches(list)
  state.watches = list or {}
  state.rows = {}
  for i, expr in ipairs(state.watches) do
    state.rows[i] = { expr = expr, result = nil, error = nil, gen_at_issue = nil }
  end
  -- A list change invalidates any expanded child trees.
  state.variables_by_ref = {}
  state.children_meta = {}
  state.expanded = {}
end

function M._watches() return state.watches end

function M._rows() return state.rows end

local function request_redraw()
  if panel_ref then panel_ref.request_redraw(view_id) end
end

local function page_size()
  return (config_ref and config_ref.page_size) or 100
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

---@param task dapper.watches.FetchTask
local function enqueue(task)
  pending[#pending + 1] = task
  drain()
end

-- ─── DAP request issuers ──────────────────────────────────────────────────

---Issue exactly one `evaluate` request for the watch at slot `i`. The
---response callback is guarded by `gen` so a response that arrives after
---a generation bump (new stopped, new frame, edited watch) is dropped.
---@param i integer            1-based watch index
---@param gen integer
local function issue_evaluate(i, gen)
  local row = state.rows[i]
  if row == nil then complete(); return end
  local frame_id = session_ref and session_ref.current_frame() or nil
  if frame_id == nil then complete(); return end
  row.gen_at_issue = gen
  require("dap").session():request("evaluate", {
    expression = row.expr,
    frameId    = frame_id,
    context    = "watch",
  }, function(err, body)
    complete()
    if gen ~= generation then return end
    if state.rows[i] == nil or state.rows[i].expr ~= row.expr then
      -- The watch slot was removed or edited under us; drop silently.
      return
    end
    if err then
      state.rows[i].error  = tostring(err)
      state.rows[i].result = nil
    else
      state.rows[i].result = body
      state.rows[i].error  = nil
    end
    request_redraw()
  end)
end

---Issue one `variables` request for `variables_reference`. Used for both
---initial child fetch on `expand` and paged follow-ups via `load-more`.
---@param variables_reference integer
---@param gen integer
---@param opts { start: integer, count: integer, total: integer|nil, append: boolean }
local function issue_variables(variables_reference, gen, opts)
  require("dap").session():request("variables", {
    variablesReference = variables_reference,
    start              = opts.start,
    count              = opts.count,
  }, function(err, body)
    complete()
    if gen ~= generation then return end
    if err then
      state.children_meta[variables_reference] = state.children_meta[variables_reference] or {}
      state.children_meta[variables_reference].error = tostring(err)
      request_redraw()
      return
    end
    if not body or not body.variables then return end
    if opts.append then
      local existing = state.variables_by_ref[variables_reference] or {}
      for _, v in ipairs(body.variables) do existing[#existing + 1] = v end
      state.variables_by_ref[variables_reference] = existing
    else
      state.variables_by_ref[variables_reference] = body.variables
    end
    local items = state.variables_by_ref[variables_reference]
    local total = opts.total
    local has_more
    if total ~= nil then
      has_more = #items < total
    else
      has_more = #body.variables == opts.count and opts.count > 0
    end
    state.children_meta[variables_reference] = {
      next_offset = #items,
      total       = total,
      has_more    = has_more,
      error       = nil,
    }
    request_redraw()
  end)
end

local function build_variables_task(variables_reference, gen, total)
  return {
    gen   = gen,
    ref   = variables_reference,
    kind  = "variables",
    issue = function()
      issue_variables(variables_reference, gen, {
        start = 0, count = page_size(), total = total, append = false,
      })
    end,
  }
end

local function build_paging_task(variables_reference, start, gen, total)
  return {
    gen   = gen,
    ref   = variables_reference,
    kind  = "page",
    issue = function()
      issue_variables(variables_reference, gen, {
        start  = start,
        count  = page_size(),
        total  = total,
        append = true,
      })
    end,
  }
end

-- ─── Public scheduler entry points ────────────────────────────────────────

---Enqueue one `evaluate` per watch slot. Drains serially.
function M.request_initial_evaluates()
  local gen = generation
  local epoch = mount_epoch
  -- Capture the slot indices NOW so a late list mutation doesn't change
  -- which slots get evaluated for this generation.
  local n = #state.watches
  vim.schedule(function()
    if mount_epoch ~= epoch then return end
    if gen ~= generation then return end
    for i = 1, n do
      enqueue({
        gen          = gen,
        watch_index  = i,
        kind         = "evaluate",
        issue        = function() issue_evaluate(i, gen) end,
      })
    end
  end)
end

---Issue exactly one evaluate for the watch at index `i` (used by §10
---list-mutation actions immediately after appending or editing).
---@param i integer
function M.request_evaluate_for(i)
  local gen = generation
  local epoch = mount_epoch
  vim.schedule(function()
    if mount_epoch ~= epoch then return end
    if gen ~= generation then return end
    if state.rows[i] == nil then return end
    enqueue({
      gen         = gen,
      watch_index = i,
      kind        = "evaluate",
      issue       = function() issue_evaluate(i, gen) end,
    })
  end)
end

---Expand a child variable row inside an expanded watch tree. When the
---row is the top-level watch row whose evaluate result includes a
---`variablesReference > 0`, this fetches the first page of children.
---For child rows (regular Variable shapes inside variables_by_ref) it
---marks them expanded and enqueues the fetch if not already loaded.
---@param node table|nil
function M.expand_node(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  if state.expanded[ref] and state.variables_by_ref[ref] ~= nil then return end
  state.expanded[ref] = true
  if state.variables_by_ref[ref] == nil and not ref_already_busy(ref) then
    enqueue(build_variables_task(ref, generation, node.indexedVariables))
  else
    request_redraw()
  end
end

---@param node table|nil
function M.collapse_node(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  if state.expanded[ref] then
    state.expanded[ref] = nil
    request_redraw()
  end
end

---Recursively expand `node` and all already-fetched descendants.
---@param node table|nil
function M.expand_all_children(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  state.expanded[ref] = true
  local children = state.variables_by_ref[ref]
  if children then
    for _, child in ipairs(children) do
      M.expand_all_children(child)
    end
  end
  request_redraw()
end

---Recursively collapse `node` and all already-fetched descendants.
---@param node table|nil
function M.collapse_all_children(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  state.expanded[ref] = nil
  local children = state.variables_by_ref[ref]
  if children then
    for _, child in ipairs(children) do
      M.collapse_all_children(child)
    end
  end
  request_redraw()
end

---@param node { variablesReference: integer, total: integer|nil }|nil
function M.load_more(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  local meta = state.children_meta[ref]
  if not meta or not meta.has_more then return end
  if ref_already_busy(ref) then return end
  enqueue(build_paging_task(ref, meta.next_offset, generation, meta.total))
end

---Retry a failed evaluate or variables request.
---For top-level watch rows: `node.__watch_index` carries the slot index.
---For child rows: `node.variablesReference` carries the failed ref.
---@param node table|nil
function M.retry(node)
  if node == nil then return end
  if type(node.__watch_index) == "number" then
    local i = node.__watch_index
    if state.rows[i] == nil then return end
    state.rows[i].error = nil
    M.bump_generation()
    M.request_evaluate_for(i)
    return
  end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  local meta = state.children_meta[ref]
  if meta then meta.error = nil end
  if meta and meta.next_offset and meta.next_offset > 0 then
    enqueue(build_paging_task(ref, meta.next_offset, generation, meta.total or node.total))
  else
    enqueue(build_variables_task(ref, generation, node.total))
  end
end

-- ─── Session-event handler (§5) ───────────────────────────────────────────

---@param event { kind: string }
function M.on_session_event(event)
  local kind = event.kind

  if kind == "stopped" or kind == "frame_changed" then
    M.bump_generation()
    -- §5.6: discard child-tree state on frame_changed (a new frame's
    -- references are no longer the prior frame's references).
    state.variables_by_ref = {}
    state.children_meta    = {}
    state.expanded         = {}
    -- Clear per-row error / result so the new evaluate starts fresh; the
    -- ROWS themselves stay (the watch list is user-owned).
    for i, row in ipairs(state.rows) do
      row.result = nil
      row.error  = nil
      row.gen_at_issue = nil
      state.rows[i] = row
    end
    state.greyed = false
    local frame_id = session_ref and session_ref.current_frame() or nil
    if frame_id == nil then
      state.render = "session-pending"
      request_redraw()
      return
    end
    if #state.watches == 0 then
      state.render = "no-data"
      request_redraw()
      return
    end
    state.render = "tree"
    request_redraw()
    M.request_initial_evaluates()

  elseif kind == "continued" then
    M.bump_generation()
    if #state.rows == 0 then
      state.render = "no-data"
      state.greyed = false
    else
      state.greyed = true
      state.render = "tree"
    end
    request_redraw()

  elseif kind == "session_terminated" then
    M.bump_generation()
    state.variables_by_ref = {}
    state.children_meta    = {}
    state.expanded         = {}
    local clear = config_ref and config_ref.clear_on_terminate
    if clear then
      -- Drop result/error so the renderer falls back to em-dash placeholders.
      for _, row in ipairs(state.rows) do
        row.result = nil
        row.error  = nil
      end
      state.greyed = false
      state.render = "no-session"
    else
      -- Keep the last result but mark greyed so the renderer fades it.
      state.greyed = true
      state.render = "tree"
    end
    request_redraw()
  end
  -- All other event kinds (`session_started`, `output`, `thread_changed`,
  -- `focus_changed`, `adapter_failed`, `attach_failed`) are intentional
  -- no-ops per spec.
end

-- ─── Viewport-aware fetch (§6.2/§6.3) ─────────────────────────────────────

function M._set_paging_rows(rows)
  paging_rows = rows or {}
end

function M.recompute_window_of_interest(ctx)
  if ctx == nil or ctx.win == nil then return end
  local win = ctx.win
  if not vim.api.nvim_win_is_valid(win) then return end
  if next(paging_rows) == nil then return end
  local w0 = vim.fn.line("w0", win)
  local wL = vim.fn.line("w$", win)
  local cur = vim.api.nvim_win_get_cursor(win)[1]
  local la  = (config_ref and config_ref.lookahead) or 16
  local lo  = math.min(w0, math.max(1, cur - la))
  local hi  = math.max(wL, cur + la)
  for lnum, info in pairs(paging_rows) do
    if lnum >= lo and lnum <= hi then
      local ref = info.ref
      if type(ref) == "number" and ref > 0 and not ref_already_busy(ref) then
        local meta = state.children_meta[ref]
        if meta and meta.has_more then
          enqueue(build_paging_task(ref, meta.next_offset, generation, meta.total or info.total))
        end
      end
    end
  end
end

-- ─── Test introspection ───────────────────────────────────────────────────

function M._queue_depth()
  return #pending, in_flight ~= nil
end

---Clear fetch/render scratch state at unmount, preserving the user-curated
---watch list (`state.watches`). Used by views/watches/init.lua on_unmount so
---the expressions survive panel close→reopen.
function M.clear_transient()
  mount_epoch = mount_epoch + 1
  generation = 0
  state.rows = {}
  state.variables_by_ref = {}
  state.children_meta = {}
  state.expanded = {}
  state.render = "no-session"
  state.greyed = false
  state.source_win = nil
  pending = {}
  in_flight = nil
  paging_rows = {}
end

---PRIVATE. Test-only / full reset (also drops the watch list).
function M._reset()
  M.clear_transient()
  state.watches = {}
end

return M
