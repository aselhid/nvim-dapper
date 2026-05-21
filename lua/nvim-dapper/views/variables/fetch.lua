--- Fetch scheduler + lazy/viewport-aware policy for the variables view.
---
--- This module owns the request lifecycle:
---   - serial fetch queue: at most one DAP request in flight; pending
---     requests drain FIFO on response or failure (spec §6.1, §6.9).
---   - generation counter: every handled event bumps it; every request is
---     stamped at issue time; stale responses are dropped (§5.10).
---   - lazy fetch policy: only scopes (and only non-expensive ones) are
---     auto-fetched on `stopped`; variables-of-variables (`variablesReference
---     > 0` on a child row) are fetched only when the user expands the row.
---
--- All DAP requests are issued through `vim.schedule` from inside the
--- session-event handler so the session-manager dispatch loop is never
--- blocked. All session-state reads (frame id, active session) go through
--- the session-manager pull accessors — `event.data` is never read here,
--- by design (the `event-data` lint rule rejects any read).
---
--- The window-of-interest debounce (§6.2/§6.3) is implemented as a
--- post-render and trailing-edge recompute: tree.render_tree publishes a
--- `paging_rows` map (line number → { ref, total }) via
--- `M._set_paging_rows`; `M.recompute_window_of_interest({ win = panel_win })`
--- computes WoI = (panel-window visible rows) ∪ (cursor ± lookahead) and
--- enqueues one paging task per affordance row whose line falls inside
--- the WoI. §D4: lookahead does NOT recurse into unexpanded children —
--- only Load-more affordances of already-expanded refs are touched.

local M = {}

-- ─── External references (injected by init.lua at on_mount) ────────────────

---@type table|nil
local panel_ref = nil
---@type table|nil
local session_ref = nil
---@type table|nil
local config_ref = nil
local view_id = "variables"

function M._inject(refs)
  panel_ref   = refs.panel   or panel_ref
  session_ref = refs.session or session_ref
  config_ref  = refs.config  or config_ref
end

-- ─── Generation counter & serial queue ────────────────────────────────────

local generation = 0

