---Shared target-window selection for Dapper view actions that open source.

local api = vim.api

local M = {}

local source_ref_buffers = {}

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

local function buf_option(buf, name)
  local ok, value = pcall(function() return vim.bo[buf][name] end)
  if ok then return value end
  return nil
end

local function buf_name(buf)
  local ok, name = pcall(api.nvim_buf_get_name, buf)
  if ok then return name end
  return ""
end

local function is_dap_source_buffer(buf)
  local name = buf_name(buf)
  if name:match("^dap%-src://") then return true end
  local ok_var, is_source = pcall(api.nvim_buf_get_var, buf, "dap_source_buf")
  return ok_var and is_source == true
end

local function is_source_buffer(buf)
  if not buf or not api.nvim_buf_is_valid(buf) then return false end
  local dap_source = is_dap_source_buffer(buf)
  local buftype = buf_option(buf, "buftype") or ""
  local filetype = buf_option(buf, "filetype") or ""

  if filetype:match("^dapper%-") then return false end
  if filetype == "dap-repl" or filetype == "help" or filetype == "qf" then
    return false
  end
  if buftype ~= "" and not dap_source then return false end
  if buf_name(buf) == "" and not dap_source then return false end
  return true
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
  if is_dapper_view_window(win) then return false end
  local ok_buf, buf = pcall(api.nvim_win_get_buf, win)
  if not ok_buf then return false end
  return is_source_buffer(buf)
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
  return target
end

local function is_uri(path)
  return type(path) == "string" and path:match("^%a[%w+.-]*://") ~= nil
end

local function session_id(session)
  if type(session) ~= "table" then return nil end
  local id = session.id or session.session_id or session.name
  if id ~= nil then return tostring(id) end
  return tostring(session)
end

local function source_ref_name(session, source)
  return string.format(
    "dap-src://%s/%d/%s",
    session_id(session) or "unknown",
    source.sourceReference,
    source.path or source.name or ""
  )
end

local function source_ref_buffer(session, source)
  local key = source_ref_name(session, source)
  local cached = source_ref_buffers[key]
  if cached and api.nvim_buf_is_valid(cached) then return cached end

  local existing = vim.fn.bufnr(key)
  local buf = existing > 0 and existing or api.nvim_create_buf(false, true)
  if existing <= 0 then
    pcall(api.nvim_buf_set_name, buf, key)
  end
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.b[buf].dap_source_buf = true
  source_ref_buffers[key] = buf
  return buf
end

local function populate_source_ref_buffer(buf, session, source, target, line, column)
  if vim.b[buf].dapper_source_loaded == true then return end
  if type(session) ~= "table" or type(session.request) ~= "function" then
    vim.notify(
      "[nvim-dapper] sourceReference requires a DAP session that can request source",
      vim.log.levels.INFO
    )
    return
  end

  session:request("source", {
    source = source,
    sourceReference = source.sourceReference,
  }, function(err, body)
    if err then
      vim.notify("[nvim-dapper] sourceReference request failed: " .. tostring(err), vim.log.levels.WARN)
      return
    end
    if not api.nvim_buf_is_valid(buf) then return end
    local content = body and body.content or ""
    local lines = vim.split(content, "\n", { plain = true })
    if #lines == 0 then lines = { "" } end
    local was_modifiable = vim.bo[buf].modifiable
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = was_modifiable
    vim.b[buf].dapper_source_loaded = true
    if target and api.nvim_win_is_valid(target) and api.nvim_win_get_buf(target) == buf then
      pcall(api.nvim_win_set_cursor, target, { line or 1, math.max(0, (column or 1) - 1) })
    end
  end)
end

function M.source_session(ctx, node)
  for _, owner in ipairs({ ctx, node }) do
    if type(owner) == "table" then
      if type(owner.session) == "table" then return owner.session end
      if type(owner.dap_session) == "table" then return owner.dap_session end
      if type(owner.__session) == "table" then return owner.__session end
    end
  end
  local ok, session = pcall(function() return require("dap").session() end)
  if ok and type(session) == "table" then return session end
  return nil
end

function M.open_location(target, panel_win, location)
  if type(location) ~= "table" then return end
  local source = location.source
  if type(source) ~= "table" then return end
  local line = location.line or 1
  local column = location.column or 1
  local source_ref = tonumber(source.sourceReference)

  if source_ref and source_ref > 0 then
    if type(location.session) ~= "table" then
      vim.notify(
        "[nvim-dapper] sourceReference source location has no session context",
        vim.log.levels.INFO
      )
      return
    end
    local buf = source_ref_buffer(location.session, source)
    local opened = M.open_buffer(target, panel_win, buf, line, column)
    populate_source_ref_buffer(buf, location.session, source, opened, line, column)
    return opened
  end

  local path = source.path
  if type(path) ~= "string" or path == "" then
    vim.notify("[nvim-dapper] source location has no path", vim.log.levels.INFO)
    return
  end

  if is_uri(path) then
    local buf = vim.uri_to_bufnr(path)
    vim.fn.bufload(buf)
    vim.bo[buf].buflisted = true
    return M.open_buffer(target, panel_win, buf, line, column)
  end

  return M.open_source(target, panel_win, path, line, column)
end

return M
