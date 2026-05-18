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
local conventions = require("nvim-dapper.views.variables.conventions")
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

---@type "no-session"|"session-pending"|"no-data"|"tree"|"loading"|nil
local render_state = nil

---@type boolean
local subscribed = false

---@type boolean
local registered = false

---@type integer|nil  previously-focused (non-panel) source window
local source_win_candidate = nil

-- ─── Highlight default-links ────────────────────────────────────────────────

local highlights_installed = false
local function install_highlights()
  if highlights_installed then return end
  for _, entry in ipairs(conventions.highlights) do
    -- `hi default link X Y` only takes effect if X is not already defined,
    -- so user overrides survive re-mount.
    vim.cmd(string.format("hi default link %s %s", entry.group, entry.link))
  end
  highlights_installed = true
end

-- ─── Session-state probe ────────────────────────────────────────────────────

---@return "paused"|"running"|"no-session"
local function probe_session_state()
  local sess = get_session()
  if sess.current_session() == nil then return "no-session" end
  if sess.is_paused() and sess.current_frame() ~= nil then return "paused" end
  return "running"
end

-- ─── Lifecycle callbacks ────────────────────────────────────────────────────

local on_session_event_handler  -- forward-declared; defined below

local function on_mount(buf, _ctx)
  -- 1. Pool namespace.
  namespace = get_pool().concern(CONCERN_NAME)
  get_pool().track(namespace, buf)

  -- 2. Highlight groups.
  install_highlights()

  -- 3. Subscribe (re-subscribe on remount per spec).
  if not subscribed then
    get_session().subscribe(SUBSCRIBER_ID, function(event)
      on_session_event_handler(nil, event)
    end)
    subscribed = true
  end

  -- 4. Probe session and decide initial render path.
  local state = probe_session_state()
  if state == "paused" then
    render_state = "loading"
    tree.render_loading_scopes(buf, namespace)
    local frame_id = get_session().current_frame()
    fetch.bump_generation()
    fetch.request_initial_scopes(frame_id)
  elseif state == "running" then
    render_state = "session-pending"
    tree.render_empty_state(buf, namespace, "session-pending")
  else
    render_state = "no-session"
    tree.render_empty_state(buf, namespace, "no-session")
  end
end

local function on_unmount(_buf, _ctx)
  if subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    subscribed = false
  end
  -- Clear extmarks across all tracked buffers for our concern. Note: this
  -- only clears the marks, not the namespace handle itself — concern
  -- namespaces are plugin-lifetime and remain cached in the pool, so
  -- re-mount returns the same handle.
  get_pool().clear(CONCERN_NAME)
  namespace = nil
  render_state = nil
end

local function on_focus(_buf, ctx)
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
  -- TODO(section 6): start CursorMoved / WinScrolled debounced listeners.
end

local function on_blur(_buf, _ctx)
  -- TODO(section 6): stop the debounced listeners.
end

-- ─── Render entry-point invoked by the panel ────────────────────────────────

local function render(buf, _ctx)
  -- The panel contract guarantees on_mount precedes render; namespace must
  -- exist by the time we get here.
  assert(namespace ~= nil, "[nvim-dapper.views.variables] render: namespace not allocated (on_mount must run first)")
  if render_state == "no-session" or render_state == "session-pending" or render_state == "no-data" then
    tree.render_empty_state(buf, namespace, render_state)
  elseif render_state == "loading" then
    tree.render_loading_scopes(buf, namespace)
  else
    -- Full tree render is a section-9 deliverable; for now fall back to
    -- an explicit "no-data" line if there's nothing else to show.
    tree.render_empty_state(buf, namespace, "no-data")
  end
end

-- ─── Session-event handler (skeleton; section 5 fleshes out) ────────────────

on_session_event_handler = function(_ctx, event)
  -- The handler is small here on purpose: per spec, only four kinds matter
  -- and DAP requests must be deferred to vim.schedule. Sections 5+ replace
  -- this skeleton with the full tree-update logic.
  if event.kind ~= "stopped"
     and event.kind ~= "frame_changed"
     and event.kind ~= "continued"
     and event.kind ~= "terminated"
  then
    return
  end
  fetch.bump_generation()
  -- Re-render to clear stale state. Real handler bodies arrive in section 5.
  if event.kind == "terminated" then
    render_state = "no-session"
    get_panel().request_redraw(VIEW_ID)
  elseif event.kind == "continued" then
    -- Section 5 will grey the tree; for the scaffold, just request a redraw.
    get_panel().request_redraw(VIEW_ID)
  end
end

-- ─── Action handlers (stubs for now; sections 5–11 wire the real logic) ─────

local function register_actions()
  actions.action("expand",                function(_ctx, _node) end)
  actions.action("collapse",              function(_ctx, _node) end)
  actions.action("expand-all-children",   function(_ctx, _node) end)
  actions.action("collapse-all-children", function(_ctx, _node) end)
  actions.action("jump-to-source",        function(_ctx, _node)
    -- Section 11: validate source_win_candidate, fall back, then notify on miss.
    vim.notify(
      "[nvim-dapper.views.variables] jump-to-source: no source location available",
      vim.log.levels.INFO
    )
  end)
  actions.action("retry",                 function(_ctx, _node) end)
  actions.action("load-more",             function(_ctx, _node) end)
end

-- ─── Public API ─────────────────────────────────────────────────────────────

---@param opts table|nil
function M.setup(opts)
  validate_and_apply_opts(opts or {})

  -- Actions are registered unconditionally so `view.dispatch` works even in
  -- tests that exercise the action surface without a panel.
  register_actions()

  if not registered then
    get_panel().register_view({
      id       = VIEW_ID,
      name     = VIEW_NAME,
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
  fetch._reset()
  actions._reset()
  namespace = nil
  render_state = nil
  source_win_candidate = nil
  registered = false
  highlights_installed = false
  config = vim.deepcopy(CONFIG_DEFAULTS)
end

return M
