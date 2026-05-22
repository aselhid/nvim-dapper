--- Main panel for nvim-dapper.
---
--- Owns one or two Neovim windows (panes) and one scratch buffer per
--- registered view. Views are added via `panel.register_view(spec)`; switching
--- between views is O(1) (an `nvim_win_set_buf` call plus `on_blur` /
--- `on_focus`).
---
--- Layout:
---   - `layout = "single"` (default): one pane (`wins.left`). All registered
---     views participate in one switcher, in global insertion order.
---   - `layout = "split"`: two panes (`wins.left`, `wins.right`) in a 50/50
---     horizontal split inside the chosen placement region. Each pane has
---     its own active view, last-active view, and switcher list scoped to
---     views whose `pane` field matches.
---
--- ViewSpec shape:
---   {
---     id   = "variables",                  -- required, unique, kebab-case
---     name = "Variables",                  -- required, human-readable
---     render = function(buf, ctx) end,     -- required
---     pane = "left" | "right",             -- optional in single, required in split
---     on_mount   = function(buf, ctx) end, -- optional
---     on_unmount = function(buf, ctx) end, -- optional
---     on_focus   = function(buf, ctx) end, -- optional
---     on_blur    = function(buf, ctx) end, -- optional
---     on_session_event = function(buf, event, ctx) end, -- optional
---   }
---
--- See docs/main-panel.md for the full API and lifecycle ordering.

local api = vim.api

local placement_adapters = require("nvim-dapper.panel.main.placement")
local split_layout       = require("nvim-dapper.panel.main.split_layout")

---Resolved through `require` at each call site so the test harness, which
---reloads `nvim-dapper.session` between cases, picks up the current module.
local function get_session()
  return require("nvim-dapper.session")
end

local AUGROUP_NAME    = "dapper-main-panel"
local SUBSCRIBER_ID   = "main-panel"
local HL_ACTIVE       = "DapperPanelActiveView"
local HL_INACTIVE     = "DapperPanelInactiveView"

local PANES = { "left", "right" }

local M = {}

-- ─── Private state ──────────────────────────────────────────────────────────

---@type table<string, table>
local views = {}                 -- id -> spec
---@type string[]
local order = {}                 -- global insertion order
---@type table<string, string[]>
local order_by_pane = { left = {}, right = {} }
---@type table<string, integer>
local bufs = {}                  -- id -> bufnr
---@type table<string, table>
local ctxs = {}                  -- id -> ctx
---@type table<string, boolean>
local mounted = {}
---@type table<string, boolean>
local dirty = {}

---@type table<string, string|nil>
local active = { left = nil, right = nil }
---@type table<string, string|nil>
local last_active = { left = nil, right = nil }

---@type table<string, integer|nil>
local wins = { left = nil, right = nil }

local panel_layout    = "single"           ---@type "single"|"split"
local panel_placement = "bottom"
local geometry = { height = nil, width = nil }
local auto_open = false
local session_subscribed = false

---@type { left: string|nil, right: string|nil }|nil
local pending_panes_hint = nil

-- ─── Internal helpers ───────────────────────────────────────────────────────

---@param id any
local function assert_known_view(id, fn)
  if type(id) ~= "string" or not views[id] then
    error(string.format("[nvim-dapper.panel.main] %s: unknown view id %q", fn, tostring(id)), 3)
  end
end

---@param pane any
local function assert_pane_name(pane, fn)
  if pane ~= "left" and pane ~= "right" then
    error(string.format(
      "[nvim-dapper.panel.main] %s: unknown pane %q (expected \"left\" or \"right\")",
      fn, tostring(pane)), 3)
  end
end

---@param w integer|nil
---@return integer|nil
local function valid_win(w)
  if w and api.nvim_win_is_valid(w) then return w end
  return nil
end

---@return integer|nil
local function get_left_win()  return valid_win(wins.left)  end
---@return integer|nil
local function get_right_win() return valid_win(wins.right) end

---@return boolean
local function panel_open()
  return get_left_win() ~= nil or get_right_win() ~= nil
end

---Determine which pane the currently-focused window belongs to.
---@return "left"|"right"|nil
local function focused_pane()
  local cur = api.nvim_get_current_win()
  if cur == wins.left  and valid_win(cur) then return "left"  end
  if cur == wins.right and valid_win(cur) then return "right" end
  return nil
end

