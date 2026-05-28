--- Breakpoints view for the nvim-dapper main panel.
---
--- Renders the currently-armed breakpoints (source breakpoints grouped by
--- source path, function breakpoints, exception filters) as a
--- collapsible, viewport-aware list. The list itself is read from the
--- session manager's accessors — the view issues no DAP request to fetch
--- the list. Three side-effecting human actions (`toggle-enabled`,
--- `remove`, `edit-condition`) call `setBreakpoints` /
--- `setFunctionBreakpoints` / the active session hierarchy's exception-
--- breakpoint helpers to mutate adapter state; per project.md §3.2 these are
--- human tools — no confirmation prompt is shown.
---
--- Sections in tasks.md:
---   1.  Scaffolding & lint surface       (this file + siblings)
---   2.  Session-manager delta            → lua/nvim-dapper/session/
---   3.  Named-action surface             → actions.lua
---   4.  Panel registration & lifecycle   (this file)
---   5.  Session-event handler            (this file)
---   6.  Lazy source-line previews        → preview.lua
---   7.  Render shape                     → tree.lua
---   8.  Expansion-state preservation     (this file)
---   9.  Side-effecting actions           (this file)
---  10.  Jump-to-source                   (this file)
---  11.  Configuration & reset hook       (this file)
---  12.  End-to-end & §3.4 enforcement    → tests/views/breakpoints/

local api = vim.api

local actions     = require("nvim-dapper.views.breakpoints.actions")
local conventions = require("nvim-dapper.views.conventions")  -- installs highlight defaults transitively
local navigation  = require("nvim-dapper.views.source_navigation")
local preview     = require("nvim-dapper.views.breakpoints.preview")
local tree        = require("nvim-dapper.views.breakpoints.tree")

local SUBSCRIBER_ID = "breakpoints-view"
local CONCERN_NAME  = "breakpoints-view"
local VIEW_ID       = "breakpoints"
local VIEW_NAME     = "Breakpoints"

local M = {}

-- ─── Lazy module accessors (re-resolved per call for the test harness) ──────

local function get_panel()    return require("nvim-dapper.panel.main") end
local function get_session()  return require("nvim-dapper.session") end
local function get_pool()     return require("nvim-dapper.extmark_pool") end

-- ─── Configuration ──────────────────────────────────────────────────────────

local CONFIG_DEFAULTS = {
  show_disabled = true,
  lookahead     = 16,
  debounce_ms   = 16,
}

local CONFIG_VALIDATORS = {
  show_disabled = function(v) return type(v) == "boolean" end,
  lookahead     = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
  debounce_ms   = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
}

local config = vim.deepcopy(CONFIG_DEFAULTS)

-- User-supplied keymap overrides for this view; pulled off `opts.keymaps`
-- in `M.setup` and consumed by `on_mount`.
local keymaps_opt = nil

local function validate_and_apply_opts(opts)
  if type(opts) ~= "table" then
    error("[nvim-dapper.views.breakpoints] setup: opts must be a table", 3)
  end
  for k in pairs(opts) do
    if CONFIG_DEFAULTS[k] == nil then
      error(string.format(
        "[nvim-dapper.views.breakpoints] setup: unknown option %q (valid keys: show_disabled, lookahead, debounce_ms)",
        tostring(k)
      ), 3)
    end
  end
  local resolved = vim.deepcopy(CONFIG_DEFAULTS)
  for k, default in pairs(CONFIG_DEFAULTS) do
    local v = opts[k]
    if v == nil then v = default end
    if not CONFIG_VALIDATORS[k](v) then
      error(string.format(
        "[nvim-dapper.views.breakpoints] setup: invalid value for %q: %s",
        k, tostring(v)
      ), 3)
    end
    resolved[k] = v
  end
  config = resolved
end

-- ─── Per-view runtime state ────────────────────────────────────────────────

---@type dapper.Namespace|nil
local namespace = nil

