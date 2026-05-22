--- Variables view for the nvim-dapper main panel.
---
--- Renders the focused frame's scopes and variables as a collapsible, lazy,
--- viewport-aware tree. Registers with the main panel via
--- `panel.register_view`; subscribes to the session manager under the
--- subscriber id `"variables-view"`; allocates one extmark namespace via the
--- pool concern `"variables-view"`.
---
--- See `openspec/specs/variables-view/` (post-archive) and
--- `openspec/changes/add-variables-view/` for the full spec and design.
---
--- Sections in tasks.md:
---   1. Scaffolding & lint surface         (this file + siblings)
---   2. Conventions module                 → conventions.lua
---   3. Named-action surface               → actions.lua
---   4. Panel registration & lifecycle     (this file)
---   5. Session-event handler              → fetch.lua (stubs)
---   6. Fetch scheduler & lazy policy      → fetch.lua (stubs)
---   7. Lazy-presentation variables        → fetch.lua (stubs)
---   8. Paging for large lists             → fetch.lua (stubs)
---   9. Tree rendering                     → tree.lua  (stubs)
---  10. Expansion-state preservation       → tree.lua  (stubs)
---  11. Jump-to-source                     (this file, stub handler)
---  12. Configuration & reset hook         (this file)
---  13. End-to-end & §3.4 enforcement      → tests/views/variables/integration_spec.lua (todo)

local api = vim.api

local actions     = require("nvim-dapper.views.variables.actions")
local conventions = require("nvim-dapper.views.conventions")
local fetch       = require("nvim-dapper.views.variables.fetch")
local tree        = require("nvim-dapper.views.variables.tree")

local SUBSCRIBER_ID = "variables-view"
local CONCERN_NAME  = "variables-view"
local VIEW_ID       = "variables"
local VIEW_NAME     = "Variables"

local M = {}

-- ─── Lazy module accessors (re-resolved per call for the test harness) ──────

local function get_panel()    return require("nvim-dapper.panel.main") end
local function get_session()  return require("nvim-dapper.session") end
local function get_pool()     return require("nvim-dapper.extmark_pool") end

-- ─── Configuration ──────────────────────────────────────────────────────────

local CONFIG_DEFAULTS = {
  eager_window = 32,
  page_size    = 100,
  lookahead    = 16,
  debounce_ms  = 16,
}

local CONFIG_VALIDATORS = {
  eager_window = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  page_size    = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  lookahead    = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
  debounce_ms  = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
}

local config = vim.deepcopy(CONFIG_DEFAULTS)

-- User-supplied keymap overrides for this view. Pulled off `opts.keymaps`
-- in `M.setup` and consumed by `on_mount`. `false` disables the layer for
-- this view entirely.
local keymaps_opt = nil

