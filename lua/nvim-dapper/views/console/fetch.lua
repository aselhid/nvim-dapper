--- Fetch scheduler, DAP request handlers, and behavioural state for the
--- console view. Composes with the entries store.
---
--- Owns:
---   * the monotonic generation counter (bumped on session events + clear-console)
---   * the single-in-flight DAP request queue (evaluate + variables, serial)
---   * per-entry frame/session capture for stale-response rejection
---   * history ring buffer
---   * `clear_on_terminate` semantics applied to the merged entry list
---
--- Reads/writes the entry vector through `nvim-dapper.views.console.entries`.

local entries_mod = require("nvim-dapper.views.console.entries")

local M = {}

-- ─── External refs (injected by init.lua at on_mount) ───────────────────────

local panel_ref   = nil
local session_ref = nil
local config_ref  = nil
local view_id     = "console"

function M._inject(refs)
  panel_ref   = refs.panel   or panel_ref
  session_ref = refs.session or session_ref
  config_ref  = refs.config  or config_ref
  if config_ref and config_ref.max_entries then
    entries_mod.set_max_entries(config_ref.max_entries)
  end
end

function M._clear_refs()
  panel_ref   = nil
  session_ref = nil
  config_ref  = nil
end

-- ─── Generation counter & queue ─────────────────────────────────────────────

local generation = 0
local pending    = {}
local in_flight  = nil

function M.bump_generation()
  generation = generation + 1
  pending = {}
  return generation
end

function M.current_generation() return generation end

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

-- ─── Redraw + paging size ───────────────────────────────────────────────────

local function request_redraw()
  if panel_ref then panel_ref.request_redraw(view_id) end
end

local function page_size()
  return (config_ref and config_ref.page_size) or 100
end

-- ─── DAP issuers ────────────────────────────────────────────────────────────

