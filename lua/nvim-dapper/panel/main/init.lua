--- Main panel for nvim-dapper.
---
--- Owns a single Neovim window and one scratch buffer per registered view.
--- Views are added via `panel.register_view(spec)`; switching between views is
--- O(1) (an `nvim_win_set_buf` call plus `on_blur` / `on_focus`).
---
--- ViewSpec shape (design.md D1):
---   {
---     id   = "variables",                  -- required, unique, kebab-case
---     name = "Variables",                  -- required, human-readable
---     render = function(buf, ctx) end,     -- required
---     on_mount   = function(buf, ctx) end, -- optional
---     on_unmount = function(buf, ctx) end, -- optional
---     on_focus   = function(buf, ctx) end, -- optional
---     on_blur    = function(buf, ctx) end, -- optional
---     on_session_event = function(buf, event, ctx) end, -- optional
---   }
---
--- The `ctx` table is allocated once per view at registration time and is the
--- same Lua table across every callback for that view ("View context is the
--- lifecycle handle"). Shape (design.md D3):
---   { panel, view_id, win, session, pane_id = 1 }
--- `pane_id` is hard-coded to 1 in v1; future multi-pane proposals extend
--- `ctx` without changing callback signatures.
---
--- `panel._reset()` is PRIVATE and exists only as a test hook. It is not part
--- of the public API and is not documented in docs/main-panel.md.
---
--- See docs/main-panel.md for the full API and lifecycle ordering.

local api = vim.api

local placement_adapters = require("nvim-dapper.panel.main.placement")

---Resolved through `require` at each call site so the test harness, which
---reloads `nvim-dapper.session` between cases, picks up the current module.
local function get_session()
  return require("nvim-dapper.session")
end

local AUGROUP_NAME    = "dapper-main-panel"
local SUBSCRIBER_ID   = "main-panel"
local HL_ACTIVE       = "DapperPanelActiveView"
local HL_INACTIVE     = "DapperPanelInactiveView"

local M = {}

-- ─── Private state (task 1.2) ───────────────────────────────────────────────

---@type table<string, table>
local views = {}            -- id -> spec
---@type string[]
local order = {}            -- insertion order
---@type table<string, integer>
local bufs = {}             -- id -> bufnr
---@type table<string, table>
local ctxs = {}             -- id -> ctx
---@type table<string, boolean>
local mounted = {}
---@type table<string, boolean>
local dirty = {}

local active_id = nil       ---@type string|nil
local last_active_id = nil  ---@type string|nil (survives session_terminated; cleared only by _reset)
local pending_panes_hint = nil ---@type string|nil

local panel_win = nil       ---@type integer|nil
local panel_placement = "bottom"
local geometry = { height = nil, width = nil }
local auto_open = false
local session_subscribed = false

-- ─── Internal helpers ───────────────────────────────────────────────────────

---@param id any
local function assert_known_view(id, fn)
  if type(id) ~= "string" or not views[id] then
    error(string.format("[nvim-dapper.panel.main] %s: unknown view id %q", fn, tostring(id)), 3)
  end
end

---@return integer|nil
local function get_panel_win()
  if panel_win and api.nvim_win_is_valid(panel_win) then
    return panel_win
  end
  return nil
end

-- ─── Winbar (tasks 8.1, 8.3) ─────────────────────────────────────────────────

local CLICK_HANDLER = "v:lua.require'nvim-dapper.panel.main'._winbar_click"

---Compose the winbar string. Each segment opens its own highlight group
---explicitly (design.md D6 "Literal segment composition") and wraps the
---segment in a click region so mouse clicks switch to that view.
---@return string
local function render_winbar()
  if #order == 0 then return "" end
  local parts = {}
  for i, id in ipairs(order) do
    local group = (id == active_id) and HL_ACTIVE or HL_INACTIVE
    parts[#parts + 1] = string.format(
      "%%%d@%s@%%#%s# %s %%X",
      i, CLICK_HANDLER, group, views[id].name
    )
  end
  return table.concat(parts)
end

local function update_winbar()
  local w = get_panel_win()
  if w then
    vim.wo[w].winbar = render_winbar()
  end
end

-- ─── Mount / unmount (tasks 5.1–5.3) ────────────────────────────────────────

---@param id string
local function mount_view(id)
  if mounted[id] then return end
  local spec = views[id]
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype  = "dapper-" .. id
  bufs[id] = buf
  if spec.on_mount then spec.on_mount(buf, ctxs[id]) end
  spec.render(buf, ctxs[id])
  mounted[id] = true
  dirty[id] = nil
end

---@param id string
local function unmount_view(id)
  local spec = views[id]
  local buf = bufs[id]
  if spec and spec.on_unmount and buf and api.nvim_buf_is_valid(buf) then
    pcall(spec.on_unmount, buf, ctxs[id])
  end
  if buf and api.nvim_buf_is_valid(buf) then
    api.nvim_buf_delete(buf, { force = true })
  end
  bufs[id] = nil
  mounted[id] = nil
  dirty[id] = nil
  if ctxs[id] then ctxs[id].win = nil end
end

-- ─── Close / open helpers (tasks 7.1–7.3) ───────────────────────────────────

---Run the in-panel cleanup half of close: fire on_blur on the active view and
---reset state. Does NOT call the placement adapter (caller decides).
local function in_panel_cleanup()
  if active_id then
    local spec = views[active_id]
    local ctx = ctxs[active_id]
    local buf = bufs[active_id]
    if spec and spec.on_blur and buf and api.nvim_buf_is_valid(buf) then
      pcall(spec.on_blur, buf, ctx)
    end
    if ctx then ctx.win = nil end
  end
  panel_win = nil
  active_id = nil
end

---@param target_id string
local function resolve_open_target(target_id)
  if target_id and views[target_id] then return target_id end
  if pending_panes_hint then
    local hint = pending_panes_hint
    pending_panes_hint = nil
    if views[hint] then
      return hint
    else
      vim.notify(
        string.format("[nvim-dapper.panel.main] panes hint references unregistered view %q; falling back", hint),
        vim.log.levels.WARN
      )
    end
  end
  if last_active_id and views[last_active_id] then
    return last_active_id
  end
  return order[1]
end

-- ─── Public API ─────────────────────────────────────────────────────────────

---Register a view. See module-level comment for the spec shape.
---@param spec table
function M.register_view(spec)
  if type(spec) ~= "table" then
    error("[nvim-dapper.panel.main] register_view: spec must be a table", 2)
  end
  for _, field in ipairs({ "id", "name", "render" }) do
    if spec[field] == nil then
      error(string.format("[nvim-dapper.panel.main] register_view: missing required field %q", field), 2)
    end
  end
  if type(spec.id) ~= "string" or spec.id == "" then
    error("[nvim-dapper.panel.main] register_view: id must be a non-empty string", 2)
  end
  if type(spec.name) ~= "string" or spec.name == "" then
    error("[nvim-dapper.panel.main] register_view: name must be a non-empty string", 2)
  end
  if type(spec.render) ~= "function" then
    error("[nvim-dapper.panel.main] register_view: render must be a function", 2)
  end
  if views[spec.id] then
    error(string.format("[nvim-dapper.panel.main] register_view: duplicate id %q", spec.id), 2)
  end
  views[spec.id] = spec
  order[#order + 1] = spec.id
  ctxs[spec.id] = {
    panel   = M,
    view_id = spec.id,
    win     = nil,
    session = get_session(),
    pane_id = 1,
  }
end

---Return a fresh shallow copy of the view ids in registration order.
---@return string[]
function M.list_views()
  local out = {}
  for i, id in ipairs(order) do out[i] = id end
  return out
end

---Return the active view id, or nil.
---@return string|nil
function M.current_view()
  return active_id
end

---@return boolean
function M.is_open()
  return get_panel_win() ~= nil
end

---@return integer|nil
function M.get_win()
  return get_panel_win()
end

---@param id string
function M.show_view(id)
  assert_known_view(id, "show_view")
  if not get_panel_win() then
    return M.open(id)
  end
  if id == active_id then return end

  local prev_id = active_id
  if prev_id then
    local prev_spec = views[prev_id]
    local prev_ctx = ctxs[prev_id]
    local prev_buf = bufs[prev_id]
    if prev_spec.on_blur and prev_buf and api.nvim_buf_is_valid(prev_buf) then
      local ok, err = pcall(prev_spec.on_blur, prev_buf, prev_ctx)
      if not ok then
        vim.notify(
          string.format("[nvim-dapper.panel.main] on_blur(%s) errored: %s", prev_id, tostring(err)),
          vim.log.levels.ERROR
        )
      end
    end
    -- I6: ctx.win goes nil immediately after on_blur returns, BEFORE
    -- mounting / focusing the next view.
    prev_ctx.win = nil
  end

  if not mounted[id] then
    mount_view(id)
  elseif dirty[id] then
    views[id].render(bufs[id], ctxs[id])
    dirty[id] = nil
  end

  ctxs[id].win = panel_win
  api.nvim_win_set_buf(panel_win, bufs[id])
  active_id = id
  last_active_id = id
  update_winbar()
  local spec = views[id]
  if spec.on_focus then spec.on_focus(bufs[id], ctxs[id]) end
end

---@param direction "next"|"prev"
function M.cycle_view(direction)
  if direction ~= "next" and direction ~= "prev" then
    error(string.format(
      "[nvim-dapper.panel.main] cycle_view: direction must be \"next\" or \"prev\" (got %s)",
      type(direction) == "string" and string.format("%q", direction) or tostring(direction)
    ), 2)
  end
  if #order <= 1 then return end

  local cur_idx = nil
  if active_id then
    for i, id in ipairs(order) do
      if id == active_id then cur_idx = i; break end
    end
  end
  cur_idx = cur_idx or 1

  local next_idx
  if direction == "next" then
    next_idx = (cur_idx % #order) + 1
  else
    next_idx = ((cur_idx - 2) % #order) + 1
  end
  M.show_view(order[next_idx])
end

---Request the panel to re-render `view_id`.
---@param view_id string
function M.request_redraw(view_id)
  assert_known_view(view_id, "request_redraw")
  if not mounted[view_id] then return end
  if view_id == active_id then
    views[view_id].render(bufs[view_id], ctxs[view_id])
    dirty[view_id] = nil
  else
    dirty[view_id] = true
  end
end

---Open the panel.
---@param target_id string|nil
function M.open(target_id)
  if get_panel_win() then
    api.nvim_set_current_win(panel_win)
    return
  end
  if #order == 0 then
    error(
      "[nvim-dapper.panel.main] cannot open main panel — no views registered. " ..
      "Call panel.register_view(...) first.",
      2
    )
  end

  local id = resolve_open_target(target_id)
  if not mounted[id] then
    mount_view(id)
  elseif dirty[id] then
    views[id].render(bufs[id], ctxs[id])
    dirty[id] = nil
  end

  local adapter = placement_adapters.get(panel_placement)
  panel_win = adapter.open(bufs[id], geometry)
  ctxs[id].win = panel_win
  active_id = id
  last_active_id = id
  update_winbar()

  local spec = views[id]
  if spec.on_focus then spec.on_focus(bufs[id], ctxs[id]) end
end

function M.close()
  local w = get_panel_win()
  if not w then return end
  local placement = placement_adapters.get(panel_placement)
  in_panel_cleanup()
  placement.close(w)
end

function M.toggle()
  if M.is_open() then
    M.close()
  else
    M.open()
  end
end

---Winbar click handler. Called by Neovim when the user clicks a view segment.
---`minwid` is the 1-based index into `order[]` encoded in the winbar string.
---@param minwid integer
function M._winbar_click(minwid, _clicks, _button, _mods)
  local id = order[minwid]
  if id then M.show_view(id) end
end

-- ─── Session-event handler (tasks 9.1–9.4) ──────────────────────────────────

---@param event table
local function on_session_event(event)
  -- Snapshot order so mid-dispatch register_view does not corrupt iteration.
  local snapshot = {}
  for i, id in ipairs(order) do snapshot[i] = id end
  for _, id in ipairs(snapshot) do
    local spec = views[id]
    if spec and mounted[id] and spec.on_session_event then
      local ok, err = pcall(spec.on_session_event, bufs[id], event, ctxs[id])
      if not ok then
        vim.notify(
          string.format("[nvim-dapper.panel.main] view %q on_session_event error: %s", id, tostring(err)),
          vim.log.levels.ERROR
        )
      end
    end
  end

  if auto_open and event.kind == "session_started" and not get_panel_win() and #order > 0 then
    local ok, err = pcall(M.open)
    if not ok then
      vim.notify(
        string.format("[nvim-dapper.panel.main] auto-open failed: %s", tostring(err)),
        vim.log.levels.ERROR
      )
    end
  end
end

-- ─── Static setup: commands, augroup, highlight defaults (tasks 2.3–2.4, 7.4, 10) ──

local function setup_static()
  local group = api.nvim_create_augroup(AUGROUP_NAME, { clear = true })

  api.nvim_create_user_command("DebugPanel", function() M.open() end, { force = true })
  api.nvim_create_user_command("DebugPanelToggle", function() M.toggle() end, { force = true })
  api.nvim_create_user_command("DebugPanelClose", function() M.close() end, { force = true })
  api.nvim_create_user_command("DebugView", function(opts)
    local id = opts.args
    if id == nil or id == "" or not views[id] then
      vim.notify(
        string.format("[nvim-dapper.panel.main] :DebugView: unknown view %q", tostring(id)),
        vim.log.levels.ERROR
      )
      return
    end
    M.show_view(id)
  end, {
    force = true,
    nargs = 1,
    complete = function() return M.list_views() end,
  })

  api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local closed = tonumber(ev.match)
      if not closed or not panel_win or closed ~= panel_win then return end
      in_panel_cleanup()
    end,
  })

  vim.cmd("hi default link " .. HL_ACTIVE .. " Title")
  vim.cmd("hi default link " .. HL_INACTIVE .. " Comment")
end

-- ─── Options validation (tasks 2.1, 2.2) ────────────────────────────────────

local ALLOWED_PLACEMENTS = { bottom = true, right = true, float = true }

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}

  local placement = opts.placement or "bottom"
  if not ALLOWED_PLACEMENTS[placement] then
    error(string.format(
      "[nvim-dapper.panel.main] setup: unsupported placement %q (allowed: 'bottom', 'right', 'float')",
      tostring(placement)), 2)
  end

  placement_adapters.validate_geometry(placement, opts.height, opts.width)

  panel_placement = placement
  geometry = { height = opts.height, width = opts.width }
  auto_open = opts.auto_open == true

  -- panes validation (deferred id resolution per spec).
  if opts.panes == nil then
    pending_panes_hint = nil
  else
    if type(opts.panes) ~= "table" or #opts.panes ~= 1 then
      error(
        "[nvim-dapper.panel.main] setup: main-panel v1 supports exactly one pane. " ..
        "Multi-pane rendering is a future proposal.",
        2
      )
    end
    local pane = opts.panes[1]
    if type(pane) ~= "table" or #pane ~= 1 or type(pane[1]) ~= "string" then
      error(
        "[nvim-dapper.panel.main] setup: main-panel v1 supports exactly one view per pane. " ..
        "Multi-pane rendering is a future proposal.",
        2
      )
    end
    pending_panes_hint = pane[1]
  end

  setup_static()

  -- Unsubscribe-before-subscribe so repeated setup never accumulates handlers
  -- and a fresh setup can swap the handler closure (carrying updated opts).
  if session_subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
  end
  get_session().subscribe(SUBSCRIBER_ID, on_session_event)
  session_subscribed = true
end

-- ─── Test reset hook (task 11) ──────────────────────────────────────────────

---PRIVATE. Test-only.
function M._reset()
  -- 1. Close panel window first (so wiping view buffers doesn't force a
  --    substitution in the still-attached panel window).
  local w = get_panel_win()
  if w then
    local placement = placement_adapters.get(panel_placement)
    placement.close(w)
  end
  panel_win = nil

  -- 2. Unmount every mounted view.
  for _, id in ipairs(order) do
    if mounted[id] then
      unmount_view(id)
    end
  end

  -- 3. Unsubscribe.
  if session_subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    session_subscribed = false
  end

  -- 4. Clear state.
  views = {}
  order = {}
  bufs = {}
  ctxs = {}
  mounted = {}
  dirty = {}
  active_id = nil
  last_active_id = nil
  pending_panes_hint = nil
  panel_placement = "bottom"
  geometry = { height = nil, width = nil }
  auto_open = false

  -- 5. Re-run static setup.
  setup_static()
end

-- Test-only: read access to internal ctxs (for I6 ordering tests).
function M._ctxs() return ctxs end

-- ─── Module initialisation ──────────────────────────────────────────────────

setup_static()

return M
