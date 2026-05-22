--- Output view for the nvim-dapper main panel.
---
--- Renders a read-only, append-only log of DAP output events (stdout, stderr,
--- console, telemetry). Registers with the main panel as view id "output".

local api = vim.api

local conventions = require("nvim-dapper.views.conventions")
local fetch       = require("nvim-dapper.views.output.fetch")
local tree        = require("nvim-dapper.views.output.tree")

local events_mod  = require("nvim-dapper.session.events")

local SUBSCRIBER_ID = "output-view"
local CONCERN_NAME  = "output-view"
local VIEW_ID       = "output"
local VIEW_NAME     = "Output"

local M = {}

-- ─── Lazy module accessors ──────────────────────────────────────────────────

local function get_panel()   return require("nvim-dapper.panel.main") end
local function get_session() return require("nvim-dapper.session") end
local function get_pool()    return require("nvim-dapper.extmark_pool") end

-- ─── Configuration ──────────────────────────────────────────────────────────

local CONFIG_DEFAULTS = {
  max_lines          = 1000,
  clear_on_terminate = false,
  debounce_ms        = 16,
  show_categories    = {
    stdout    = true,
    stderr    = true,
    console   = true,
    telemetry = false,
  },
}

local CONFIG_VALIDATORS = {
  max_lines          = function(v) return type(v) == "number" and v == math.floor(v) and v >= 1 end,
  clear_on_terminate = function(v) return type(v) == "boolean" end,
  debounce_ms        = function(v) return type(v) == "number" and v == math.floor(v) and v >= 0 end,
  show_categories    = function(v)
    if type(v) ~= "table" then return false end
    local known = { stdout = true, stderr = true, console = true, telemetry = true }
    for key, val in pairs(v) do
      if not known[key] then
        error(string.format(
          "[nvim-dapper.views.output] setup: unknown show_categories key %q (valid keys: stdout, stderr, console, telemetry)",
          tostring(key)
        ), 4)
      end
      if type(val) ~= "boolean" then return false end
    end
    return true
  end,
}

local config = vim.deepcopy(CONFIG_DEFAULTS)

-- User-supplied keymap overrides for this view; pulled off `opts.keymaps`
-- in `M.setup` and consumed by `on_mount`.
local keymaps_opt = nil

local function validate_and_apply_opts(opts)
  if type(opts) ~= "table" then
    error("[nvim-dapper.views.output] setup: opts must be a table", 3)
  end
  for k in pairs(opts) do
    if CONFIG_DEFAULTS[k] == nil then
      error(string.format(
        "[nvim-dapper.views.output] setup: unknown option %q (valid keys: %s)",
        tostring(k),
        table.concat(vim.tbl_keys(CONFIG_DEFAULTS), ", ")
      ), 3)
    end
  end
  local resolved = vim.deepcopy(CONFIG_DEFAULTS)
  for k, default in pairs(CONFIG_DEFAULTS) do
    local v = opts[k]
    if v == nil then v = default end
    if not CONFIG_VALIDATORS[k](v) then
      error(string.format(
        "[nvim-dapper.views.output] setup: invalid value for %q: %s",
        k, tostring(v)
      ), 3)
    end
    resolved[k] = v
  end
  -- Merge show_categories with defaults so partial tables work.
  if opts.show_categories then
    local merged = vim.deepcopy(CONFIG_DEFAULTS.show_categories)
    for cat, val in pairs(opts.show_categories) do
      merged[cat] = val
    end
    resolved.show_categories = merged
  end
  config = resolved
end

-- ─── Per-view runtime state ─────────────────────────────────────────────────

local namespace           = nil
local subscribed          = false
local registered          = false
local source_win_candidate = nil
local current_buf         = nil

-- ─── Named-action registry ──────────────────────────────────────────────────

local handlers = {}

local function action(name, handler)
  if type(name) ~= "string" or name == "" then
    error("[nvim-dapper.views.output] action: name must be a non-empty string", 2)
  end
  handlers[name] = handler
end

local function dispatch(name, ctx, node)
  local h = handlers[name]
  if not h then
    error(string.format(
      "[nvim-dapper.views.output] dispatch: unknown action %q (registered: %s)",
      tostring(name), table.concat(M.list_actions(), ", ")
    ), 2)
  end
  return h(ctx, node)
end

function M.action(name, handler)       return action(name, handler) end
function M.dispatch(name, ctx, node)   return dispatch(name, ctx, node) end