local function issue_evaluate(entry_id, expr, frame_id, session_id, gen)
  require("dap").session():request("evaluate", {
    expression = expr,
    frameId    = frame_id,
    context    = "repl",
  }, function(err, body)
    complete()
    if gen ~= generation then return end
    local entry = entries_mod.get(entry_id)
    if entry == nil then return end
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
    local entry = entries_mod.get(entry_id)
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

---Submit an expression. Returns the new entry id or nil on no-op.
---@param expr string
---@return integer|nil
function M.submit(expr)
  if type(expr) ~= "string" or vim.trim(expr) == "" then return nil end
  local sess = session_ref and session_ref.current_session()
  if sess == nil then
    vim.notify("[nvim-dapper] Console: no active session", vim.log.levels.WARN)
    return nil
  end
  if not (session_ref and session_ref.is_paused()) then
    vim.notify("[nvim-dapper] Console: session running", vim.log.levels.WARN)
    return nil
  end
  local frame_id   = session_ref.current_frame()
  local session_id = sess
  local gen        = generation

  local entry = entries_mod.append_repl(expr, frame_id, session_id, gen)
  local entry_id = entry.id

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

function M.expand_node(entry_id, variables_reference, indexed_variables)
  local entry = entries_mod.get(entry_id)
  if entry == nil then return end
  if entry.expanded[variables_reference] and entry.variables_by_ref[variables_reference] ~= nil then
    request_redraw(); return
  end
  entry.expanded[variables_reference] = true
  for _, t in ipairs(pending) do
    if t.ref == variables_reference and t.entry_id == entry_id then return end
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

function M.collapse_node(entry_id, variables_reference)
  local entry = entries_mod.get(entry_id)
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

function M.expand_all_children(node)
  if node == nil then return end
  local entry_id = node.__entry_id
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 or entry_id == nil then return end
  local entry = entries_mod.get(entry_id)
  if entry == nil then return end
  expand_ref_recursive(entry, ref)
  request_redraw()
end

function M.collapse_all_children(node)
  if node == nil then return end
  local entry_id = node.__entry_id
  local ref = node.variablesReference
  if type(ref) ~= "number" or ref <= 0 or entry_id == nil then return end
  local entry = entries_mod.get(entry_id)
  if entry == nil then return end
  collapse_ref_recursive(entry, ref)
  request_redraw()
end

function M.load_more(entry_id, variables_reference)
  local entry = entries_mod.get(entry_id)
  if entry == nil then return end
  local meta = entry.children_meta[variables_reference]
  if not meta or not meta.has_more then return end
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

function M.retry(entry_id, variables_reference)
  local entry = entries_mod.get(entry_id)
  if entry == nil then
    vim.notify("[nvim-dapper] Console: retry: entry no longer present", vim.log.levels.WARN)
    return
  end
  if variables_reference then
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
    if entry.session_id ~= (session_ref and session_ref.current_session()) then
      vim.notify("[nvim-dapper] Console: retry: original session no longer active", vim.log.levels.WARN)
      return
    end
    entry.error  = nil
    entry.result = nil
    local gen = generation
    local frame_id   = entry.frame_id
    local session_id = entry.session_id
    local eid        = entry_id
    enqueue({
      gen      = gen,
      kind     = "evaluate",
      entry_id = eid,
      issue    = function()
        issue_evaluate(eid, entry.expr, frame_id, session_id, gen)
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
    entries_mod.clear()
    entries_mod.set_prompt_state("active")
    request_redraw()

  elseif kind == "stopped" then
    M.bump_generation()
    entries_mod.set_prompt_state("active")
    request_redraw()

  elseif kind == "continued" then
    M.bump_generation()
    entries_mod.set_prompt_state("running")
    request_redraw()

  elseif kind == "session_terminated" then
    local terminated_id = event.session_id
    local focused_id    = session_ref and session_ref.current_session()
    local replaced = terminated_id ~= nil
                  and focused_id ~= nil
                  and terminated_id ~= focused_id
    if not replaced then
      M.bump_generation()
      entries_mod.set_prompt_state("no-session")
      if config_ref and config_ref.clear_on_terminate then
        entries_mod.clear()
      end
    end
    request_redraw()

  elseif kind == "output" then
    local category = event.reason or "console"
    if not (config_ref and config_ref.show_categories[category]) then return end
    local text = event.text or ""
    local segs = vim.split(text, "\n", { plain = true })
    if segs[#segs] == "" then table.remove(segs) end
    for _, seg in ipairs(segs) do
      if seg ~= "" then
        entries_mod.append_output(category, seg, event.source, event.line, event.column)
      end
    end
    request_redraw()
  end
end

-- ─── History ring ────────────────────────────────────────────────────────────

local history     = {}
local history_ptr = 0

local function history_size_cfg()
  return (config_ref and config_ref.history_size) or 100
end

function M.history_push(expr)
  history[#history + 1] = expr
  while #history > history_size_cfg() do
    table.remove(history, 1)
  end
  history_ptr = 0
end

function M.recall_previous()
  if #history == 0 then return "" end
  if history_ptr < #history then
    history_ptr = history_ptr + 1
  end
  return history[#history - history_ptr + 1]
end

function M.recall_next()
  if history_ptr <= 0 then return nil end
  history_ptr = history_ptr - 1
  if history_ptr == 0 then return "" end
  return history[#history - history_ptr + 1]
end

function M.reset_history_ptr() history_ptr = 0 end

-- ─── Clear ───────────────────────────────────────────────────────────────────

function M.clear_console()
  M.bump_generation()
  entries_mod.clear()
  request_redraw()
end

-- ─── Snapshot pass-through ──────────────────────────────────────────────────

function M.snapshot() return entries_mod.snapshot() end

function M.set_prompt_text(t) entries_mod.set_prompt_text(t) end
function M._set_prompt_state(s) entries_mod.set_prompt_state(s) end

-- ─── Test introspection ─────────────────────────────────────────────────────

function M._queue_depth() return #pending, in_flight ~= nil end
function M._entries()  return entries_mod.list() end
function M._history()  return history end

-- ─── Reset (test-only) ───────────────────────────────────────────────────────

function M._reset()
  generation = 0
  pending    = {}
  in_flight  = nil
  history    = {}
  history_ptr = 0
  panel_ref   = nil
  session_ref = nil
  config_ref  = nil
  entries_mod._reset()
end

return M