local function validate_and_apply_opts(opts)
  if type(opts) ~= "table" then
    error("[nvim-dapper.views.variables] setup: opts must be a table", 3)
  end
  for k in pairs(opts) do
    if CONFIG_DEFAULTS[k] == nil then
      error(string.format(
        "[nvim-dapper.views.variables] setup: unknown option %q (valid keys: eager_window, page_size, lookahead, debounce_ms)",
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
        "[nvim-dapper.views.variables] setup: invalid value for %q: %s",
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

---@type integer|nil  previously-focused (non-panel) source window
local source_win_candidate = nil

---@type integer|nil  active debounce timer for the viewport-recompute (§6.3)
local debounce_timer_handle = nil

---@type integer|nil  augroup hosting CursorMoved/WinScrolled autocmds (§6.3)
local viewport_augroup = nil

---Row → node map populated by `render`. Consumed by the action-dispatch
---node resolver so keymap-driven `expand`/`collapse`/`load-more`/`retry`/
---`jump-to-source` invocations find the node under the cursor.
---@type table<integer, table>
local last_row_nodes = {}

-- ─── Highlight default-links ────────────────────────────────────────────────
--
-- The `DapperVariables*` `hi default link` defaults are installed by the
-- shared `nvim-dapper.views.conventions` module at first require (see
-- `view-conventions` capability spec). Requiring the conventions module at
-- the top of this file is what triggers the install transitively. The view
-- intentionally does NOT call `hi default link` itself — that ownership
-- moved to the conventions module so any view (variables, stack, watches,
-- breakpoints) gets the defaults on first require.

-- ─── Session-state probe ────────────────────────────────────────────────────

---@return "paused"|"running"|"no-session"
local function probe_session_state()
  local sess = get_session()
  if sess.current_session() == nil then return "no-session" end
  if sess.is_paused() and sess.current_frame() ~= nil then return "paused" end
  return "running"
end

-- ─── Lifecycle callbacks ────────────────────────────────────────────────────

local function on_mount(buf, _ctx)
  -- 1. Pool namespace.
  namespace = get_pool().concern(CONCERN_NAME)
  get_pool().track(namespace, buf)

  -- Buffer-local keymaps. Idempotent per buffer.
  require("nvim-dapper.keymaps").apply_view_keymaps(buf, "variables", keymaps_opt)

  -- 2. Highlight groups are installed transitively by the conventions
  --    module's first-require side-effect (see top-of-file `require`).

  -- 3. Inject runtime refs into fetch so it can request redraws and read
  --    session state through the pull accessors.
  fetch._inject({
    panel   = get_panel(),
    session = get_session(),
    config  = config,
  })

  -- 4. Subscribe (re-subscribe on remount per spec).
  if not subscribed then
    get_session().subscribe(SUBSCRIBER_ID, function(event)
      fetch.on_session_event(event)
    end)
    subscribed = true
  end

  -- 5. Probe session and decide initial render path. The panel calls
  -- `spec.render(buf, ctxs[id])` immediately after `on_mount` returns, so
  -- the render-state setters below are sufficient — no need for a direct
  -- tree.render_* call here (which would just double-write the buffer).
  local state = probe_session_state()
  if state == "paused" then
    fetch._set_render_state("loading")
    local frame_id = get_session().current_frame()
    fetch.bump_generation()
    fetch.request_initial_scopes(frame_id)
  elseif state == "running" then
    fetch._set_render_state("session-pending")
  else
    fetch._set_render_state("no-session")
  end
end

local function on_unmount(_buf, _ctx)
  if subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    subscribed = false
  end
  -- Clear fetch state so a subsequent remount starts from a clean slate.
  -- Without this, `state.scopes` survives the unmount and a later
  -- `continued` event greys a stale tree instead of rendering
  -- `session-pending` (spec §5.12 for the unmount→remount path).
  -- The viewport debounce timer is also stopped here as a backstop in
  -- case on_blur did not run (e.g. forced unmount on buffer delete).
  if debounce_timer_handle then
    pcall(vim.fn.timer_stop, debounce_timer_handle)
    debounce_timer_handle = nil
  end
  if viewport_augroup ~= nil then
    pcall(vim.api.nvim_clear_autocmds, { group = viewport_augroup })
  end
  fetch._reset()
  last_row_nodes = {}
  -- Clear extmarks across all tracked buffers for our concern. Note: this
  -- only clears the marks, not the namespace handle itself — concern
  -- namespaces are plugin-lifetime and remain cached in the pool, so
  -- re-mount returns the same handle.
  get_pool().clear(CONCERN_NAME)
  namespace = nil
end

-- ─── Viewport-aware recompute (§6.2/§6.3) ───────────────────────────────────
--
-- After every render, and after every debounced CursorMoved/WinScrolled
-- against the panel buffer, we ask fetch.recompute_window_of_interest to
-- look for paged-children affordances whose row falls inside the WoI and
-- enqueue the next page for them. The debounce is a trailing-edge timer
-- so a fast scroll fires the recompute exactly once after settling.

local function stop_debounce_timer()
  if debounce_timer_handle then
    pcall(vim.fn.timer_stop, debounce_timer_handle)
    debounce_timer_handle = nil
  end
end

local function schedule_recompute(panel_win)
  stop_debounce_timer()
  local delay = math.max(0, config.debounce_ms or 16)
  debounce_timer_handle = vim.fn.timer_start(delay, function()
    debounce_timer_handle = nil
    if panel_win and api.nvim_win_is_valid(panel_win) then
      pcall(fetch.recompute_window_of_interest, { win = panel_win })
    end
  end)
end

local function on_focus(buf, ctx)
  -- Record the window the user came from as the source-window candidate.
  -- `winnr('#')` is Neovim's "alternate window"; valid because the panel
  -- becomes current during open()/show_view, leaving the previous source
  -- window as the alternate.
  local panel_win = ctx.win
  local prev_win = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev_win ~= 0
     and prev_win ~= panel_win
     and api.nvim_win_is_valid(prev_win)
     and api.nvim_win_get_tabpage(prev_win) == api.nvim_win_get_tabpage(panel_win)
  then
    source_win_candidate = prev_win
  end

  -- §6.3: install debounced CursorMoved/WinScrolled listeners on the
  -- panel buffer so the WoI recomputes on the trailing edge of scroll
  -- and cursor motion.
  viewport_augroup = viewport_augroup
    or api.nvim_create_augroup("DapperVariablesViewport", { clear = true })
  api.nvim_clear_autocmds({ group = viewport_augroup })
  api.nvim_create_autocmd({ "CursorMoved", "WinScrolled" }, {
    group = viewport_augroup,
    buffer = buf,
    callback = function() schedule_recompute(ctx.win) end,
  })
  -- Post-focus recompute (e.g. switching back to the view should pick up
  -- any paging affordance that scrolled in while the view was inactive).
  schedule_recompute(ctx.win)
end

local function on_blur(_buf, _ctx)
  stop_debounce_timer()
  if viewport_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = viewport_augroup })
  end
