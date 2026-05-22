--- Watches view for the nvim-dapper main panel.
---
--- Renders a user-curated list of expressions plus each expression's current
--- value as a collapsible tree. Registers with the main panel via
--- `panel.register_view`; subscribes to the session manager under the
--- subscriber id `"watches-view"`; allocates one extmark namespace via the
--- pool concern `"watches-view"`.
---
--- The watch list is persisted to disk via `persist.lua` — see that module
--- for the on-disk schema and atomic-write contract.
---
--- See `openspec/specs/watches-view/` (post-archive) and
--- `openspec/changes/add-watches-view/` for the full spec and design.
---
--- Sections in tasks.md:
---   1.  Scaffolding & lint surface         (this file + siblings)
---   2.  Persistence                         → persist.lua
---   3.  Named-action surface                → actions.lua
---   4.  Panel registration & lifecycle      (this file)
---   5.  Session-event handler               → fetch.lua
---   6.  Fetch scheduler & lazy policy       → fetch.lua
---   7.  Paging and lazy-presentation        → fetch.lua, tree.lua
---   8.  Per-row loading and atomic edits    → tree.lua
---   9.  Tree rendering & type-aware values  → tree.lua
---  10.  Side-effecting list-mutation actions (this file)
---  11.  Jump-to-source                      (this file)
---  12.  Configuration & reset hook          (this file)
---  13.  End-to-end & §3.4 integration spec  → tests/views/watches/

local api = vim.api

local actions     = require("nvim-dapper.views.watches.actions")
local conventions = require("nvim-dapper.views.conventions")
local fetch       = require("nvim-dapper.views.watches.fetch")
local persist     = require("nvim-dapper.views.watches.persist")
local tree        = require("nvim-dapper.views.watches.tree")

local SUBSCRIBER_ID = "watches-view"
local CONCERN_NAME  = "watches-view"
local VIEW_ID       = "watches"
local VIEW_NAME     = "Watches"

local M = {}

-- ─── Lazy module accessors (re-resolved per call for the test harness) ──────

local function get_panel()    return require("nvim-dapper.panel.main") end
local function get_session()  return require("nvim-dapper.session") end
local function get_pool()     return require("nvim-dapper.extmark_pool") end

-- ─── Configuration ──────────────────────────────────────────────────────────

local CONFIG_DEFAULTS = {
  eager_window       = 32,
  page_size          = 100,
  lookahead          = 16,
  debounce_ms        = 16,
  clear_on_terminate = false,
}

local CONFIG_VALIDATORS = {
  eager_window       = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  page_size          = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  lookahead          = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
  debounce_ms        = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
  clear_on_terminate = function(v) return type(v) == "boolean" end,
}

local config = vim.deepcopy(CONFIG_DEFAULTS)

-- User-supplied keymap overrides for this view; pulled off `opts.keymaps`
-- in `M.setup` and consumed by `on_mount`.
local keymaps_opt = nil