---@type boolean
local subscribed = false

---@type boolean
local registered = false

---@type integer|nil   previously-focused (non-panel) source window
local source_win_candidate = nil

---@type integer|nil
local debounce_timer_handle = nil

---@type integer|nil
local viewport_augroup = nil

---@type integer        monotonic generation counter (§5.4)
local generation = 0

---Expansion state. `paths` keyed by source path; `fn`/`ex` single booleans.
---@type { paths: table<string, boolean>, fn: boolean|nil, ex: boolean|nil }
local expansion = { paths = {}, fn = nil, ex = nil }

---Per-breakpoint-id error annotations from failed side-effecting requests.
---@type table<integer, string>
local errors = {}

---Per-breakpoint-id pending retry payloads.
---@type table<integer, fun()>
local retry_handlers = {}

---Currently rendered rows; populated by render() so action handlers can
---resolve cursor→row.
---@type table[]
local last_rows = {}

-- ─── §9.0 Serial side-effecting request drain ──────────────────────────────

---@type { issue: fun() }[]
local pending_requests = {}
---@type boolean
local in_flight = false

local function drain_requests()
  if in_flight then return end
  local next_req = table.remove(pending_requests, 1)
  if next_req == nil then return end
  in_flight = true
  next_req.issue()
end

---Mark the in-flight request complete and start the next.
local function complete_request()
  in_flight = false
  drain_requests()
end

