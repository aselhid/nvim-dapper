---Dapper-managed target selection for nvim-dap stopped-frame source jumps.

local api = vim.api
local navigation = require("nvim-dapper.views.source_navigation")

local M = {}

local AUGROUP_NAME = "DapperStoppedSourceTargeting"
local RETRY_AUGROUP_NAME = "DapperStoppedSourceTargetingRetry"
local LISTENER_KEY = "nvim-dapper"
local MAX_RETRY_EVENTS = 8

local augroup = nil
local retry_augroup = nil
local last_source_win = nil
local installed = false
local installed_dap = nil
local replaced_scopes = {}
local pending_install = false
local retry_events = 0

local function current_win()
  local ok, win = pcall(api.nvim_get_current_win)
  if ok then return win end
  return nil
end

local function remember(win)
  if not navigation.is_eligible_source_window(win) then return end
  local ok_buf, buf = pcall(api.nvim_win_get_buf, win)
  if not ok_buf then return end
  if vim.bo[buf].buftype ~= "" then return end
  if api.nvim_buf_get_name(buf) == "" then return end
  last_source_win = win
end

local function install_autocmds()
  augroup = augroup or api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
  api.nvim_clear_autocmds({ group = augroup })
  api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    group = augroup,
    callback = function()
      remember(current_win())
    end,
  })
  remember(current_win())
end

local function uninstall_autocmds()
  if augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = augroup })
    augroup = nil
  end
end

local function clear_retry_autocmds()
  if retry_augroup ~= nil then
    pcall(api.nvim_clear_autocmds, { group = retry_augroup })
    retry_augroup = nil
  end
end

function M.is_eligible_source_window(win)
  return navigation.is_eligible_source_window(win)
end

function M.resolve_target_window()
  return navigation.resolve_target_window(current_win(), last_source_win)
end

local function switchbuf_impl(bufnr, line, column)
  local current = current_win()
  local panel_win = current
  if M.is_eligible_source_window(current) then
    panel_win = nil
  end
  local target = navigation.resolve_target_window(panel_win, last_source_win)
  navigation.open_buffer(target, panel_win, bufnr, line, column)
  remember(target or current_win())
end

local function direct_open_buffer(target, panel_win, bufnr, line, column)
  if not (bufnr and api.nvim_buf_is_valid(bufnr)) then return false end
  if target ~= nil and api.nvim_win_is_valid(target) then
    api.nvim_set_current_win(target)
  else
    if panel_win and api.nvim_win_is_valid(panel_win) then
      api.nvim_set_current_win(panel_win)
    end
    vim.cmd("keepalt leftabove split")
    target = api.nvim_get_current_win()
  end
  api.nvim_win_set_buf(target, bufnr)
  pcall(api.nvim_win_set_cursor, target, { line or 1, math.max(0, (column or 1) - 1) })
  remember(target)
  return true
end

local function recover_switchbuf(bufnr, line, column)
  if not (bufnr and api.nvim_buf_is_valid(bufnr)) then return end
  local ok, err = pcall(function()
    local current = current_win()
    local panel_win = current
    if M.is_eligible_source_window(current) then
      panel_win = nil
    end
    local target = navigation.resolve_target_window(panel_win, last_source_win)
    direct_open_buffer(target, panel_win, bufnr, line, column)
  end)
  if not ok then
    vim.notify(
      "[nvim-dapper] stopped-frame source recovery failed: " .. tostring(err),
      vim.log.levels.WARN
    )
  end
end

function M.switchbuf(bufnr, line, column)
  local ok, err = pcall(switchbuf_impl, bufnr, line, column)
  if not ok then
    vim.notify(
      "[nvim-dapper] stopped-frame source targeting failed: " .. tostring(err),
      vim.log.levels.WARN
    )
    recover_switchbuf(bufnr, line, column)
  end
end

local function record_scope(scope, defaults)
  if replaced_scopes[scope] == nil then
    replaced_scopes[scope] = {
      defaults = defaults,
      previous = rawget(defaults, "switchbuf"),
    }
  end
end

