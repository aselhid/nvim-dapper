--- Stack view for the nvim-dapper main panel.
---
--- Renders the focused session's threads and their stack frames as a
--- collapsible, lazy, viewport-aware tree. Registers with the main panel
--- via `panel.register_view`; subscribes to the session manager under the
--- subscriber id `"stack-view"`; allocates one extmark namespace via the
--- pool concern `"stack-view"`.
---
--- See `openspec/specs/stack-view/` (post-archive) and
--- `openspec/changes/add-stack-view/` for the full spec and design.
---
--- Sections in tasks.md:
---   1.  Scaffolding & lint surface         (this file + siblings)
---   2.  Session-manager delta              → lua/nvim-dapper/session/
---   3.  Named-action surface               → actions.lua
---   4.  Panel registration & lifecycle     (this file)
---   5.  Session-event handler              → fetch.lua
---   6.  Fetch scheduler & lazy policy      → fetch.lua
---   7.  Paging for deep stacks             → fetch.lua, tree.lua
---   8.  Tree rendering                     → tree.lua
---   9.  Expansion-state preservation       → fetch.lua
---  10.  Jump-to-source / jump-to-frame     (this file)
---  11.  Configuration & reset hook         (this file)
---  12.  End-to-end & §3.4 integration spec → tests/views/stack/

local api = vim.api

local actions     = require("nvim-dapper.views.stack.actions")
local conventions = require("nvim-dapper.views.conventions")  -- installs highlight defaults transitively
local fetch       = require("nvim-dapper.views.stack.fetch")
local tree        = require("nvim-dapper.views.stack.tree")

local SUBSCRIBER_ID = "stack-view"
local CONCERN_NAME  = "stack-view"
local VIEW_ID       = "stack"
local VIEW_NAME     = "Stack"

local M = {}

-- ─── Lazy module accessors (re-resolved per call for the test harness) ──────

local function get_panel()   return require("nvim-dapper.panel.main") end
local function get_session() return require("nvim-dapper.session") end
local function get_pool()    return require("nvim-dapper.extmark_pool") end

-- ─── Configuration ──────────────────────────────────────────────────────────