end

-- ─── Render entry-point invoked by the panel ────────────────────────────────

local function render(buf, ctx)
  -- The panel contract guarantees on_mount precedes render; namespace must
  -- exist by the time we get here.
  assert(namespace ~= nil, "[nvim-dapper.views.variables] render: namespace not allocated (on_mount must run first)")
  local snapshot = fetch.snapshot()
  local r = snapshot.render
  local paging_rows = nil
  if r == "no-session" or r == "session-pending" then
    tree.render_empty_state(buf, namespace, r)
    last_row_nodes = {}
  elseif r == "loading" then
    tree.render_loading_scopes(buf, namespace)
    last_row_nodes = {}
  elseif r == "tree" then
    paging_rows, last_row_nodes = tree.render_tree(buf, namespace, snapshot)
  else
    tree.render_empty_state(buf, namespace, "no-data")
    last_row_nodes = {}
  end
  -- §6.3: post-render WoI recompute. Publish the row→paging-ref map first
  -- so the recompute walks the freshly rendered affordance rows.
  fetch._set_paging_rows(paging_rows)
  if ctx and ctx.win and api.nvim_win_is_valid(ctx.win) then
    pcall(fetch.recompute_window_of_interest, { win = ctx.win })
  end
end

-- ─── Action handlers (stubs for now; sections 5–11 wire the real logic) ─────

---Resolve the node under the cursor from the row→node map captured by the
---most recent render. Returns nil when there is no panel window, the row
---is unknown, or the cursor sits on a placeholder/empty row.
---@param ctx table
---@return table|nil
local function resolve_node_at_cursor(ctx)
  if not ctx then return nil end
  local win = ctx.win
  if not win or not api.nvim_win_is_valid(win) then return nil end
  local line = api.nvim_win_get_cursor(win)[1]
  return last_row_nodes[line]
end

