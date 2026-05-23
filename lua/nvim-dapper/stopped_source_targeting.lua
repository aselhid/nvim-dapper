---Dapper-managed target selection for nvim-dap stopped-frame source jumps.

local api = vim.api
local navigation = require("nvim-dapper.views.source_navigation")

local M = {}

local AUGROUP_NAME = "DapperStoppedSourceTargeting"

local augroup = nil
local last_source_win = nil
local installed = false
local previous_switchbuf = nil
local installed_dap = nil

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

function M.switchbuf(bufnr, line, column)
  local ok, err = pcall(switchbuf_impl, bufnr, line, column)
  if not ok then
    vim.notify(
      "[nvim-dapper] stopped-frame source targeting failed: " .. tostring(err),
      vim.log.levels.WARN
    )
  end
end

function M.setup(opts)
  opts = opts or {}

  if opts.enabled ~= true then
    uninstall_autocmds()
    last_source_win = nil
    if installed and installed_dap
        and installed_dap.defaults
        and installed_dap.defaults.fallback
        and installed_dap.defaults.fallback.switchbuf == M.switchbuf then
      installed_dap.defaults.fallback.switchbuf = previous_switchbuf
    end
    installed = false
    installed_dap = nil
    previous_switchbuf = nil
    return
  end

  local ok, dap = pcall(require, "dap")
  if not ok or type(dap) ~= "table" then
    vim.notify(
      "[nvim-dapper] stopped_frame_source_targeting requires nvim-dap to be loaded first",
      vim.log.levels.WARN
    )
    return
  end
  dap.defaults = dap.defaults or {}
  dap.defaults.fallback = dap.defaults.fallback or {}

  install_autocmds()

  if not installed then
    previous_switchbuf = dap.defaults.fallback.switchbuf
  end
  dap.defaults.fallback.switchbuf = M.switchbuf
  installed_dap = dap
  installed = true
end

function M._reset()
  uninstall_autocmds()
  last_source_win = nil
  installed = false
  installed_dap = nil
  previous_switchbuf = nil
end

return M