---For accessors that need a deterministic pane when focus is outside both.
---@return "left"|"right"|nil
local function focused_pane_or_default()
  local fp = focused_pane()
  if fp then return fp end
  if get_left_win()  then return "left"  end
  if get_right_win() then return "right" end
  return nil
end

---@param id string
---@return "left"|"right"|nil
local function pane_of(id)
  local spec = views[id]
  if not spec then return nil end
  if panel_layout == "split" then return spec.pane end
  -- single layout: spec.pane recorded but logical pane is always "left"
  return "left"
end

-- ─── Winbar ─────────────────────────────────────────────────────────────────

local CLICK_HANDLER = "v:lua.require'nvim-dapper.panel.main'._winbar_click"

-- `minwid` from winbar clicks must be a small integer; we encode each
-- visible segment as a monotonic counter into `_click_table`, rebuilt on
-- every winbar render so cross-pane indices remain unambiguous.
local _click_table = {}

local function render_winbar(pane)
  local list = (panel_layout == "split") and order_by_pane[pane] or order
  if #list == 0 then return "" end
  local act = active[pane]
  local parts = {}
  for _, id in ipairs(list) do
    local group = (id == act) and HL_ACTIVE or HL_INACTIVE
    local idx = #_click_table + 1
    _click_table[idx] = id
    parts[#parts + 1] = string.format(
      "%%%d@%s@%%#%s# %s %%X",
      idx, CLICK_HANDLER, group, views[id].name
    )
  end
  return table.concat(parts)
end

local function update_winbar()
  _click_table = {}
  if panel_layout == "split" then
    local lw = get_left_win()
    local rw = get_right_win()
    if lw then vim.wo[lw].winbar = render_winbar("left")  end
    if rw then vim.wo[rw].winbar = render_winbar("right") end
  else
    local lw = get_left_win()
    if lw then vim.wo[lw].winbar = render_winbar("left") end
  end
end

-- ─── Mount / unmount ────────────────────────────────────────────────────────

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

-- ─── Close helpers ──────────────────────────────────────────────────────────

---Fire on_blur for `pane`'s active view, then clear pane state.
---@param pane "left"|"right"
local function blur_and_clear_pane(pane)
  local id = active[pane]
  if id then
    local spec = views[id]
    local ctx  = ctxs[id]
    local buf  = bufs[id]
    if spec and spec.on_blur and buf and api.nvim_buf_is_valid(buf) then
      pcall(spec.on_blur, buf, ctx)
    end
    if ctx then ctx.win = nil end
  end
  wins[pane] = nil
  active[pane] = nil
end

---Run the in-panel cleanup half of close for ALL active panes. Does NOT
---call the placement adapter (caller decides which windows to close).
local function in_panel_cleanup()
  blur_and_clear_pane("left")
  blur_and_clear_pane("right")
end

-- ─── Initial-view resolution ────────────────────────────────────────────────

---@param pane "left"|"right"
---@param hint string|nil
---@param notified_unresolved table<string, true>  shared dedupe set
---@return string|nil id
local function resolve_pane_initial(pane, hint, notified_unresolved)
  local list = (panel_layout == "split") and order_by_pane[pane] or order
  if hint then
    local spec = views[hint]
    if spec then
      if panel_layout == "split" and spec.pane ~= pane then
        error(string.format(
          "[nvim-dapper.panel.main] open: configured panes id %q declares pane=%q but is configured for pane %q",
          hint, tostring(spec.pane), pane), 0)
      end
      return hint
    elseif not notified_unresolved[hint] then
      notified_unresolved[hint] = true
      vim.notify(
        string.format("[nvim-dapper.panel.main] panes hint references unregistered view %q; falling back", hint),
        vim.log.levels.WARN
      )
    end
  end
  if last_active[pane] and views[last_active[pane]] then
    return last_active[pane]
  end
  return list[1]
end

