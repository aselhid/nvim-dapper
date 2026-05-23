---Shared target-window selection for Dapper view actions that open source.

local api = vim.api

local M = {}

local function tabpage_for(panel_win)
  if panel_win and api.nvim_win_is_valid(panel_win) then
    return api.nvim_win_get_tabpage(panel_win)
  end
  return api.nvim_get_current_tabpage()
end

local function is_dapper_view_window(win)
  if not win or not api.nvim_win_is_valid(win) then return false end
  local ok_buf, buf = pcall(api.nvim_win_get_buf, win)
  if not ok_buf then return false end
  local ok_ft, ft = pcall(function() return vim.bo[buf].filetype end)
  return ok_ft and type(ft) == "string" and ft:match("^dapper%-") ~= nil
end

local function is_main_panel_window(win)
  local ok, panel = pcall(require, "nvim-dapper.panel.main")
  if not ok or type(panel) ~= "table" or type(panel.is_panel_win) ~= "function" then
    return false
  end
  local ok_owned, owned = pcall(panel.is_panel_win, win)
  return ok_owned and owned == true
end

function M.is_eligible_source_window(win, panel_win)
  if not win or not api.nvim_win_is_valid(win) then return false end
  if panel_win and api.nvim_win_is_valid(panel_win) then
    if win == panel_win then return false end
    if api.nvim_win_get_tabpage(win) ~= api.nvim_win_get_tabpage(panel_win) then
      return false
    end
  elseif api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage() then
    return false
  end
  if is_main_panel_window(win) then return false end
  return not is_dapper_view_window(win)
end

function M.resolve_target_window(panel_win, candidate)
  if M.is_eligible_source_window(candidate, panel_win) then
    return candidate
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(tabpage_for(panel_win))) do
    if M.is_eligible_source_window(win, panel_win) then
      return win
    end
  end
  return nil
end

function M.open_source(target, panel_win, path, line, column)
  if target ~= nil then
    api.nvim_set_current_win(target)
    vim.cmd("keepalt edit " .. vim.fn.fnameescape(path))
  else
    if panel_win and api.nvim_win_is_valid(panel_win) then
      api.nvim_set_current_win(panel_win)
    end
    vim.cmd("keepalt leftabove split " .. vim.fn.fnameescape(path))
    target = api.nvim_get_current_win()
  end
  pcall(api.nvim_win_set_cursor, target, { line or 1, math.max(0, (column or 1) - 1) })
end

function M.open_buffer(target, panel_win, bufnr, line, column)
  if target ~= nil then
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
end

return M