local function register_actions()
  actions._set_node_resolver(resolve_node_at_cursor)
  actions.action("expand",   function(_ctx, node) fetch.expand_node(node)   end)
  actions.action("collapse", function(_ctx, node) fetch.collapse_node(node) end)
  actions.action("expand-all-children",   function(_ctx, node) fetch.expand_all_children(node)   end)
  actions.action("collapse-all-children", function(_ctx, node) fetch.collapse_all_children(node) end)
  actions.action("jump-to-source", function(ctx, node)
    -- §11.2: extract source from the node. `node.source.path` + line/column
    -- are the canonical DAP fields; we tolerate the alternative shape where
    -- the variable carries `presentationHint` with a source location.
    local src, line, col
    if node then
      if node.source and type(node.source.path) == "string" then
        src, line, col = node.source.path, node.line or 1, node.column or 1
      elseif node.presentationHint and node.presentationHint.source
             and type(node.presentationHint.source.path) == "string" then
        src  = node.presentationHint.source.path
        line = node.presentationHint.line or 1
        col  = node.presentationHint.column or 1
      end
    end
    if src == nil then
      -- §11.4
      vim.notify(
        "[nvim-dapper.views.variables] jump-to-source: no source location available",
        vim.log.levels.INFO
      )
      return
    end
    local panel_win = ctx.win or 0
    local target = source_win_candidate
    -- §11.1: validate stored candidate is still valid + same tabpage + non-panel.
    if not target
       or not api.nvim_win_is_valid(target)
       or target == panel_win
       or api.nvim_win_get_tabpage(target) ~= api.nvim_win_get_tabpage(panel_win)
    then
      -- §11.3: fall back to the first non-panel window in the tabpage.
      target = nil
      for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(panel_win))) do
        if w ~= panel_win then target = w; break end
      end
    end
    if target == nil then
      vim.notify(
        "[nvim-dapper.views.variables] jump-to-source: no candidate source window",
        vim.log.levels.INFO
      )
      return
    end
    -- Open/load the buffer in `target` and place the cursor.
    api.nvim_set_current_win(target)
    vim.cmd("keepalt edit " .. vim.fn.fnameescape(src))
    pcall(api.nvim_win_set_cursor, target, { line, math.max(0, (col or 1) - 1) })
  end)
  actions.action("retry",     function(_ctx, node) fetch.retry(node)     end)
  actions.action("load-more", function(_ctx, node) fetch.load_more(node) end)
end

-- ─── Public API ─────────────────────────────────────────────────────────────

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}
  -- Pull `keymaps` aside before config validation; it is a separate
  -- concern handled by `nvim-dapper.keymaps` and is consumed in `on_mount`.
  if opts.keymaps ~= nil then
    keymaps_opt = opts.keymaps
    opts = vim.tbl_extend("force", {}, opts)
    opts.keymaps = nil
  end
  validate_and_apply_opts(opts)

  -- Actions are registered unconditionally so `view.dispatch` works even in
  -- tests that exercise the action surface without a panel.
  register_actions()

  if not registered then
    get_panel().register_view({
      id       = VIEW_ID,
      name     = VIEW_NAME,
      pane     = "left",
      render   = render,
      on_mount = on_mount,
      on_unmount = on_unmount,
      on_focus = on_focus,
      on_blur  = on_blur,
      -- Intentionally NO on_session_event: the view subscribes directly to
      -- the session manager at on_mount (per spec) so events flow through
      -- exactly one path. Adding the panel-level hook here would cause every
      -- event to fire twice.
    })
    registered = true
  end
  -- On repeated setup we accept the new config but do not re-register.
end

---Expose the action surface for callers/keybinds.
M.action      = actions.action
M.dispatch    = actions.dispatch
M.list_actions = actions.list_actions

---Snapshot of the resolved config.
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
  fetch._reset()
  actions._reset()
  keymaps_opt = nil
  namespace = nil
  last_row_nodes = {}
  source_win_candidate = nil
  -- §12.8: clearing `registered` here is exactly what makes a subsequent
  -- `view.setup({})` re-invoke `panel.register_view`. If the panel was
  -- NOT also reset, that call surfaces the panel's standard duplicate-id
  -- error — which is the spec invariant. The canonical cycle
  -- (`panel._reset()` then `view._reset()`) keeps this working because
  -- the panel reset wipes the registry before the re-register attempt.
  registered = false
  -- Reset the conventions module's install flag too so a subsequent
  -- mount re-installs the defaults from scratch. This matches the
  -- behaviour that variables-view used to provide locally via
  -- `highlights_installed = false`.
  config = vim.deepcopy(CONFIG_DEFAULTS)
end

return M