---@param issue fun()
local function enqueue_request(issue)
  pending_requests[#pending_requests + 1] = { issue = issue }
  drain_requests()
end

---@param active table
---@return table
local function root_of_session(active)
  local root = active
  local seen = {}
  while type(root) == "table" and type(root.parent) == "table" and not seen[root] do
    seen[root] = true
    root = root.parent
  end
  return root
end

---@param active table
---@return table[]
local function collect_session_hierarchy(active)
  local out = {}
  local seen = {}
  local function visit(session_obj)
    if type(session_obj) ~= "table" or seen[session_obj] then return end
    seen[session_obj] = true
    out[#out + 1] = session_obj
    if type(session_obj.children) == "table" then
      for _, child in pairs(session_obj.children) do visit(child) end
    end
  end
  visit(root_of_session(active))
  return out
end

---@param active table
---@param exception_options table[]
---@return table[]
local function collect_exception_sessions(active, exception_options)
  local targets = {}
  local rejected_options = false
  for _, candidate in ipairs(collect_session_hierarchy(active)) do
    local caps = type(candidate.capabilities) == "table" and candidate.capabilities or {}
    if type(candidate.set_exception_breakpoints) == "function"
       and type(caps.exceptionBreakpointFilters) == "table" then
      if #exception_options > 0 and caps.supportsExceptionOptions ~= true then
        rejected_options = true
      else
        targets[#targets + 1] = candidate
      end
    end
  end
  if #targets == 0 then
    if rejected_options then
      error("debug adapter does not support exception options")
    end
    error("debug adapter does not support exception breakpoints")
  end
  return targets
end

-- ─── Session-state probe ────────────────────────────────────────────────────

local function has_active_session()
  local sess = get_session()
  return sess.current_session() ~= nil
end

-- ─── Render entry point ─────────────────────────────────────────────────────

---Pull breakpoint state from the session manager and re-render the buffer.
---Schedules through `vim.schedule` so it never runs inside the dispatch
---loop.
---@param buf integer
local function render_now(buf)
  assert(namespace ~= nil, "[nvim-dapper.views.breakpoints] render: namespace not allocated")
  local sess = get_session()
  local snapshot = {
    source_bps    = (sess.current_breakpoints and sess.current_breakpoints()) or {},
    fn_bps        = (sess.current_function_breakpoints and sess.current_function_breakpoints()) or {},
    ex_filters    = (sess.current_exception_filters and sess.current_exception_filters()) or {},
    expansion     = expansion,
    show_disabled = config.show_disabled,
    errors        = errors,
  }
  if #snapshot.source_bps == 0 and #snapshot.fn_bps == 0 and #snapshot.ex_filters == 0 then
    tree.render_empty_state(buf, namespace, "no-data")
    last_rows = {}
    return
  end
  last_rows = tree.render(buf, namespace, snapshot)
  -- Schedule preview reads for rows in the current window of interest.
  M._schedule_previews_for_buf(buf)
end

---@param buf integer
function M._schedule_previews_for_buf(buf)
  if not api.nvim_buf_is_valid(buf) then return end
  -- Determine window-of-interest line range.
  local win = nil
  for _, w in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_get_buf(w) == buf then win = w; break end
  end
  local lo, hi
  if win and api.nvim_win_is_valid(win) then
    local w0 = vim.fn.line("w0", win)
    local wL = vim.fn.line("w$", win)
    local cur = api.nvim_win_get_cursor(win)[1]
    local la = config.lookahead or 16
    lo = math.min(w0, math.max(1, cur - la))
    hi = math.max(wL, cur + la)
  else
    -- No window attached yet (between mount and panel.open). Schedule
    -- previews only for the first `lookahead` rows so the initial render
    -- has visible previews when the buffer is shown.
    lo = 1
    hi = (config.lookahead or 16) + 16
  end
  for i = lo, math.min(hi, #last_rows) do
    local row = last_rows[i]
    if row and row.kind == "source-bp" and row.bp.source_path then
      if not preview.has(row.bp.source_path) then
        preview.request(row.bp.source_path)
      end
    end
  end
end

-- The panel's render entry-point. Schedules through vim.schedule so the
-- buffer mutation never runs inside a session-manager dispatch loop.
local function render(buf, _ctx)
  render_now(buf)
end

local function schedule_redraw()
  if registered then
    pcall(function() get_panel().request_redraw(VIEW_ID) end)
  end
end

-- ─── §5 Session-event handler ───────────────────────────────────────────────

local function on_session_event(event)
  local kind = event and event.kind
  if kind ~= "session_started"
     and kind ~= "session_terminated"
     and kind ~= "breakpoint" then
    return
  end
  generation = generation + 1
  -- Drop any not-yet-issued requests from a superseded generation. The
  -- in-flight request is left alone — its response callback drops itself
  -- by generation comparison.
  pending_requests = {}
  vim.schedule(function() schedule_redraw() end)
end

-- ─── Highlights ─────────────────────────────────────────────────────────────

local function install_disabled_highlight()
  if not (vim and vim.cmd) then return end
  pcall(vim.cmd, "hi default link DapperBreakpointsDisabled Comment")
end

-- ─── Lifecycle ──────────────────────────────────────────────────────────────

local function on_mount(buf, _ctx)
  namespace = get_pool().concern(CONCERN_NAME)
  get_pool().track(namespace, buf)
  install_disabled_highlight()

  require("nvim-dapper.keymaps").apply_view_keymaps(buf, "breakpoints", keymaps_opt)

  -- Wire preview cache → re-render the panel when a read completes.
  preview._set_on_complete(function(_path)
    if buf and api.nvim_buf_is_valid(buf) then
      vim.schedule(schedule_redraw)
    end
  end)

  if not subscribed then
    get_session().subscribe(SUBSCRIBER_ID, function(event)
      on_session_event(event)
    end)
    subscribed = true
  end

  -- §4.9: when mounting with no active session, re-read `dap.breakpoints`
  -- so out-of-session keymap-driven arms become observable without any
  -- DAP request.
  if not has_active_session() then
    local sess = get_session()
    if sess.sync_breakpoints then pcall(sess.sync_breakpoints) end
  end
end

local function on_unmount(_buf, _ctx)
  if subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    subscribed = false
  end
  if debounce_timer_handle then
    pcall(vim.fn.timer_stop, debounce_timer_handle)
    debounce_timer_handle = nil
  end
  if viewport_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = viewport_augroup })
    viewport_augroup = nil
  end
  preview._reset()
  expansion = { paths = {}, fn = nil, ex = nil }
  errors = {}
  retry_handlers = {}
  last_rows = {}
  pending_requests = {}
  in_flight = false
  get_pool().clear(CONCERN_NAME)
  namespace = nil
end

local function stop_debounce_timer()
  if debounce_timer_handle then
    pcall(vim.fn.timer_stop, debounce_timer_handle)
    debounce_timer_handle = nil
  end
end

local function schedule_recompute(panel_win, buf)
  stop_debounce_timer()
  local delay = math.max(0, config.debounce_ms or 16)
  debounce_timer_handle = vim.fn.timer_start(delay, function()
    debounce_timer_handle = nil
    if panel_win and api.nvim_win_is_valid(panel_win) then
      M._schedule_previews_for_buf(buf)
    end
  end)
end

local function on_focus(buf, ctx)
  local panel_win = ctx.win
  local prev_win = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev_win ~= 0 and navigation.is_eligible_source_window(prev_win, panel_win) then
    source_win_candidate = prev_win
  end

  viewport_augroup = viewport_augroup
    or api.nvim_create_augroup("DapperBreakpointsViewport", { clear = true })
  api.nvim_clear_autocmds({ group = viewport_augroup })
  api.nvim_create_autocmd({ "CursorMoved", "WinScrolled" }, {
    group = viewport_augroup,
    buffer = buf,
    callback = function() schedule_recompute(ctx.win, buf) end,
  })
  schedule_recompute(ctx.win, buf)
end

local function on_blur(_buf, _ctx)
  stop_debounce_timer()
  if viewport_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = viewport_augroup })
  end