local function replace_scope(scope, defaults)
  if type(defaults) ~= "table" then return end
  if defaults.switchbuf == M.switchbuf then return end
  record_scope(scope, defaults)
  defaults.switchbuf = M.switchbuf
end

local function replace_adapter_scope(dap, adapter_type)
  if type(adapter_type) ~= "string" or adapter_type == "" then return end
  if type(dap.defaults) ~= "table" then return end
  local defaults = dap.defaults[adapter_type]
  if type(defaults) ~= "table" then return end
  local current = rawget(defaults, "switchbuf")
  if current == nil or current == M.switchbuf then return end
  replace_scope("adapter:" .. adapter_type, defaults)
end

local function replace_existing_adapter_scopes(dap)
  if type(dap.defaults) ~= "table" then return end
  for adapter_type, defaults in pairs(dap.defaults) do
    if adapter_type ~= "fallback"
       and type(adapter_type) == "string"
       and type(defaults) == "table"
       and rawget(defaults, "switchbuf") ~= nil then
      replace_adapter_scope(dap, adapter_type)
    end
  end
end

local function restore_scopes()
  for _, rec in pairs(replaced_scopes) do
    if type(rec.defaults) == "table" and rec.defaults.switchbuf == M.switchbuf then
      rec.defaults.switchbuf = rec.previous
    end
  end
  replaced_scopes = {}
end

local function set_session_listener(handler)
  local ok, session = pcall(require, "nvim-dapper.session")
  if not ok or type(session) ~= "table" or type(session.set_dap_on_session_listener) ~= "function" then
    return false
  end
  return session.set_dap_on_session_listener(LISTENER_KEY, handler)
end

local function clear_session_listener()
  set_session_listener(nil)
end

local function install_session_listener(dap)
  set_session_listener(function(_old_session, new_session)
    if type(new_session) == "table" and type(new_session.config) == "table" then
      replace_adapter_scope(dap, new_session.config.type)
    end
  end)
end

local function install_with_dap(dap)
  dap.defaults = dap.defaults or {}
  dap.defaults.fallback = dap.defaults.fallback or {}

  install_autocmds()
  replace_scope("fallback", dap.defaults.fallback)
  replace_existing_adapter_scopes(dap)
  install_session_listener(dap)

  installed_dap = dap
  installed = true
  pending_install = false
  retry_events = 0
  clear_retry_autocmds()
end

local function try_install_pending()
  if not pending_install then return false end
  local ok, dap = pcall(require, "dap")
  if not ok or type(dap) ~= "table" then return false end
  install_with_dap(dap)
  return true
end

local function start_pending_install()
  pending_install = true
  retry_events = 0
  retry_augroup = retry_augroup or api.nvim_create_augroup(RETRY_AUGROUP_NAME, { clear = true })
  api.nvim_clear_autocmds({ group = retry_augroup })
  api.nvim_create_autocmd("User", {
    group = retry_augroup,
    pattern = "DapperDapAvailable",
    callback = function()
      try_install_pending()
    end,
  })
  api.nvim_create_autocmd({ "VimEnter", "BufEnter" }, {
    group = retry_augroup,
    callback = function()
      if retry_events >= MAX_RETRY_EVENTS then return end
      retry_events = retry_events + 1
      try_install_pending()
    end,
  })
  vim.schedule(function()
    if retry_events < MAX_RETRY_EVENTS then
      retry_events = retry_events + 1
      try_install_pending()
    end
  end)
end

function M.setup(opts)
  opts = opts or {}

  if opts.enabled ~= true then
    pending_install = false
    retry_events = 0
    clear_retry_autocmds()
    uninstall_autocmds()
    last_source_win = nil
    clear_session_listener()
    restore_scopes()
    installed = false
    installed_dap = nil
    return
  end

  local ok, dap = pcall(require, "dap")
  if not ok or type(dap) ~= "table" then
    start_pending_install()
    return
  end
  install_with_dap(dap)
end

function M._reset()
  pending_install = false
  retry_events = 0
  clear_retry_autocmds()
  uninstall_autocmds()
  clear_session_listener()
  restore_scopes()
  last_source_win = nil
  installed = false
  installed_dap = nil
end

return M
