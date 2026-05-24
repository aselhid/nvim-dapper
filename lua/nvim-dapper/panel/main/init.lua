--- Main panel for nvim-dapper.
---
--- Owns one or more indexed panel split windows and one scratch buffer per
--- registered view. Layout assignment is configured with `panel.splits`;
--- omitting it creates one split containing all registered views.

local api = vim.api

local placement_adapters = require("nvim-dapper.panel.main.placement")
local split_layout       = require("nvim-dapper.panel.main.split_layout")

local function get_session()
  return require("nvim-dapper.session")
end

local AUGROUP_NAME  = "dapper-main-panel"
local SUBSCRIBER_ID = "main-panel"
local HL_ACTIVE     = "DapperPanelActiveView"
local HL_INACTIVE   = "DapperPanelInactiveView"

local M = {}

-- Private state.

---@type table<string, table>
local views = {}
---@type string[]
local order = {}
---@type table<string, integer>
local configured_view_to_split = {}
---@type table[]|nil
local split_config = nil
---@type string[][]
local order_by_split = {}
---@type table<string, integer>
local view_to_split = {}
---@type table<string, integer>
local bufs = {}
---@type table<string, table>
local ctxs = {}
---@type table<string, boolean>
local mounted = {}
---@type table<string, boolean>
local dirty = {}
---@type table<integer, string|nil>
local active = {}
---@type table<integer, string|nil>
local last_active = {}
---@type table<integer, integer|nil>
local wins = {}

local panel_placement = "bottom"
local geometry = { height = nil, width = nil }
local auto_open = false
local session_subscribed = false
local suppress_focus_autocmd = false

-- Helpers.

---@param t string[]
---@return string[]
local function copy_list(t)
  local out = {}
  for i, v in ipairs(t) do out[i] = v end
  return out
end

---@param id any
---@param fn string
local function assert_known_view(id, fn)
  if type(id) ~= "string" or not views[id] then
    error(string.format("[nvim-dapper.panel.main] %s: unknown view id %q", fn, tostring(id)), 3)
  end
end

---@param index any
---@param fn string
local function assert_split_index(index, fn)
  if type(index) ~= "number" or index < 1 or index % 1 ~= 0 then
    error(string.format(
      "[nvim-dapper.panel.main] %s: invalid split index %q (expected a positive integer)",
      fn, tostring(index)), 3)
  end
end

---@param w integer|nil
---@return integer|nil
local function valid_win(w)
  if w and api.nvim_win_is_valid(w) then return w end
  return nil
end

---@param win integer
local function set_current_win_suppressed(win)
  suppress_focus_autocmd = true
  local ok, err = pcall(api.nvim_set_current_win, win)
  suppress_focus_autocmd = false
  if not ok then error(err, 2) end
end

---@return boolean
local function panel_open()
  for i, w in ipairs(wins) do
    if valid_win(w) then
      wins[i] = w
      return true
    end
  end
  return false
end

---@return integer|nil
local function focused_split()
  local cur = api.nvim_get_current_win()
  for i, w in ipairs(wins) do
    if cur == w and valid_win(w) then return i end
  end
  return nil
end

---@return integer|nil
local function focused_split_or_default()
  local split = focused_split()
  if split then return split end
  for i, w in ipairs(wins) do
    if valid_win(w) then return i end
  end
  return nil
end

---@param win integer|nil
---@return integer|nil
local function split_for_win(win)
  if not valid_win(win) then return nil end
  for i, panel_win in ipairs(wins) do
    if win == panel_win and valid_win(panel_win) then return i end
  end
  return nil
end

---@return string[][]
local function configured_orders()
  if not split_config then return { copy_list(order) } end
  local out = {}
  for i, spec in ipairs(split_config) do
    out[i] = copy_list(spec.views)
  end
  return out
end

---@param id string
---@param orders string[][]|nil
---@return integer|nil
local function find_split_for_view(id, orders)
  if orders then
    for i, list in ipairs(orders) do
      for _, view_id in ipairs(list) do
        if view_id == id then return i end
      end
    end
    return nil
  end
  if split_config then return configured_view_to_split[id] end
  return views[id] and 1 or nil
end

---@return string[][]
local function resolve_split_orders()
  local resolved = {}
  view_to_split = {}

  if not split_config then
    resolved[1] = copy_list(order)
    for _, id in ipairs(order) do view_to_split[id] = 1 end
    return resolved
  end

  for i, spec in ipairs(split_config) do
    resolved[i] = {}
    for j, id in ipairs(spec.views) do
      if not views[id] then
        error(string.format("[nvim-dapper.panel.main] open: configured split view %q is not registered", id), 3)
      end
      resolved[i][j] = id
      view_to_split[id] = i
    end
  end
  return resolved