function M.list_actions()
  local out = {}
  for k in pairs(handlers) do out[#out + 1] = k end
  table.sort(out)
  return out
end

-- ─── Render helper ──────────────────────────────────────────────────────────

local function do_rerender(buf)
  if not buf or not api.nvim_buf_is_valid(buf) then return end
  if namespace == nil then return end
  tree.render(buf, namespace, fetch.snapshot())
end

-- ─── Lifecycle callbacks ────────────────────────────────────────────────────

local function on_mount(buf, _ctx)
  current_buf = buf

  namespace = get_pool().concern(CONCERN_NAME)
  get_pool().track(namespace, buf)

  require("nvim-dapper.keymaps").apply_view_keymaps(buf, "output", keymaps_opt)

  fetch._inject({
    panel  = get_panel(),
    config = config,
  })

  if not subscribed then
    get_session().subscribe(SUBSCRIBER_ID, function(event)
      M._on_session_event(event)
    end)
    subscribed = true
  end

  vim.bo[buf].buftype    = "nofile"
  vim.bo[buf].bufhidden  = "hide"
  vim.bo[buf].swapfile   = false
  vim.bo[buf].filetype   = "dapper-output"
  vim.bo[buf].modifiable = false

  do_rerender(buf)
end

local function on_unmount(_buf, _ctx)
  if subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    subscribed = false
  end
  fetch._clear_refs()
  if namespace ~= nil then
    get_pool().clear(CONCERN_NAME)
  end
  namespace   = nil
  current_buf = nil
end

local function on_focus(buf, ctx)
  current_buf = buf
  local panel_win = ctx and ctx.win
  local prev_win  = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev_win ~= 0
     and prev_win ~= panel_win
     and api.nvim_win_is_valid(prev_win)
     and api.nvim_win_get_tabpage(prev_win) == api.nvim_win_get_tabpage(panel_win or 0)
  then
    source_win_candidate = prev_win
  end
end

local function on_blur(_buf, _ctx) end

local function render(buf, _ctx)
  assert(namespace ~= nil, "[nvim-dapper.views.output] render: namespace not allocated")
  current_buf = buf
  tree.render(buf, namespace, fetch.snapshot())
end

-- ─── Session-event handler ──────────────────────────────────────────────────

function M._on_session_event(event)
  local kind = event.kind

  if kind == events_mod.SESSION_STARTED then
    fetch.clear()

  elseif kind == events_mod.OUTPUT then
    local category = event.reason or "console"
    if not config.show_categories[category] then return end
    local text   = event.text or ""
    local source = event.source
    local ln     = event.line
    local col    = event.column
    fetch.append(category, text, source, ln, col)

  elseif kind == events_mod.SESSION_TERMINATED then
    if config.clear_on_terminate then
      fetch.clear()
      if current_buf and namespace then
        do_rerender(current_buf)
      end
    end
  end
end

-- ─── Action handlers ────────────────────────────────────────────────────────

local function register_actions()
  action("jump-to-source", function(ctx, _node)
    local buf = current_buf
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    local panel_win = ctx and ctx.win
    local row
    if panel_win and api.nvim_win_is_valid(panel_win) then
      row = api.nvim_win_get_cursor(panel_win)[1]  -- 1-based
    else
      return
    end
    local snap  = fetch.snapshot()
    local entry = tree.entry_at_line(snap, row)
    if entry == nil or not entry.source or type(entry.source.path) ~= "string" then
      vim.notify("[nvim-dapper] Output: no source location for this line", vim.log.levels.INFO)
      return
    end
    local src    = entry.source.path
    local target = source_win_candidate
    if not target
       or not api.nvim_win_is_valid(target)
       or target == panel_win
       or (panel_win and api.nvim_win_get_tabpage(target) ~= api.nvim_win_get_tabpage(panel_win))
    then
      target = nil
      local tabpage = panel_win and api.nvim_win_get_tabpage(panel_win)
                   or api.nvim_get_current_tabpage()
      for _, w in ipairs(api.nvim_tabpage_list_wins(tabpage)) do
        if w ~= panel_win then target = w; break end
      end
    end
    if target == nil then
      vim.notify("[nvim-dapper] Output: no candidate source window", vim.log.levels.INFO)
      return
    end
    api.nvim_set_current_win(target)
    vim.cmd("keepalt edit " .. vim.fn.fnameescape(src))
    local ln  = entry.line   or 1
    local col = entry.column or 1
    pcall(api.nvim_win_set_cursor, target, { ln, math.max(0, col - 1) })
  end)

  action("clear-output", function(_ctx, _node)
    fetch.clear()
    if current_buf and api.nvim_buf_is_valid(current_buf) and namespace ~= nil then
      tree.render(current_buf, namespace, {})
    end
  end)
end

-- ─── Highlight groups ───────────────────────────────────────────────────────

local function define_highlights()
  api.nvim_set_hl(0, "DapperOutputStdout",    { default = true, link = "Normal" })
  api.nvim_set_hl(0, "DapperOutputStderr",    { default = true, link = "DiagnosticError" })
  api.nvim_set_hl(0, "DapperOutputConsole",   { default = true, link = "Comment" })
  api.nvim_set_hl(0, "DapperOutputTelemetry", { default = true, link = "NonText" })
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
  define_highlights()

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
  handlers  = {}
  keymaps_opt          = nil
  namespace            = nil
  source_win_candidate = nil
  current_buf          = nil
  registered           = false
  config = vim.deepcopy(CONFIG_DEFAULTS)
end

-- Re-export for direct test access.
M._conventions = conventions

return M