end

-- ─── §10 Jump-to-source ─────────────────────────────────────────────────────

-- ─── Action helpers ─────────────────────────────────────────────────────────

---Resolve a "row at cursor" using the rows captured by the last render and
---the cursor position in the panel buffer.
---@param ctx table
---@return table|nil
local function resolve_row(ctx)
  if not ctx then return nil end
  if ctx.row then return ctx.row end  -- explicit override used by tests
  local win = ctx.win
  if not win or not api.nvim_win_is_valid(win) then return nil end
  local line = api.nvim_win_get_cursor(win)[1]
  return last_rows[line]
end

---Build a DAP `setBreakpoints` `breakpoints` array from a list of source
---breakpoints on one path (preserving every other field).
---@param bps table[]
---@return table[]
local function build_set_bps_args(bps)
  local out = {}
  for _, bp in ipairs(bps) do
    if bp.enabled then
      local entry = { line = bp.line }
      if bp.column        ~= nil then entry.column        = bp.column end
      if bp.condition     ~= nil then entry.condition     = bp.condition end
      if bp.hit_condition ~= nil then entry.hitCondition  = bp.hit_condition end
      if bp.log_message   ~= nil then entry.logMessage    = bp.log_message end
      out[#out + 1] = entry
    end
  end
  return out
end

---@param bps table[]
local function build_set_fn_bps_args(bps)
  local out = {}
  for _, bp in ipairs(bps) do
    if bp.enabled then
      local entry = { name = bp.name }
      if bp.condition     ~= nil then entry.condition    = bp.condition end
      if bp.hit_condition ~= nil then entry.hitCondition = bp.hit_condition end
      out[#out + 1] = entry
    end
  end
  return out
end

local function dap_breakpoints_module()
  local ok, mod = pcall(require, "dap.breakpoints")
  if not ok or type(mod) ~= "table" then return nil end
  return mod
end

---@param path string|nil
---@return integer|nil
local function find_loaded_bufnr(path)
  if type(path) ~= "string" or path == "" then return nil end
  local target = vim.fn.fnamemodify(path, ":p")
  for _, bufnr in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(bufnr) then
      local ok, name = pcall(api.nvim_buf_get_name, bufnr)
      if ok and name ~= "" and vim.fn.fnamemodify(name, ":p") == target then
        return bufnr
      end
    end
  end
  return nil
end

---@param row table
local function remove_local_source_breakpoint(row)
  local mod = dap_breakpoints_module()
  if not mod or not row or not row.bp then return end

  local id = row.bp.id
  if id ~= nil and type(mod.remove_by_id) == "function" then
    local ok = pcall(mod.remove_by_id, id)
    if ok then return end
  end

  if type(mod.remove) ~= "function" then return end
  local path = row.path or row.bp.source_path
  local line = row.bp.line
  local bufnr = find_loaded_bufnr(path)
  if bufnr == nil or line == nil then return end
  pcall(mod.remove, bufnr, line)
end

---@param row table   { kind, path?, bp? }
---@param mutate fun(bp: table): table
---Issue a `setBreakpoints` request for the source-path containing `row.bp`,
---building the args by applying `mutate(bp)` to the matching bp and
---preserving all others.
local function issue_source_set(row, mutate)
  local sess = get_session()
  local bps = sess.current_breakpoints and sess.current_breakpoints() or {}
  local path = row.path or (row.bp and row.bp.source_path)
  if path == nil then return end
  local out_bps = {}
  for _, bp in ipairs(bps) do
    if bp.source_path == path then
      if bp == row.bp or (row.bp and bp.id == row.bp.id) then
        local mutated = mutate(bp)
        if mutated ~= nil then out_bps[#out_bps + 1] = mutated end
      else
        out_bps[#out_bps + 1] = bp
      end
    end
  end
  local gen = generation
  local bp_id = row.bp and row.bp.id
  enqueue_request(function()
    local ok, err = pcall(function()
      require("dap").session():request("setBreakpoints", {
        source      = { path = path },
        breakpoints = build_set_bps_args(out_bps),
      }, function(req_err, _body)
        complete_request()
        if gen ~= generation then return end
        if req_err and bp_id then
          errors[bp_id] = tostring(req_err)
          schedule_redraw()
        elseif bp_id then
          errors[bp_id] = nil
        end
      end)
    end)
    if not ok then
      complete_request()
      vim.notify(
        string.format("[nvim-dapper.views.breakpoints] setBreakpoints failed: %s", tostring(err)),
        vim.log.levels.ERROR
      )
    end
  end)
end

---@param row table  { kind = "fn-bp", bp }
local function issue_fn_set(row, mutate)
  local sess = get_session()
  local bps = sess.current_function_breakpoints and sess.current_function_breakpoints() or {}
  local out_bps = {}
  for _, bp in ipairs(bps) do
    if bp == row.bp or (row.bp and bp.id == row.bp.id) then
      local mutated = mutate(bp)
      if mutated ~= nil then out_bps[#out_bps + 1] = mutated end
    else
      out_bps[#out_bps + 1] = bp
    end
  end
  local gen = generation
  local bp_id = row.bp and row.bp.id
  enqueue_request(function()
    local ok, err = pcall(function()
      require("dap").session():request("setFunctionBreakpoints", {
        breakpoints = build_set_fn_bps_args(out_bps),
      }, function(req_err, _body)
        complete_request()
        if gen ~= generation then return end
        if req_err and bp_id then
          errors[bp_id] = tostring(req_err)
          schedule_redraw()
        elseif bp_id then
          errors[bp_id] = nil
        end
      end)
    end)
    if not ok then
      complete_request()
      vim.notify(
        string.format("[nvim-dapper.views.breakpoints] setFunctionBreakpoints failed: %s", tostring(err)),
        vim.log.levels.ERROR
      )
    end
  end)
end

---@param row table  { kind = "ex-filter", filter }
local function issue_ex_set(row, mutate)
  local sess = get_session()
  local filters = sess.current_exception_filters and sess.current_exception_filters() or {}
  local out_filters = {}
  for _, f in ipairs(filters) do
    if f == row.filter or (row.filter and f.filter_id == row.filter.filter_id) then
      local mutated = mutate(f)
      if mutated ~= nil then out_filters[#out_filters + 1] = mutated end
    else
      out_filters[#out_filters + 1] = f
    end
  end
  local ids = {}
  local exception_options = {}
  for _, f in ipairs(out_filters) do
    if f.enabled then
      ids[#ids + 1] = f.filter_id
      if type(f.condition) == "string" and f.condition ~= "" then
        exception_options[#exception_options + 1] = {
          path = { { names = { f.filter_id } } },
          breakMode = "always",
          condition = f.condition,
        }
      end
    end
  end
  local gen = generation
  enqueue_request(function()
    local completed = false
    local function finish(req_err)
      if completed then return end
      completed = true
      complete_request()
      if gen ~= generation then return end
      if req_err then
        vim.notify(
          string.format("[nvim-dapper.views.breakpoints] setExceptionBreakpoints failed: %s", tostring(req_err)),
          vim.log.levels.WARN
        )
      end
    end

    local ok, err = pcall(function()
      local active = require("dap").session()
      if not active then
        error("no active nvim-dap session")
      end
      local targets = collect_exception_sessions(active, exception_options)
      local remaining = #targets
      local first_err = nil
      local function target_done(req_err)
        if req_err and first_err == nil then first_err = req_err end
        remaining = remaining - 1
        if remaining == 0 then finish(first_err) end
      end
      for _, target in ipairs(targets) do
        local target_ok, target_err = pcall(function()
          target:set_exception_breakpoints(
            ids,
            (#exception_options > 0) and exception_options or nil,
            function(req_err, _body) target_done(req_err) end
          )
        end)
        if not target_ok then target_done(target_err) end
      end
    end)
    if not ok then
      finish()
      vim.notify(
        string.format("[nvim-dapper.views.breakpoints] setExceptionBreakpoints failed: %s", tostring(err)),
        vim.log.levels.ERROR
      )
    end
  end)
end

---@param row table
---@return "source"|"fn"|"ex"|"none"
local function row_kind(row)
  if row == nil then return "none" end
  if row.kind == "source-bp" then return "source" end
  if row.kind == "fn-bp"     then return "fn"     end
  if row.kind == "ex-filter" then return "ex"     end
  return "none"
end

-- ─── Action registration ────────────────────────────────────────────────────

local function notify_no_session()
  vim.notify(
    "[nvim-dapper.views.breakpoints] no active session — start a debug session to modify breakpoints",
    vim.log.levels.INFO
  )
end

local function register_actions()
  actions.action("expand", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil then return end
    if row.kind == "source-parent" then
      expansion.paths[row.path] = true
    elseif row.kind == "fn-parent" then expansion.fn = true
    elseif row.kind == "ex-parent" then expansion.ex = true
    else return end
    schedule_redraw()
  end)

  actions.action("collapse", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil then return end
    if row.kind == "source-parent" then
      expansion.paths[row.path] = false
    elseif row.kind == "fn-parent" then expansion.fn = false
    elseif row.kind == "ex-parent" then expansion.ex = false
    else return end
    schedule_redraw()
  end)

  -- Single-level tree: aliases for callers using a generic "all-children"
  -- keymap.
  actions.action("expand-all-children", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil then return end
    if row.kind == "source-parent" then
      expansion.paths[row.path] = true
    elseif row.kind == "fn-parent" then expansion.fn = true
    elseif row.kind == "ex-parent" then expansion.ex = true
    else return end
    schedule_redraw()
  end)

  actions.action("collapse-all-children", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil then return end
    if row.kind == "source-parent" then
      expansion.paths[row.path] = false
    elseif row.kind == "fn-parent" then expansion.fn = false
    elseif row.kind == "ex-parent" then expansion.ex = false
    else return end
    schedule_redraw()
  end)

  --- §10: jump-to-source
  actions.action("jump-to-source", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil then
      vim.notify("[nvim-dapper.views.breakpoints] jump-to-source: no row at cursor", vim.log.levels.INFO)
      return
    end
    -- §10.3: per-row-type info notify for non-jumpable rows.
    if row.kind == "source-parent"
       or row.kind == "fn-parent"
       or row.kind == "ex-parent" then
      vim.notify(
        "[nvim-dapper.views.breakpoints] jump-to-source: parent row has no source location \z
         (expand and place the cursor on a leaf)",
        vim.log.levels.INFO
      )
      return
    end
    if row.kind == "ex-filter" then
      vim.notify(
        "[nvim-dapper.views.breakpoints] jump-to-source: exception filters have no source location",
        vim.log.levels.INFO
      )
      return
    end
    if row.kind == "empty" then
      vim.notify(
        "[nvim-dapper.views.breakpoints] jump-to-source: no breakpoints to jump to",
        vim.log.levels.INFO
      )
      return
    end
    local source, line
    if row.kind == "source-bp" then
      source, line = { path = row.bp.source_path }, row.bp.line or 1
    elseif row.kind == "fn-bp" and type(row.bp.source) == "table" then
      source, line = row.bp.source, row.bp.line or 1
    end
    if source == nil or type(source.path) ~= "string" then
      -- Function breakpoint with no resolved source yet (unverified).
      vim.notify(
        "[nvim-dapper.views.breakpoints] jump-to-source: function breakpoint has no resolved source yet",
        vim.log.levels.INFO
      )
      return
    end
    local panel_win = (ctx and ctx.win) or 0
    local target = navigation.resolve_target_window(panel_win, source_win_candidate)
    navigation.open_location(target, panel_win, {
      source = source,
      line = line,
      column = 1,
      session = navigation.source_session(ctx, row.bp),
    })
  end)

  actions.action("retry", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil then return end
    local bp = row.bp or row.filter
    if bp == nil or bp.id == nil then return end
    local h = retry_handlers[bp.id]
    if h then h() end
  end)

  --- §9.1 toggle-enabled
  actions.action("toggle-enabled", function(ctx, _node)
    if not has_active_session() then notify_no_session(); return end
    local row = resolve_row(ctx)
    if row == nil then return end
    local kind = row_kind(row)
    if kind == "source" then
      issue_source_set(row, function(bp)
        local copy = vim.deepcopy(bp); copy.enabled = not bp.enabled; return copy
      end)
      if row.bp and row.bp.id then
        retry_handlers[row.bp.id] = function()
          errors[row.bp.id] = nil
          issue_source_set(row, function(bp)
            local copy = vim.deepcopy(bp); copy.enabled = not bp.enabled; return copy
          end)
        end
      end
    elseif kind == "fn" then
      issue_fn_set(row, function(bp)
        local copy = vim.deepcopy(bp); copy.enabled = not bp.enabled; return copy
      end)
    elseif kind == "ex" then
      issue_ex_set(row, function(f)
        local copy = vim.deepcopy(f); copy.enabled = not f.enabled; return copy
      end)
    end
  end)

  --- §9.2 remove
  actions.action("remove", function(ctx, _node)
    if not has_active_session() then notify_no_session(); return end
    local row = resolve_row(ctx)
    if row == nil then return end
    local kind = row_kind(row)
    if kind == "source" then
      remove_local_source_breakpoint(row)
      issue_source_set(row, function(_bp) return nil end)
    elseif kind == "fn" then
      issue_fn_set(row, function(_bp) return nil end)
    elseif kind == "ex" then
      issue_ex_set(row, function(f)
        local copy = vim.deepcopy(f); copy.enabled = false; return copy
      end)
    end
  end)

  --- §9.3 edit-condition
  actions.action("edit-condition", function(ctx, _node)
    if not has_active_session() then notify_no_session(); return end
    local row = resolve_row(ctx)
    if row == nil then return end
    local current
    if row.kind == "source-bp"  then current = row.bp.condition or ""
    elseif row.kind == "fn-bp"  then current = row.bp.condition or ""
    elseif row.kind == "ex-filter" then
      -- §9.3a: if the adapter does not support conditions on this filter,
      -- notify-and-no-op rather than issuing a request the adapter will
      -- reject (silent WARN through the response callback).
      if row.filter.supports_condition == false then
        vim.notify(
          string.format(
            "[nvim-dapper.views.breakpoints] adapter does not support conditions on exception filter %q",
            tostring(row.filter.label or row.filter.filter_id)
          ),
          vim.log.levels.INFO
        )
        return
      end
      current = row.filter.condition or ""
    else return end

    local function apply(input)
      if input == nil then return end  -- cancelled
      local new_cond
      if input == "" then new_cond = nil else new_cond = input end
      local kind = row_kind(row)
      if kind == "source" then
        issue_source_set(row, function(bp)
          local copy = vim.deepcopy(bp); copy.condition = new_cond; return copy
        end)
      elseif kind == "fn" then
        issue_fn_set(row, function(bp)
          local copy = vim.deepcopy(bp); copy.condition = new_cond; return copy
        end)
      elseif kind == "ex" then
        issue_ex_set(row, function(f)
          local copy = vim.deepcopy(f); copy.condition = new_cond; return copy
        end)
      end
    end

    if ctx and ctx.expression ~= nil then  -- test bypass
      apply(ctx.expression)
      return
    end
    vim.ui.input({ prompt = "Breakpoint condition: ", default = current }, apply)
  end)
end

-- ─── Public API ─────────────────────────────────────────────────────────────

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}
  if opts.keymaps ~= nil then
    keymaps_opt = opts.keymaps
    opts = vim.tbl_extend("force", {}, opts)
    opts.keymaps = nil
  end
  validate_and_apply_opts(opts)

  if not registered then
    register_actions()
    get_panel().register_view({
      id         = VIEW_ID,
      name       = VIEW_NAME,
      render     = render,
      on_mount   = on_mount,
      on_unmount = on_unmount,
      on_focus   = on_focus,
      on_blur    = on_blur,
    })
    registered = true
  end
end

M.action       = actions.action
M.dispatch     = actions.dispatch
M.list_actions = actions.list_actions

function M.config()
  return vim.deepcopy(config)
end

---PRIVATE. Test-only.
function M._reset()
  if subscribed then
    pcall(function() get_session().unsubscribe(SUBSCRIBER_ID) end)
    subscribed = false
  end
  pcall(function() get_pool().clear(CONCERN_NAME) end)
  if debounce_timer_handle then
    pcall(vim.fn.timer_stop, debounce_timer_handle)
    debounce_timer_handle = nil
  end
  if viewport_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = viewport_augroup })
    viewport_augroup = nil
  end
  preview._reset()
  actions._reset()
  keymaps_opt = nil
  namespace = nil
  source_win_candidate = nil
  registered = false
  generation = 0
  expansion = { paths = {}, fn = nil, ex = nil }
  errors = {}
  retry_handlers = {}
  last_rows = {}
  pending_requests = {}
  in_flight = false
  config = vim.deepcopy(CONFIG_DEFAULTS)
end

-- Test-only: read the current expansion state.
function M._expansion() return expansion end

-- Test-only: read last rendered rows.
function M._last_rows() return last_rows end

-- Test-only: serial queue depth.
function M._queue_depth() return #pending_requests, in_flight end

-- Suppress unused-local warnings on the transitive conventions require.
local _ = conventions

return M