end

---@param split integer
---@param id string|nil
---@return boolean
local function split_contains(split, id)
  if not id or not order_by_split[split] then return false end
  for _, view_id in ipairs(order_by_split[split]) do
    if view_id == id then return true end
  end
  return false
end

---@param split integer
---@param target_id string|nil
---@return string
local function initial_view_for_split(split, target_id)
  if target_id and find_split_for_view(target_id, order_by_split) == split then
    return target_id
  end
  if split_contains(split, last_active[split]) then
    return last_active[split]
  end
  return order_by_split[split][1]
end

---@param placement string
---@return "horizontal"|"vertical"
local function orientation_for_placement(placement)
  if placement == "right" then return "vertical" end
  return "horizontal"
end

-- Statusline.

---@param value any
---@return string|nil
local function display_string(value)
  if value == nil or value == vim.NIL then return nil end
  local s = tostring(value)
  if s == "" then return nil end
  return s
end

---@param value string
---@return string
local function statusline_escape(value)
  return value:gsub("%%", "%%%%")
end

---@param status table
---@return string
local function format_statusline(status)
  status = status or {}
  local state = status.state or "idle"
  local label = status.label or "IDLE"
  local head
  if state == "running" then
    head = "● " .. label
  elseif state == "paused" then
    head = "⏸ " .. label
    if status.location then head = head .. " " .. tostring(status.location) end
  elseif state == "stopped" then
    head = "✕ " .. label
  else
    head = label
  end

  local parts = { head }
  local profile = display_string(status.profile)
  local detail
  if status.pid ~= nil then
    detail = "PID: " .. tostring(status.pid)
  elseif status.connection then
    detail = "✈ " .. tostring(status.connection)
  elseif status.target then
    detail = tostring(status.target)
  end

  if profile then
    local profile_part = "Profile: " .. profile
    if detail then profile_part = profile_part .. " (" .. detail .. ")" end
    parts[#parts + 1] = profile_part
  elseif detail then
    parts[#parts + 1] = detail
  end

  return "%#" .. HL_ACTIVE .. "#" .. statusline_escape(table.concat(parts, " | ")) .. "%*"
end

---@return integer|nil
local function status_carrier_split()
  if #wins == 0 then return nil end
  if orientation_for_placement(panel_placement) == "vertical" then
    for i = #wins, 1, -1 do
      if valid_win(wins[i]) then return i end
    end
    return nil
  end
  for i, win in ipairs(wins) do
    if valid_win(win) then return i end
  end
  return nil
end

local function update_statuslines()
  local carrier = status_carrier_split()
  if not carrier then return end
  local line = format_statusline(get_session().current_status())
  for split, win in ipairs(wins) do
    if valid_win(win) then
      vim.wo[win].statusline = (split == carrier) and line or " "
    end
  end
end

-- Winbar.

local CLICK_HANDLER = "v:lua.require'nvim-dapper.panel.main'._winbar_click"
local _click_table = {}

---@param split integer
---@return string
local function render_winbar(split)
  local list = order_by_split[split] or {}
  if #list == 0 then return "" end
  local parts = {}
  for _, id in ipairs(list) do
    local group = (id == active[split]) and HL_ACTIVE or HL_INACTIVE
    local idx = #_click_table + 1
    _click_table[idx] = { split = split, id = id }
    parts[#parts + 1] = string.format(
      "%%%d@%s@%%#%s# %s %%X",
      idx, CLICK_HANDLER, group, views[id].name
    )
  end
  return table.concat(parts)
end

local function update_winbar()
  _click_table = {}
  for split, win in ipairs(wins) do
    if valid_win(win) then
      vim.wo[win].winbar = render_winbar(split)
    end
  end
end

-- Mount / unmount.

---@param id string
local function mount_view(id)
  if mounted[id] then return end
  local spec = views[id]
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = "dapper-" .. id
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
  if ctxs[id] then
    ctxs[id].win = nil
    ctxs[id].split_id = nil
  end
end

---@param id string
---@param split integer
---@param win integer|nil
local function ensure_mounted_for_split(id, split, win)
  local ctx = ctxs[id]
  ctx.split_id = split
  ctx.win = win
  if not mounted[id] then
    mount_view(id)
  elseif dirty[id] then
    views[id].render(bufs[id], ctx)
    dirty[id] = nil
  end
end

---@param split integer
---@param id string
local function activate_split_view(split, id)
  local target_win = valid_win(wins[split])
  if not target_win then return end

  local prev_id = active[split]
  if id == prev_id then
    api.nvim_set_current_win(target_win)
    return
  end

  if prev_id then
    local prev_spec = views[prev_id]
    local prev_ctx = ctxs[prev_id]
    local prev_buf = bufs[prev_id]
    prev_ctx.win = target_win
    prev_ctx.split_id = split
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
    prev_ctx.split_id = nil
  end

  ensure_mounted_for_split(id, split, target_win)
  set_current_win_suppressed(target_win)
  api.nvim_win_set_buf(target_win, bufs[id])
  active[split] = id
  last_active[split] = id
  update_winbar()
  update_statuslines()
  local spec = views[id]
  if spec.on_focus then spec.on_focus(bufs[id], ctxs[id]) end
end

local function refocus_current_split()
  if suppress_focus_autocmd then return end
  local win = valid_win(api.nvim_get_current_win())
  local split = split_for_win(win)
  if not split then return end
  local id = active[split]
  if not id then return end
  local buf = bufs[id]
  if not buf or not api.nvim_buf_is_valid(buf) then return end
  if api.nvim_win_get_buf(win) ~= buf then return end

  local ctx = ctxs[id]
  ctx.win = win
  ctx.split_id = split
  local spec = views[id]
  if spec.on_focus then spec.on_focus(buf, ctx) end
end

-- Cleanup.

---@param split integer
local function blur_and_clear_split(split)
  local id = active[split]
  if id then
    local spec = views[id]
    local ctx = ctxs[id]
    local buf = bufs[id]
    if ctx then
      ctx.win = valid_win(wins[split])
      ctx.split_id = split
    end
    if spec and spec.on_blur and buf and api.nvim_buf_is_valid(buf) then
      pcall(spec.on_blur, buf, ctx)
    end
    if ctx then
      ctx.win = nil
      ctx.split_id = nil
    end
  end
  active[split] = nil
  wins[split] = nil
end

local function in_panel_cleanup()
  for i = 1, math.max(#wins, #active) do
    blur_and_clear_split(i)
  end
end

local function close_known_windows()
  local to_close = {}
  for i, w in ipairs(wins) do
    if valid_win(w) then to_close[#to_close + 1] = w end
    wins[i] = nil
  end
  for _, w in ipairs(to_close) do
    if api.nvim_win_is_valid(w) then
      pcall(api.nvim_win_close, w, true)
    end
  end
end

-- Public API: registration.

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
  if spec.pane ~= nil or spec.split ~= nil then
    error("[nvim-dapper.panel.main] register_view: split assignment belongs in panel.splits", 2)
  end

  views[spec.id] = spec
  order[#order + 1] = spec.id
  ctxs[spec.id] = {
    panel = M,
    view_id = spec.id,
    win = nil,
    session = get_session(),
    split_id = nil,
  }
end

-- Public API: state-read accessors.

---@param index integer|nil
---@return string[]
function M.list_views(index)
  if index == nil then return copy_list(order) end
  assert_split_index(index, "list_views")
  local orders = (#order_by_split > 0) and order_by_split or configured_orders()
  if index > #orders then
    error(string.format("[nvim-dapper.panel.main] list_views: invalid split index %d", index), 2)
  end
  return copy_list(orders[index])
end

---@return string|nil
function M.current_view()
  if not panel_open() then return nil end
  local split = focused_split_or_default()
  return split and active[split] or nil
end

---@param index integer
---@return string|nil
function M.split_view(index)
  assert_split_index(index, "split_view")
  if not panel_open() then return nil end
  return active[index]
end

---@param index integer
---@return integer|nil
function M.split_win(index)
  assert_split_index(index, "split_win")
  return valid_win(wins[index])
end

---@param win integer|nil
---@return boolean
function M.is_panel_win(win)
  return split_for_win(win) ~= nil
end

---@return boolean
function M.is_open()
  return panel_open()
end

---@return integer|nil
function M.get_win()
  if not panel_open() then return nil end
  local split = focused_split_or_default()
  return split and valid_win(wins[split]) or nil
end

-- Public API: switching.

---@param id string
function M.show_view(id)
  assert_known_view(id, "show_view")
  if not panel_open() then
    M.open(id)
    return
  end

  local target_split = find_split_for_view(id, order_by_split)
  if not target_split then
    error(string.format("[nvim-dapper.panel.main] show_view: view %q is not assigned to any configured split", id), 2)
  end

  local target_win = valid_win(wins[target_split])
  if not target_win then return end

  activate_split_view(target_split, id)
end

---@param direction "next"|"prev"
function M.cycle_view(direction)
  if direction ~= "next" and direction ~= "prev" then
    error(string.format(
      "[nvim-dapper.panel.main] cycle_view: direction must be \"next\" or \"prev\" (got %s)",
      type(direction) == "string" and string.format("%q", direction) or tostring(direction)
    ), 2)
  end
  if not panel_open() then return end
  local split = focused_split()
  if not split then return end
  local list = order_by_split[split] or {}
  if #list <= 1 then return end

  local cur = active[split]
  local cur_idx = 1
  for i, id in ipairs(list) do
    if id == cur then
      cur_idx = i
      break
    end
  end
  local next_idx
  if direction == "next" then
    next_idx = (cur_idx % #list) + 1
  else
    next_idx = ((cur_idx - 2) % #list) + 1
  end
  M.show_view(list[next_idx])
end

---@param view_id string
function M.request_redraw(view_id)
  assert_known_view(view_id, "request_redraw")
  if not mounted[view_id] then return end
  local split = view_to_split[view_id] or find_split_for_view(view_id, order_by_split)
  if split and active[split] == view_id then
    views[view_id].render(bufs[view_id], ctxs[view_id])
    dirty[view_id] = nil
  else
    dirty[view_id] = true
  end
end

-- Public API: open / close.

---@param target_id string|nil
function M.open(target_id)
  if target_id ~= nil then assert_known_view(target_id, "open") end
  if panel_open() then
    local split = focused_split_or_default()
    if split and valid_win(wins[split]) then
      update_statuslines()
      api.nvim_set_current_win(wins[split])
    end
    return
  end
  if #order == 0 then
    error(
      "[nvim-dapper.panel.main] cannot open main panel - no views registered. " ..
      "Call panel.register_view(...) first.",
      2
    )
  end

  order_by_split = resolve_split_orders()
  for i, list in ipairs(order_by_split) do
    if #list == 0 then
      error(string.format("[nvim-dapper.panel.main] open: split %d has zero registered views", i), 2)
    end
  end

  local target_split = target_id and find_split_for_view(target_id, order_by_split) or nil
  if target_id and not target_split then
    error(string.format("[nvim-dapper.panel.main] open: view %q is not assigned to any configured split", target_id), 2)
  end

  local initial_ids = {}
  for split = 1, #order_by_split do
    initial_ids[split] = initial_view_for_split(split, target_id)
  end
  local origin_win = valid_win(api.nvim_get_current_win())

  for split, id in ipairs(initial_ids) do
    ensure_mounted_for_split(id, split, nil)
  end

  local adapter = placement_adapters.get(panel_placement)
  local first_win = adapter.open(bufs[initial_ids[1]], geometry)
  local buffers = {}
  for i, id in ipairs(initial_ids) do buffers[i] = bufs[id] end

  local ok, created_or_err = pcall(split_layout.create, first_win, buffers,
    split_config or { {} }, orientation_for_placement(panel_placement))
  if not ok then
    if api.nvim_win_is_valid(first_win) then
      pcall(api.nvim_win_close, first_win, true)
    end
    wins = {}
    active = {}
    for _, id in ipairs(initial_ids) do
      if ctxs[id] then
        ctxs[id].win = nil
        ctxs[id].split_id = nil
      end
    end
    error(created_or_err, 2)
  end

  wins = created_or_err
  for split, id in ipairs(initial_ids) do
    if origin_win and valid_win(origin_win) then
      api.nvim_set_current_win(origin_win)
    end
    activate_split_view(split, id)
  end
  update_statuslines()
  set_current_win_suppressed(wins[target_split or 1])
end

function M.close()
  if not panel_open() then return end
  in_panel_cleanup()
  close_known_windows()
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
  local entry = _click_table[minwid]
  if entry and entry.id then
    M.show_view(entry.id)
  end
end

-- Session-event handler.

---@param event table
local function on_session_event(event)
  update_statuslines()

  local snapshot = copy_list(order)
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
    else
      update_statuslines()
    end
  end
end

-- Static setup.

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

      local matched = false
      local survivors = {}
      for i, w in ipairs(wins) do
        if w == closed then
          matched = true
        elseif valid_win(w) then
          survivors[#survivors + 1] = w
        end
      end
      if not matched then return end

      for i in ipairs(wins) do
        wins[i] = nil
      end

      in_panel_cleanup()
      for _, w in ipairs(survivors) do
        if api.nvim_win_is_valid(w) then
          pcall(api.nvim_win_close, w, true)
        end
      end
    end,
  })

  api.nvim_create_autocmd("WinEnter", {
    group = group,
    callback = refocus_current_split,
  })

  vim.cmd("hi default link " .. HL_ACTIVE .. " Title")
  vim.cmd("hi default link " .. HL_INACTIVE .. " Comment")
end

-- Options validation.

local ALLOWED_PLACEMENTS = { bottom = true, right = true, float = true }
local SPLIT_KEYS = { view = true, views = true, size = true }

---@param size any
local function validate_split_size(size)
  if size == nil then return end
  if type(size) == "number" then
    if size <= 0 or size % 1 ~= 0 then
      error(
        "[nvim-dapper.panel.main] setup: split size numbers must be positive integers; proportional sizes must use percent strings",
        3
      )
    end
    return
  end
  if type(size) == "string" then
    local pct = tonumber(size:match("^(%d+)%%$"))
    if pct and pct > 0 then return end
  end
  error(
    "[nvim-dapper.panel.main] setup: split size must be a positive integer cell count or positive percent string",
    3
  )
end

---@param splits any
---@return table[]|nil
local function normalize_splits(splits)
  if splits == nil then
    configured_view_to_split = {}
    return nil
  end
  if type(splits) ~= "table" or #splits == 0 then
    error("[nvim-dapper.panel.main] setup: splits must be a non-empty list", 3)
  end

  local normalized = {}
  local seen = {}
  configured_view_to_split = {}

  for i, split in ipairs(splits) do
    if type(split) ~= "table" then
      error(string.format("[nvim-dapper.panel.main] setup: splits[%d] must be a table", i), 3)
    end
    for key, _ in pairs(split) do
      if not SPLIT_KEYS[key] then
        error(string.format("[nvim-dapper.panel.main] setup: splits[%d] has unknown key %q", i, tostring(key)), 3)
      end
    end

    local has_view = split.view ~= nil
    local has_views = split.views ~= nil
    if has_view == has_views then
      error(string.format(
        "[nvim-dapper.panel.main] setup: splits[%d] must contain exactly one of `view` or `views`",
        i), 3)
    end

    local list = {}
    if has_view then
      if type(split.view) ~= "string" or split.view == "" then
        error(string.format("[nvim-dapper.panel.main] setup: splits[%d].view must be a non-empty string", i), 3)
      end
      list[1] = split.view
    else
      if type(split.views) ~= "table" or #split.views == 0 then
        error(string.format("[nvim-dapper.panel.main] setup: splits[%d].views must be a non-empty list", i), 3)
      end
      for j, id in ipairs(split.views) do
        if type(id) ~= "string" or id == "" then
          error(string.format("[nvim-dapper.panel.main] setup: splits[%d].views[%d] must be a non-empty string", i, j), 3)
        end
        list[j] = id
      end
    end

    for _, id in ipairs(list) do
      if seen[id] then
        error(string.format("[nvim-dapper.panel.main] setup: duplicate configured view id %q", id), 3)
      end
      seen[id] = true
      configured_view_to_split[id] = i
    end

    validate_split_size(split.size)
    normalized[i] = { views = list, size = split.size }
  end

  return normalized
end

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}

  if opts.layout ~= nil then
    error("[nvim-dapper.panel.main] setup: `layout` is no longer supported; use `splits` instead", 2)
  end
  if opts.panes ~= nil then
    error("[nvim-dapper.panel.main] setup: `panes` is no longer supported; use `splits` instead", 2)
  end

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
  split_config = normalize_splits(opts.splits)
  order_by_split = {}
  view_to_split = {}

  setup_static()

  if session_subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
  end
  get_session().subscribe(SUBSCRIBER_ID, on_session_event)
  session_subscribed = true
end

-- Test reset hook.

function M._reset()
  close_known_windows()

  for _, id in ipairs(order) do
    if mounted[id] then unmount_view(id) end
  end

  if session_subscribed then
    get_session().unsubscribe(SUBSCRIBER_ID)
    session_subscribed = false
  end

  views = {}
  order = {}
  configured_view_to_split = {}
  split_config = nil
  order_by_split = {}
  view_to_split = {}
  bufs = {}
  ctxs = {}
  mounted = {}
  dirty = {}
  active = {}
  last_active = {}
  wins = {}
  panel_placement = "bottom"
  geometry = { height = nil, width = nil }
  auto_open = false
  suppress_focus_autocmd = false

  setup_static()
end

function M._ctxs() return ctxs end

setup_static()

return M