local CONFIG_DEFAULTS = {
  eager_window = 20,
  page_size    = 50,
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
-- in `M.setup` and consumed by `on_mount`. `false` disables the layer.
local keymaps_opt = nil

local function validate_and_apply_opts(opts)
  if type(opts) ~= "table" then
    error("[nvim-dapper.views.stack] setup: opts must be a table", 3)
  end
  for k in pairs(opts) do
    if CONFIG_DEFAULTS[k] == nil then
      error(string.format(
        "[nvim-dapper.views.stack] setup: unknown option %q (valid keys: eager_window, page_size, lookahead, debounce_ms)",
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
        "[nvim-dapper.views.stack] setup: invalid value for %q: %s",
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

---@type table[]      last rendered row records (kind/thread_id/frame/...)
local last_rows = {}

-- ─── Session-state probe ────────────────────────────────────────────────────

---@return "paused"|"running"|"no-session"
local function probe_session_state()
  local sess = get_session()
  if sess.current_session() == nil then return "no-session" end
  if sess.is_paused() and sess.current_thread() ~= nil then return "paused" end
  return "running"
end

-- ─── Lifecycle callbacks ────────────────────────────────────────────────────

local function on_mount(buf, _ctx)
  namespace = get_pool().concern(CONCERN_NAME)
  get_pool().track(namespace, buf)

  require("nvim-dapper.keymaps").apply_view_keymaps(buf, "stack", keymaps_opt)

  -- Inject runtime refs into fetch.
  fetch._inject({
    panel   = get_panel(),
    session = get_session(),
    config  = config,
  })

  if not subscribed then
    get_session().subscribe(SUBSCRIBER_ID, function(event)
      fetch.on_session_event(event)
    end)
    subscribed = true
  end

  local state = probe_session_state()
  if state == "paused" then
    fetch._set_render_state("tree")
    fetch.bump_generation()
    fetch.request_focused_stack_trace()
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
  if debounce_timer_handle then
    pcall(vim.fn.timer_stop, debounce_timer_handle)
    debounce_timer_handle = nil
  end
  if viewport_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = viewport_augroup })
    viewport_augroup = nil
  end
  fetch._reset()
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
    or api.nvim_create_augroup("DapperStackViewport", { clear = true })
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

local function render(buf, _ctx)
  assert(namespace ~= nil, "[nvim-dapper.views.stack] render: namespace not allocated (on_mount must run first)")
  local snapshot = fetch.snapshot()
  local r = snapshot.render
  if r == "no-session" then
    tree.render_empty_state(buf, namespace, "no-session")
    last_rows = {}
  elseif r == "session-pending" then
    tree.render_empty_state(buf, namespace, "session-pending")
    last_rows = {}
  elseif r == "loading" then
    tree.render_loading(buf, namespace)
    last_rows = {}
  elseif r == "no-data" then
    tree.render_empty_state(buf, namespace, "no-data")
    last_rows = {}
  else
    local focused_frame
    local sess = get_session()
    if sess.current_frame then focused_frame = sess.current_frame() end
    last_rows = tree.render_tree(buf, namespace, snapshot, focused_frame)
  end
end

-- ─── Action handlers ────────────────────────────────────────────────────────

---Resolve a "row at cursor" using the rows captured by the last render and
---the cursor position in the panel buffer.
---@param ctx table
---@return table|nil
local function resolve_row(ctx)
  if not ctx then return nil end
  if ctx.row then return ctx.row end  -- explicit override for tests
  local win = ctx.win
  if not win or not api.nvim_win_is_valid(win) then return nil end
  local line = api.nvim_win_get_cursor(win)[1]
  return last_rows[line]
end

local function resolve_target_window(panel_win)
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
  return target
end

local function open_frame_source(row, panel_win)
  local f = row.frame
  if f == nil or f.source == nil or type(f.source.path) ~= "string" then
    vim.notify(
      "[nvim-dapper.views.stack] jump-to-source: no source location for this frame",
      vim.log.levels.INFO
    )
    return
  end
  local target = resolve_target_window(panel_win)
  if target == nil then
    vim.notify(
      "[nvim-dapper.views.stack] jump-to-source: no candidate source window",
      vim.log.levels.INFO
    )
    return
  end
  api.nvim_set_current_win(target)
  vim.cmd("keepalt edit " .. vim.fn.fnameescape(f.source.path))
  pcall(api.nvim_win_set_cursor, target, { f.line or 1, math.max(0, (f.column or 1) - 1) })
end

local function register_actions()
  actions.action("expand", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil or row.kind ~= "thread" then return end
    fetch.expand_thread(row.thread_id)
  end)

  actions.action("collapse", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil or row.kind ~= "thread" then return end
    fetch.collapse_thread(row.thread_id)
  end)

  actions.action("expand-all-children", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil or row.kind ~= "thread" then return end
    fetch.expand_thread(row.thread_id)
  end)

  actions.action("collapse-all-children", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil or row.kind ~= "thread" then return end
    fetch.collapse_thread(row.thread_id)
  end)

  actions.action("jump-to-source", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil or row.kind ~= "frame" then
      vim.notify(
        "[nvim-dapper.views.stack] jump-to-source: not a frame row",
        vim.log.levels.INFO
      )
      return
    end
    open_frame_source(row, (ctx and ctx.win) or 0)
  end)

  actions.action("retry", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil then return end
    fetch.retry_thread(row.thread_id)
  end)

  actions.action("load-more", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil or row.kind ~= "load-more" then return end
    fetch.request_next_page(row.thread_id)
  end)

  -- Returns the sentinel string "not-on-frame-row" when the cursor row
  -- carries no frame id. Callers (the keymaps installer for `<CR>` precedence)
  -- use this sentinel to fall through to `jump-to-source`. All other code
  -- paths return nil as before.
  actions.action("jump-to-frame", function(ctx, _node)
    local row = resolve_row(ctx)
    if row == nil or row.kind ~= "frame" then
      vim.notify(
        "[nvim-dapper.views.stack] jump-to-frame: not a frame row",
        vim.log.levels.INFO
      )
      return "not-on-frame-row"
    end
    local sess = get_session()
    local focused_thread = sess.current_thread and sess.current_thread() or nil
    if focused_thread == nil or row.thread_id ~= focused_thread then
      vim.notify(
        "[nvim-dapper.views.stack] jump-to-frame: frame belongs to a non-focused thread",
        vim.log.levels.INFO
      )
      return
    end
    local fid = row.frame and row.frame.id
    if fid == nil then return end
    local ok, err = pcall(function() sess.focus_frame(fid) end)
    if not ok then
      vim.notify(
        "[nvim-dapper.views.stack] jump-to-frame: " .. tostring(err),
        vim.log.levels.WARN
      )
      return
    end
    open_frame_source(row, (ctx and ctx.win) or 0)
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
function M._last_rows() return last_rows end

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
  source_win_candidate = nil
  registered = false
  last_rows = {}
  config = vim.deepcopy(CONFIG_DEFAULTS)
end

-- Suppress unused-local warnings on the transitive conventions require.
local _ = conventions

return M