-- ─── Public API: registration ───────────────────────────────────────────────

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
  if spec.pane ~= nil and spec.pane ~= "left" and spec.pane ~= "right" then
    error(string.format(
      "[nvim-dapper.panel.main] register_view: invalid pane %q (expected \"left\" or \"right\")",
      tostring(spec.pane)), 2)
  end
  if panel_layout == "split" and spec.pane == nil then
    error(string.format(
      "[nvim-dapper.panel.main] register_view: view %q is missing required `pane` field under layout = \"split\"",
      spec.id), 2)
  end

  views[spec.id] = spec
  order[#order + 1] = spec.id
  if spec.pane then
    table.insert(order_by_pane[spec.pane], spec.id)
  end
  ctxs[spec.id] = {
    panel   = M,
    view_id = spec.id,
    win     = nil,
    session = get_session(),
    pane    = spec.pane,
    pane_id = (spec.pane == "right") and 2 or 1,
  }
end

-- ─── Public API: state-read accessors ───────────────────────────────────────

---@param pane "left"|"right"|nil
---@return string[]
function M.list_views(pane)
  if pane == nil then
    local out = {}
    for i, id in ipairs(order) do out[i] = id end
    return out
  end
  assert_pane_name(pane, "list_views")
  local out = {}
  for i, id in ipairs(order_by_pane[pane]) do out[i] = id end
  return out
end

---Return the active view id of the focused pane, falling back to left.
---@return string|nil
function M.current_view()
  if not panel_open() then return nil end
  local p = focused_pane_or_default()
  if not p then return nil end
  return active[p]
end

---@param pane "left"|"right"
---@return string|nil
function M.pane_view(pane)
  assert_pane_name(pane, "pane_view")
  if not panel_open() then return nil end
  return active[pane]
end

---@param pane "left"|"right"
---@return integer|nil
function M.pane_win(pane)
  assert_pane_name(pane, "pane_win")
  return valid_win(wins[pane])
end

---@return boolean
function M.is_open()
  return panel_open()
end

---@return integer|nil
function M.get_win()
  if not panel_open() then return nil end
  local p = focused_pane_or_default()
  if not p then return get_left_win() or get_right_win() end
  return valid_win(wins[p]) or get_left_win() or get_right_win()
end

-- ─── Public API: switching ──────────────────────────────────────────────────

---@param id string
function M.show_view(id)
  assert_known_view(id, "show_view")
  if not panel_open() then
    M.open(id)
    return
  end

  local target_pane = pane_of(id) or "left"
  local prev_id = active[target_pane]
  if id == prev_id then
    -- still focus the target pane (so cross-pane show_view is reliable)
    local w = valid_win(wins[target_pane])
    if w then api.nvim_set_current_win(w) end
    return
  end

  if prev_id then
    local prev_spec = views[prev_id]
    local prev_ctx  = ctxs[prev_id]
    local prev_buf  = bufs[prev_id]
    if prev_spec.on_blur and prev_buf and api.nvim_buf_is_valid(prev_buf) then
      local ok, err = pcall(prev_spec.on_blur, prev_buf, prev_ctx)
      if not ok then
        vim.notify(
          string.format("[nvim-dapper.panel.main] on_blur(%s) errored: %s", prev_id, tostring(err)),
          vim.log.levels.ERROR
        )
      end
    end
    prev_ctx.win = nil
  end

  if not mounted[id] then
    mount_view(id)
  elseif dirty[id] then
    views[id].render(bufs[id], ctxs[id])
    dirty[id] = nil
  end

  local target_win = valid_win(wins[target_pane])
  if not target_win then return end  -- pane not open; should not happen here
  api.nvim_set_current_win(target_win)
  ctxs[id].win = target_win
  api.nvim_win_set_buf(target_win, bufs[id])
  active[target_pane] = id
  last_active[target_pane] = id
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

  local list, pane
  if panel_layout == "split" then
    pane = focused_pane()
    if not pane then return end  -- no-op when cursor is outside both panes
    list = order_by_pane[pane]
  else
    pane = "left"
    list = order
  end
  if #list <= 1 then return end

  local cur = active[pane]
  local cur_idx = nil
  if cur then
    for i, id in ipairs(list) do
      if id == cur then cur_idx = i; break end
    end
  end
  cur_idx = cur_idx or 1

  local next_idx
  if direction == "next" then
    next_idx = (cur_idx % #list) + 1
  else
    next_idx = ((cur_idx - 2) % #list) + 1
  end
  M.show_view(list[next_idx])
end

---Request the panel to re-render `view_id`.
---@param view_id string
function M.request_redraw(view_id)
  assert_known_view(view_id, "request_redraw")
  if not mounted[view_id] then return end
  local pane = pane_of(view_id) or "left"
  if view_id == active[pane] then
    views[view_id].render(bufs[view_id], ctxs[view_id])
    dirty[view_id] = nil
  else
    dirty[view_id] = true
  end
end

-- ─── Public API: open / close ───────────────────────────────────────────────

---@param target_id string|nil
function M.open(target_id)
  if panel_open() then
    local p = focused_pane_or_default()
    if p and valid_win(wins[p]) then
      api.nvim_set_current_win(wins[p])
    end
    return
  end
  if #order == 0 then
    error(
      "[nvim-dapper.panel.main] cannot open main panel — no views registered. " ..
      "Call panel.register_view(...) first.",
      2
    )
  end

  if panel_layout == "split" then
    -- Both panes must have ≥ 1 registered view.
    for _, pane in ipairs(PANES) do
      if #order_by_pane[pane] == 0 then
        error(string.format(
          "[nvim-dapper.panel.main] cannot open main panel — pane %q has zero registered views",
          pane), 2)
      end
    end

    local notified = {}
    -- target_id, if given, seeds its owning pane.
    local seed_left  = pending_panes_hint and pending_panes_hint.left  or nil
    local seed_right = pending_panes_hint and pending_panes_hint.right or nil
    if target_id and views[target_id] then
      local tp = pane_of(target_id)
      if tp == "left"  then seed_left  = target_id end
      if tp == "right" then seed_right = target_id end
    end

    local left_id  = resolve_pane_initial("left",  seed_left,  notified)
    local right_id = resolve_pane_initial("right", seed_right, notified)

    -- Clear panes hint after first resolution
    pending_panes_hint = nil

    if not left_id or not right_id then
      error("[nvim-dapper.panel.main] open: failed to resolve initial views for split layout", 2)
    end

    -- Mount both panes' initial views BEFORE creating windows.
    for _, id in ipairs({ left_id, right_id }) do
      if not mounted[id] then mount_view(id)
      elseif dirty[id] then views[id].render(bufs[id], ctxs[id]); dirty[id] = nil end
    end

    local adapter = placement_adapters.get(panel_placement)
    local left_win = adapter.open(bufs[left_id], geometry)
    wins.left = left_win
    ctxs[left_id].win = left_win
    active.left = left_id
    last_active.left = left_id

    local right_win = split_layout.split(left_win, bufs[right_id])
    wins.right = right_win
    ctxs[right_id].win = right_win
    active.right = right_id
    last_active.right = right_id

    update_winbar()

    -- Focus left pane by default.
    api.nvim_set_current_win(left_win)
    if views[left_id].on_focus then
      views[left_id].on_focus(bufs[left_id], ctxs[left_id])
    end
  else
    -- Single layout (legacy path).
    local notified = {}
    local hint = pending_panes_hint and pending_panes_hint.left or nil
    pending_panes_hint = nil
    local id = (target_id and views[target_id]) and target_id
            or resolve_pane_initial("left", hint, notified)
            or order[1]
    if not id then
      error("[nvim-dapper.panel.main] open: no view resolvable for single layout", 2)
    end

    if not mounted[id] then mount_view(id)
    elseif dirty[id] then views[id].render(bufs[id], ctxs[id]); dirty[id] = nil end

    local adapter = placement_adapters.get(panel_placement)
    local w = adapter.open(bufs[id], geometry)
    wins.left = w
    ctxs[id].win = w
    active.left = id
    last_active.left = id
    update_winbar()
    local spec = views[id]
    if spec.on_focus then spec.on_focus(bufs[id], ctxs[id]) end
  end
end

function M.close()
  if not panel_open() then return end
  local placement = placement_adapters.get(panel_placement)
  local left_win  = get_left_win()
  local right_win = get_right_win()
  in_panel_cleanup()
  if left_win  and api.nvim_win_is_valid(left_win)  then placement.close(left_win)  end
  if right_win and api.nvim_win_is_valid(right_win) then
    if api.nvim_win_is_valid(right_win) then
      api.nvim_win_close(right_win, true)
    end
  end
end

function M.toggle()
  if M.is_open() then
    M.close()
  else
    M.open()
  end
end

---@param minwid integer
function M._winbar_click(minwid, _clicks, _button, _mods)
  local id = _click_table[minwid]
  if id then M.show_view(id) end
end

-- ─── Session-event handler ──────────────────────────────────────────────────

---@param event table
local function on_session_event(event)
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

  if auto_open and event.kind == "session_started" and not panel_open() and #order > 0 then
    local ok, err = pcall(M.open)
    if not ok then
      vim.notify(
        string.format("[nvim-dapper.panel.main] auto-open failed: %s", tostring(err)),
        vim.log.levels.ERROR
      )
    end
  end
end

-- ─── Static setup ───────────────────────────────────────────────────────────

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
      if not closed then return end
      local was_left  = (closed == wins.left)
      local was_right = (closed == wins.right)
      if not was_left and not was_right then return end

      if panel_layout == "split" and (was_left or was_right) then
        -- Close-as-unit: close the surviving pane in the same tick and fire
        -- on_blur on both panes' active views.
        local other_win = was_left and get_right_win() or get_left_win()
        in_panel_cleanup()
        if other_win and api.nvim_win_is_valid(other_win) then
          pcall(api.nvim_win_close, other_win, true)
        end
      else
        -- Single layout: fire on_blur for left pane only.
        blur_and_clear_pane("left")
      end
    end,
  })

  vim.cmd("hi default link " .. HL_ACTIVE .. " Title")
  vim.cmd("hi default link " .. HL_INACTIVE .. " Comment")
end

-- ─── Options validation ─────────────────────────────────────────────────────

local ALLOWED_PLACEMENTS = { bottom = true, right = true, float = true }
local ALLOWED_LAYOUTS    = { single = true, split  = true }

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}

  local placement = opts.placement or "bottom"
  if not ALLOWED_PLACEMENTS[placement] then
    error(string.format(
      "[nvim-dapper.panel.main] setup: unsupported placement %q (allowed: 'bottom', 'right', 'float')",
      tostring(placement)), 2)
  end

  local layout = opts.layout or "single"
  if not ALLOWED_LAYOUTS[layout] then
    error(string.format(
      "[nvim-dapper.panel.main] setup: unsupported layout %q (allowed: 'single', 'split')",
      tostring(layout)), 2)
  end

  placement_adapters.validate_geometry(placement, opts.height, opts.width)

  panel_placement = placement
  panel_layout    = layout
  geometry = { height = opts.height, width = opts.width }
  auto_open = opts.auto_open == true

  -- panes validation (deferred id resolution per spec).
  if opts.panes == nil then
    pending_panes_hint = nil
  else
    if type(opts.panes) ~= "table" then
      error("[nvim-dapper.panel.main] setup: panes must be a list of 1-2 entries", 2)
    end
    local n = #opts.panes
    if n < 1 or n > 2 then
      error(string.format(
        "[nvim-dapper.panel.main] setup: panes must have 1 or 2 entries (got %d)", n), 2)
    end
    if n == 2 and layout ~= "split" then
      error(
        "[nvim-dapper.panel.main] setup: two-entry `panes` requires layout = \"split\"",
        2
      )
    end
    if n == 1 and layout == "split" then
      error(
        "[nvim-dapper.panel.main] setup: single-entry `panes` is incompatible with layout = \"split\"",
        2
      )
    end
    for i, entry in ipairs(opts.panes) do
      if type(entry) ~= "table" or #entry ~= 1 or type(entry[1]) ~= "string" then
        error(string.format(
          "[nvim-dapper.panel.main] setup: panes[%d] must contain exactly one view id string", i), 2)
      end
    end
    if n == 1 then
      pending_panes_hint = { left = opts.panes[1][1] }
    else
      pending_panes_hint = { left = opts.panes[1][1], right = opts.panes[2][1] }
    end
  end

  setup_static()

  if session_subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
  end
  get_session().subscribe(SUBSCRIBER_ID, on_session_event)
  session_subscribed = true
end

-- ─── Test reset hook ────────────────────────────────────────────────────────

---PRIVATE. Test-only.
function M._reset()
  -- 1. Close panel windows.
  local lw = get_left_win()
  local rw = get_right_win()
  if lw then pcall(api.nvim_win_close, lw, true) end
  if rw then pcall(api.nvim_win_close, rw, true) end
  wins.left, wins.right = nil, nil

  -- 2. Unmount every mounted view.
  for _, id in ipairs(order) do
    if mounted[id] then unmount_view(id) end
  end

  -- 3. Unsubscribe.
  if session_subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    session_subscribed = false
  end

  -- 4. Clear state.
  views = {}
  order = {}
  order_by_pane = { left = {}, right = {} }
  bufs = {}
  ctxs = {}
  mounted = {}
  dirty = {}
  active = { left = nil, right = nil }
  last_active = { left = nil, right = nil }
  pending_panes_hint = nil
  panel_placement = "bottom"
  panel_layout = "single"
  geometry = { height = nil, width = nil }
  auto_open = false

  setup_static()
end

-- Test-only: read access to internal ctxs.
function M._ctxs() return ctxs end

-- ─── Module initialisation ──────────────────────────────────────────────────

setup_static()

return M