---Mount epoch — bumped exactly once per `_reset()` (which is called both
---by the test surface and by `init.lua`'s `on_unmount`). The scheduled
---enqueue in `request_initial_scopes` captures the epoch at schedule
---time and skips the enqueue if the epoch has since advanced. This
---blocks a `vim.schedule` callback that was queued before unmount from
---issuing a DAP request against a torn-down view, without disturbing the
---in-burst burst-of-N behaviour (epoch unchanged across bumped
---generations, so all queued tasks still enqueue and the in-flight
---response handler's gen check drops the stale ones at response time).
local mount_epoch = 0

---@class dapper.variables.FetchTask
---@field issue fun()
---@field gen integer

---@type dapper.variables.FetchTask[]
local pending = {}
---@type dapper.variables.FetchTask|nil
local in_flight = nil

---@type table<integer, { ref: integer, total: integer|nil }>  populated by tree
local paging_rows = {}

---Return true if a task targeting `ref` is currently in flight or queued.
---Used by the viewport recompute (§6.2/§6.3) to avoid double-enqueueing.
---@param ref integer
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
  -- in-flight task is left alone — its response will be filtered out by
  -- the per-task generation stamp on the response callback. This keeps
  -- a burst of stopped events from queuing N redundant DAP round-trips.
  pending = {}
  return generation
end

function M.current_generation()
  return generation
end

-- ─── Tree state snapshot ───────────────────────────────────────────────────

local state = {
  focused_frame_id = nil,
  ---@type table[]|nil
  scopes = nil,
  ---@type table<integer, table[]>
  variables_by_ref = {},
  ---@type table<integer, { next_offset: integer, total: integer|nil, has_more: boolean, error: string|nil }>
  children_meta = {},
  ---@type table<integer, boolean>
  expanded = {},
  ---@type table<string, boolean>  -- spec §10: structural-path keys (e.g. "Locals/obj/inner")
  --                               -- captured on stopped at the same frame, used by section-10 logic.
  remembered_paths = {},
  greyed = false,
  ---@type "no-session"|"session-pending"|"loading"|"tree"
  render = "no-session",
  ---@type integer|nil  the previous (paused, non-panel) source window
  source_win = nil,
  ---@type string|nil   error from the most recent scopes request, if any
  scopes_error = nil,
}

function M.snapshot()
  return state
end

local function request_redraw()
  if panel_ref then panel_ref.request_redraw(view_id) end
end

local function eager_window()
  return (config_ref and config_ref.eager_window) or 32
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

---@param task dapper.variables.FetchTask
local function enqueue(task)
  pending[#pending + 1] = task
  drain()
end

-- ─── Request builders ──────────────────────────────────────────────────────

---Issue one `variables` request for `variables_reference`. The response
---callback is guarded by the per-task `gen` stamp captured at enqueue
---time: a response whose generation no longer matches `M.current_generation()`
---is dropped (no state mutation, no redraw).
---
---The DAP call is written as one expression — `require("dap").session():request(...)`
---— because the dap-isolation lint allows exactly that shape from view
---files and nothing else.
---@param variables_reference integer
---@param gen integer
---@param opts { start: integer, count: integer, total: integer|nil, append: boolean, eager: boolean|nil }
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
    -- §8.1: synthetic "Load more" appears when the parent declares more
    -- children than we've fetched so far. When the parent's total is
    -- unknown we treat a full page (#new == requested count) as a hint
    -- that more may exist.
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
    -- §7.2: lazy variables don't count toward the eager window. After an
    -- eager fetch, if some of the returned children are lazy AND more
    -- remain in the parent, enqueue exactly one follow-up paging request
    -- sized to refill the missing non-lazy slots. The follow-up is itself
    -- tagged eager so the loop continues if the next slice also returns
    -- lazies; it terminates when either eager_window non-lazies have
    -- landed or the parent is exhausted.
    if opts.eager and has_more then
      local n_non_lazy = 0
      for _, v in ipairs(items) do
        if not (v.presentationHint and v.presentationHint.lazy) then
          n_non_lazy = n_non_lazy + 1
        end
      end
      local target = eager_window()
      if n_non_lazy < target then
        local need = target - n_non_lazy
        enqueue({
          gen   = gen,
          ref   = variables_reference,
          issue = function()
            issue_variables(variables_reference, gen, {
              start  = #items,
              count  = need,
              total  = total,
              append = true,
              eager  = true,
            })
          end,
        })
      end
    end
    -- §10.2: if this is the first page of a scope/var we just fetched
    -- and there are remembered expansion paths, re-expand the matching
    -- rows now that their parent's children are visible.
    if not opts.append and next(state.remembered_paths) ~= nil then
      M._restore_paths()
    end
    request_redraw()
  end)
end

---Build the initial-page task: start=0, count=eager_window. Tagged eager
---so the §7.2 lazy-exclusion carve-out kicks in if lazies turn up.
---@param variables_reference integer
---@param gen integer
---@param total integer|nil  the parent's indexedVariables, if known
local function build_variables_task(variables_reference, gen, total)
  return {
    gen   = gen,
    ref   = variables_reference,
    issue = function()
      issue_variables(variables_reference, gen, {
        start = 0, count = eager_window(), total = total, append = false, eager = true,
      })
    end,
  }
end

---Build a paging task: start=next_offset, count=page_size, appends.
---@param variables_reference integer
---@param start integer
---@param gen integer
---@param total integer|nil
local function build_paging_task(variables_reference, start, gen, total)
  return {
    gen   = gen,
    ref   = variables_reference,
    issue = function()
      issue_variables(variables_reference, gen, {
        start = start,
        count = (config_ref and config_ref.page_size) or 100,
        total = total,
        append = true,
      })
    end,
  }
end

---@param frame_id integer
---@param gen integer
local function issue_scopes(frame_id, gen)
  require("dap").session():request("scopes", { frameId = frame_id }, function(err, body)
    complete()
    if gen ~= generation then return end
    if err then
      state.scopes_error = tostring(err)
      state.render = "tree"  -- error row lives inside the tree view
      request_redraw()
      return
    end
    if not body or not body.scopes then return end
    state.scopes_error = nil
    state.scopes = body.scopes
    state.variables_by_ref = {}
    state.children_meta = {}
    state.expanded = {}
    state.render = "tree"
    -- §6.4: do NOT auto-fetch expensive scopes.
    -- §6.6: do NOT recurse into variables' own children.
    for _, scope in ipairs(body.scopes) do
      if not scope.expensive and scope.variablesReference and scope.variablesReference > 0 then
        state.expanded[scope.variablesReference] = true
        enqueue(build_variables_task(scope.variablesReference, gen, scope.indexedVariables))
      end
    end
    request_redraw()
  end)
end

---@param frame_id integer
function M.request_initial_scopes(frame_id)
  local gen = generation
  local epoch = mount_epoch
  -- Stamp the focused frame here so a re-stop at the same frame (via
  -- the session handler) can correctly detect "same frame" and capture
  -- the expansion paths (§10.2).
  state.focused_frame_id = frame_id
  vim.schedule(function()
    -- Skip if the view was unmounted between schedule and fire — the
    -- mount epoch bumps once per `_reset()`. Otherwise we'd hit a
    -- torn-down view (no panel, possibly no dap stub) post-unmount.
    if mount_epoch ~= epoch then return end
    pcall(function()
      enqueue({
        gen   = gen,
        ref   = nil,  -- scopes request, no ref dedup key
        issue = function() issue_scopes(frame_id, gen) end,
      })
    end)
  end)
end

-- ─── Expand / collapse actions (spec §6.5, §6.7) ───────────────────────────

---Mark `node` as expanded. If its `variablesReference > 0` and the children
---have not yet been fetched for the current generation, enqueue exactly one
---`variables` request for it. Idempotent: re-expanding an already-fetched
---node is a no-op (no duplicate request, no redraw flicker).
---@param node { variablesReference: integer }|nil
function M.expand_node(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  if state.expanded[ref] and state.variables_by_ref[ref] ~= nil then
    return  -- already expanded and fetched
  end
  state.expanded[ref] = true
  if state.variables_by_ref[ref] == nil then
    -- node.indexedVariables (if present) lets us decide "Load more" later.
    enqueue(build_variables_task(ref, generation, node.indexedVariables))
  else
    request_redraw()
  end
end

---@param node { variablesReference: integer }|nil
function M.collapse_node(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  -- Use `false` (not nil) so scopes that default to expanded (i.e.
  -- non-expensive scopes, whose `expanded[ref]` is nil at first render)
  -- can be distinguished from the user-collapsed state. The tree
  -- renderer reads this as: true → expanded, false → collapsed,
  -- nil → use `expensive` flag as the default. Variables read this
  -- as truthy/falsy unchanged, so behavior there is the same as before.
  if state.expanded[ref] ~= false then
    state.expanded[ref] = false
    request_redraw()
  end
end

---Recursively expand `node` and all already-fetched descendants. Unfetched
---subtrees are not recursed into (they have no children in state yet).
---@param node { variablesReference: integer }|nil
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
---@param node { variablesReference: integer }|nil
function M.collapse_all_children(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  state.expanded[ref] = false
  local children = state.variables_by_ref[ref]
  if children then
    for _, child in ipairs(children) do
      M.collapse_all_children(child)
    end
  end
  request_redraw()
end

-- ─── Session-event handler ─────────────────────────────────────────────────

---@param event dapper.SessionEvent
function M.on_session_event(event)
  local kind = event.kind

  if kind == "stopped" or kind == "frame_changed" then
    local frame_id = session_ref and session_ref.current_frame() or nil
    -- §10.1/§10.2: remember expansion paths if we are about to re-fetch
    -- the SAME frame. On a different frame, drop remembered paths so the
    -- new tree starts fully collapsed (§10.3).
    if frame_id ~= nil and frame_id == state.focused_frame_id and state.scopes ~= nil then
      state.remembered_paths = M._capture_paths()
    else
      state.remembered_paths = {}
    end

    M.bump_generation()
    state.scopes = nil
    state.variables_by_ref = {}
    state.children_meta = {}
    state.expanded = {}
    state.scopes_error = nil
    state.greyed = false

    if frame_id == nil then
      state.focused_frame_id = nil
      state.render = "session-pending"
      request_redraw()
      return
    end

    state.focused_frame_id = frame_id
    state.render = "loading"
    request_redraw()
    M.request_initial_scopes(frame_id)

  elseif kind == "continued" then
    M.bump_generation()
    if state.scopes == nil then
      state.render = "session-pending"
      state.greyed = false
    else
      state.greyed = true
      state.render = "tree"
    end
    request_redraw()

  elseif kind == "session_terminated" then
    M.bump_generation()
    state.scopes = nil
    state.variables_by_ref = {}
    state.expanded = {}
    state.focused_frame_id = nil
    state.greyed = false
    state.render = "no-session"
    request_redraw()
  end
end

-- ─── Paging (§8) and retry (§9) ────────────────────────────────────────────

---Issue one paged `variables` request for the given parent reference.
---The new variables are appended to the existing list; the meta entry is
---updated to drop the "has_more" flag when the final page completes.
---@param node { variablesReference: integer, total: integer|nil }|nil
function M.load_more(node)
  if node == nil then return end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  local meta = state.children_meta[ref]
  if not meta or not meta.has_more then return end
  enqueue(build_paging_task(ref, meta.next_offset, generation, meta.total))
end

---Retry a failed scopes or scope-children request. If `node` is nil the
---failure was at the scopes level → re-issue scopes for the current frame.
---Otherwise re-issue variables for the node's reference, resuming from
---the last successful page so already-loaded children are preserved.
---@param node { variablesReference: integer, total: integer|nil }|nil
function M.retry(node)
  if node == nil then
    -- Retry scopes for the current frame.
    if state.focused_frame_id == nil then return end
    state.scopes_error = nil
    M.bump_generation()
    state.render = "loading"
    request_redraw()
    M.request_initial_scopes(state.focused_frame_id)
    return
  end
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 then return end
  local meta = state.children_meta[ref]
  if meta then meta.error = nil end
  -- §8 paged-retry: if pages already landed before this failure (i.e.
  -- next_offset > 0), build a paging task that resumes from `next_offset`
  -- instead of restarting from page 0 — restarting would replace already-
  -- loaded children with the eager-window slice and lose user state.
  if meta and meta.next_offset and meta.next_offset > 0 then
    local total = meta.total or node.total
    enqueue(build_paging_task(ref, meta.next_offset, generation, total))
  else
    enqueue(build_variables_task(ref, generation, node.total))
  end
end

-- ─── Viewport-aware fetch (§6.2/§6.3) ────────────────────────────────────

---PRIVATE. Called by `init.lua`'s `render` after each tree render with the
---row→paging-ref map produced by `tree.render_tree`. Replaces the old map
---wholesale — stale affordance rows from the previous render must not
---trigger fetches against the new buffer state.
---@param rows table<integer, { ref: integer, total: integer|nil }>|nil
function M._set_paging_rows(rows)
  paging_rows = rows or {}
end

---Compute the viewport window-of-interest and enqueue paging tasks for
---any Load-more affordance row that falls inside it. Lookahead does NOT
---recurse into unexpanded children (§D4): only refs that have already
---been expanded and have a paging affordance qualify, because those are
---the only entries `paging_rows` contains.
---
---Idempotent and safe to call after every render: refs with an in-flight
---or queued task are skipped via `ref_already_busy`.
---@param ctx { win: integer|nil }|nil
function M.recompute_window_of_interest(ctx)
  if ctx == nil or ctx.win == nil then return end
  local win = ctx.win
  if not vim.api.nvim_win_is_valid(win) then return end
  if next(paging_rows) == nil then return end

  -- Visible rows on the panel window.
  local w0 = vim.fn.line("w0", win)
  local wL = vim.fn.line("w$", win)
  -- Lookahead band around the cursor.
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

-- ─── Expansion preservation (§10) ─────────────────────────────────────────
--
-- Paths are structural identities of the form
--   "<scope_name>/<child_name>/<grandchild_name>/..."
-- captured at the moment a stopped-on-same-frame event arrives, then
-- restored against the freshly fetched tree. Name collisions within a
-- parent fall back to positional match (path includes the child index
-- when names repeat).

---Walk the current snapshot and return the set of currently expanded
---paths. Only refs that are present in `state.expanded` AND have an
---identifiable path are recorded.
---@return table<string, true>
function M._capture_paths()
  local out = {}
  if not state.scopes then return out end
  ---@param items table[]
  ---@param prefix string
  local function walk(items, prefix)
    if items == nil then return end
    -- Detect duplicate names in this level so positional disambiguation
    -- is recorded for paths in the colliding rows.
    local name_count = {}
    for _, it in ipairs(items) do
      name_count[it.name or "?"] = (name_count[it.name or "?"] or 0) + 1
    end
    for idx, it in ipairs(items) do
      local name = it.name or "?"
      local segment = name
      if name_count[name] > 1 then
        segment = name .. "#" .. idx
      end
      local path = prefix == "" and segment or (prefix .. "/" .. segment)
      local ref = it.variablesReference
      if type(ref) == "number" and ref > 0 and state.expanded[ref] then
        out[path] = true
        walk(state.variables_by_ref[ref], path)
      end
    end
  end
  for _, scope in ipairs(state.scopes) do
    if scope.variablesReference and state.expanded[scope.variablesReference] then
      out[scope.name or "?"] = true
      walk(state.variables_by_ref[scope.variablesReference], scope.name or "?")
    end
  end
  return out
end

---Given the remembered paths, walk the just-fetched tree and re-expand
---rows whose structural path matches. Re-expansion enqueues a fetch
---when the children haven't been loaded yet — preserving the
---logical-state contract from §10.2.
---
---The walk only descends into refs that ARE remembered + fetched, so a
---deep-but-collapsed branch never triggers a fetch storm.
function M._restore_paths()
  if next(state.remembered_paths) == nil then return end
  if not state.scopes then return end
  local function visit(items, prefix)
    if items == nil then return end
    local name_count = {}
    for _, it in ipairs(items) do
      name_count[it.name or "?"] = (name_count[it.name or "?"] or 0) + 1
    end
    for idx, it in ipairs(items) do
      local name = it.name or "?"
      local segment = name_count[name] > 1 and (name .. "#" .. idx) or name
      local path = prefix == "" and segment or (prefix .. "/" .. segment)
      local ref = it.variablesReference
      if type(ref) == "number" and ref > 0 and state.remembered_paths[path] then
        if state.variables_by_ref[ref] == nil then
          state.expanded[ref] = true
          enqueue(build_variables_task(ref, generation, it.indexedVariables))
        else
          state.expanded[ref] = true
          visit(state.variables_by_ref[ref], path)
        end
      end
    end
  end
  for _, scope in ipairs(state.scopes) do
    if state.remembered_paths[scope.name or "?"] then
      visit(state.variables_by_ref[scope.variablesReference], scope.name or "?")
    end
  end
end

---PRIVATE. Test-only / unmount.
---
---Called by both the test surface AND by `init.lua`'s `on_unmount` so
---state never leaks across an unmount→remount. Bumping `mount_epoch`
---here is what makes the epoch-guarded scheduled enqueue in
---`request_initial_scopes` correctly drop a request that was scheduled
---before unmount: by the time `vim.schedule`'s callback fires, the
---captured epoch no longer matches and we skip the enqueue.
function M._reset()
  mount_epoch = mount_epoch + 1
  generation = 0
  state.focused_frame_id = nil
  state.scopes = nil
  state.variables_by_ref = {}
  state.children_meta = {}
  state.expanded = {}
  state.remembered_paths = {}
  state.greyed = false
  state.render = "no-session"
  state.source_win = nil
  state.scopes_error = nil
  pending = {}
  in_flight = nil
  paging_rows = {}
end

---PRIVATE. Test-only.
function M._set_render_state(s)
  state.render = s
end

---PRIVATE. Test-only: introspect the serial queue.
function M._queue_depth()
  return #pending, in_flight ~= nil
end

return M