local function validate_and_apply_opts(opts)
  if type(opts) ~= "table" then
    error("[nvim-dapper.views.watches] setup: opts must be a table", 3)
  end
  for k in pairs(opts) do
    if CONFIG_DEFAULTS[k] == nil then
      error(string.format(
        "[nvim-dapper.views.watches] setup: unknown option %q (valid keys: eager_window, page_size, lookahead, debounce_ms, clear_on_terminate)",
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
        "[nvim-dapper.views.watches] setup: invalid value for %q: %s",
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

---@type boolean   true once the persisted watch list has been read from disk
local list_loaded = false

---@type integer|nil   previously-focused (non-panel) source window
local source_win_candidate = nil

---@type integer|nil
local debounce_timer_handle = nil

---@type integer|nil
local viewport_augroup = nil

---Row → node map from the most recent render, used by the action-dispatch
---node resolver so keymap-driven `expand`/`collapse`/`load-more`/`retry`/
---`jump-to-source` find the node under the cursor.
---@type table<integer, table>
local last_row_nodes = {}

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
  -- 1. Pool namespace (exactly one per spec).
  namespace = get_pool().concern(CONCERN_NAME)
  get_pool().track(namespace, buf)

  require("nvim-dapper.keymaps").apply_view_keymaps(buf, "watches", keymaps_opt)

  -- 2. Highlight groups are installed transitively by the conventions
  --    module's first-require side-effect (see top-of-file `require`).

  -- 3. Inject runtime refs into fetch.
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

  -- 5. Probe session and decide initial render path.
  local watches = fetch._watches()
  local has_watches = #watches > 0
  local state = probe_session_state()
  if state == "paused" then
    if not has_watches then
      fetch._set_render_state("no-data")
    else
      fetch._set_render_state("tree")  -- per-row loading placeholders
      fetch.bump_generation()
      fetch.request_initial_evaluates()
    end
  elseif state == "running" then
    if has_watches then
      fetch._set_render_state("running")
    else
      -- Session is active but the user has no watches yet — invite them to
      -- add one. `no-session` would be a lie since a session IS running.
      fetch._set_render_state("no-data")
    end
  else
    if has_watches then
      fetch._set_render_state("no-session")  -- render em-dash values
    else
      fetch._set_render_state("no-session")  -- standard empty state
    end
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
  -- Preserve the watch list across unmount→remount: clear_transient resets
  -- fetch/render scratch state without touching state.watches.
  fetch.clear_transient()
  last_row_nodes = {}
  get_pool().clear(CONCERN_NAME)
  namespace = nil
end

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
  local panel_win = ctx.win
  local prev_win = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev_win ~= 0
     and prev_win ~= panel_win
     and api.nvim_win_is_valid(prev_win)
     and api.nvim_win_get_tabpage(prev_win) == api.nvim_win_get_tabpage(panel_win)
  then
    source_win_candidate = prev_win
  end

  viewport_augroup = viewport_augroup
    or api.nvim_create_augroup("DapperWatchesViewport", { clear = true })
  api.nvim_clear_autocmds({ group = viewport_augroup })
  api.nvim_create_autocmd({ "CursorMoved", "WinScrolled" }, {
    group = viewport_augroup,
    buffer = buf,
    callback = function() schedule_recompute(ctx.win) end,
  })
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
  assert(namespace ~= nil, "[nvim-dapper.views.watches] render: namespace not allocated (on_mount must run first)")
  local snapshot = fetch.snapshot()
  local r = snapshot.render
  local watches = fetch._watches()
  local paging_rows = nil
  if r == "no-session" then
    if #watches > 0 then
      tree.render_em_dash_values(buf, namespace, watches)
    else
      tree.render_empty_state(buf, namespace, "no-session")
    end
    last_row_nodes = {}
  elseif r == "session-pending" then
    tree.render_empty_state(buf, namespace, "session-pending")
    last_row_nodes = {}
  elseif r == "running" then
    tree.render_loading_placeholders(buf, namespace, watches)
    last_row_nodes = {}
  elseif r == "no-data" then
    tree.render_empty_state(buf, namespace, "no-data")
    last_row_nodes = {}
  elseif r == "tree" then
    paging_rows, last_row_nodes = tree.render_tree(buf, namespace, snapshot)
  else
    tree.render_empty_state(buf, namespace, "no-data")
    last_row_nodes = {}
  end
  fetch._set_paging_rows(paging_rows)
  if ctx and ctx.win and api.nvim_win_is_valid(ctx.win) then
    pcall(fetch.recompute_window_of_interest, { win = ctx.win })
  end
end

-- ─── Action handlers (§3, §10, §11) ─────────────────────────────────────────

---Resolve the node under the cursor from the row→node map captured by
---the most recent render. Returns nil when there is no panel window or
---the cursor sits on an empty / placeholder row.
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
  actions.action("expand",                function(_ctx, node) fetch.expand_node(node)   end)
  actions.action("collapse",              function(_ctx, node) fetch.collapse_node(node) end)
  actions.action("expand-all-children",   function(_ctx, node) fetch.expand_all_children(node)   end)
  actions.action("collapse-all-children", function(_ctx, node) fetch.collapse_all_children(node) end)
  actions.action("retry",                 function(_ctx, node) fetch.retry(node)         end)
  actions.action("load-more",             function(_ctx, node) fetch.load_more(node)     end)

  -- §11 jump-to-source: child variable rows delegate to the variables-view
  -- pattern; top-level watch rows notify and no-op. The full implementation
  -- lands in §11; this stub gives the action a registered handler so
  -- §3 list_actions assertions pass.
  actions.action("jump-to-source", function(ctx, node)
    local is_watch_row = node == nil or node.__watch_row == true
    if is_watch_row then
      vim.notify(
        "[nvim-dapper.views.watches] jump-to-source: watch expressions have no source location",
        vim.log.levels.INFO
      )
      return
    end
    local src, line, col
    if node.source and type(node.source.path) == "string" then
      src, line, col = node.source.path, node.line or 1, node.column or 1
    end
    if src == nil then
      vim.notify(
        "[nvim-dapper.views.watches] jump-to-source: no source location available",
        vim.log.levels.INFO
      )
      return
    end
    local panel_win = (ctx and ctx.win) or 0
    local target = source_win_candidate
    if not target
       or not api.nvim_win_is_valid(target)
       or target == panel_win
       or api.nvim_win_get_tabpage(target) ~= api.nvim_win_get_tabpage(panel_win)
    then
      target = nil
      for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(panel_win))) do
        if w ~= panel_win then target = w; break end
      end
    end
    if target == nil then
      vim.notify(
        "[nvim-dapper.views.watches] jump-to-source: no candidate source window",
        vim.log.levels.INFO
      )
      return
    end
    api.nvim_set_current_win(target)
    vim.cmd("keepalt edit " .. vim.fn.fnameescape(src))
    pcall(api.nvim_win_set_cursor, target, { line, math.max(0, (col or 1) - 1) })
  end)

  -- §10 list-mutation actions. The full bodies (with vim.ui.input
  -- prompting, persistence, and immediate evaluate) land in §10; this
  -- stub registers the actions and accepts an explicit `expression` via
  -- ctx so the §3 list_actions test and direct-dispatch tests can pass.
  actions.action("add-watch", function(ctx, _node)
    local prefill = ctx and ctx.prefill
    -- Optional ctx.expression bypasses vim.ui.input for tests / programmatic
    -- callers; production keybinds invoke vim.ui.input.
    local function append(expr)
      if type(expr) ~= "string" or expr == "" then return end
      local cur = fetch._watches()
      local next_list = {}
      for _, w in ipairs(cur) do next_list[#next_list + 1] = w end
      next_list[#next_list + 1] = expr
      local new_index = #next_list
      fetch._set_watches(next_list)
      persist.write(next_list)
      fetch.bump_generation()
      -- §10.5: issue exactly one `evaluate` request for the NEW watch slot
      -- (not for the full list). The other watches keep their prior values.
      if get_session().is_paused() then
        fetch.request_evaluate_for(new_index)
      end
      if registered then get_panel().request_redraw(VIEW_ID) end
    end
    if ctx and type(ctx.expression) == "string" then
      append(ctx.expression)
      return
    end
    vim.ui.input({ prompt = "Watch expression: ", default = prefill or "" }, function(input)
      append(input)
    end)
  end)

  actions.action("remove-watch", function(ctx, _node)
    local idx = ctx and ctx.index
    if type(idx) ~= "number" then return end
    local cur = fetch._watches()
    if idx < 1 or idx > #cur then return end
    local next_list = {}
    for i, w in ipairs(cur) do
      if i ~= idx then next_list[#next_list + 1] = w end
    end
    fetch._set_watches(next_list)
    persist.write(next_list)
    fetch.bump_generation()
    if registered then get_panel().request_redraw(VIEW_ID) end
  end)

  actions.action("edit-watch-expression", function(ctx, _node)
    local idx = ctx and ctx.index
    if type(idx) ~= "number" then return end
    local cur = fetch._watches()
    if idx < 1 or idx > #cur then return end
    local function replace(expr)
      if type(expr) ~= "string" or expr == "" then return end
      local next_list = {}
      for i, w in ipairs(cur) do
        next_list[i] = (i == idx) and expr or w
      end
      fetch._set_watches(next_list)
      persist.write(next_list)
      fetch.bump_generation()
      -- §10.8: issue exactly one `evaluate` for the edited slot; other
      -- watches keep their prior values (no full re-evaluate).
      if get_session().is_paused() then
        fetch.request_evaluate_for(idx)
      end
      if registered then get_panel().request_redraw(VIEW_ID) end
    end
    if ctx and type(ctx.expression) == "string" then
      replace(ctx.expression)
      return
    end
    vim.ui.input(
      { prompt = "Edit watch: ", default = cur[idx] },
      function(input) replace(input) end
    )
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

  if not list_loaded then
    local list = persist.read()
    fetch._set_watches(list)
    list_loaded = true
  end

  if not registered then
    register_actions()
    get_panel().register_view({
      id         = VIEW_ID,
      name       = VIEW_NAME,
      pane       = "left",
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
---@param path string|nil
function M._set_persist_path(path)
  persist._set_path(path)
  list_loaded = false  -- next setup re-reads from the new path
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
  list_loaded = false
  registered = false
  config = vim.deepcopy(CONFIG_DEFAULTS)
end

return M
