-- Flat split-layout helper for the main panel.

local api = vim.api

local M = {}

---@param win integer
local function apply_common_options(win)
  vim.wo[win].signcolumn = "no"
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].cursorline = true
end

---@param size any
---@param available integer
---@return integer|nil
local function resolve_explicit_size(size, available)
  if size == nil then return nil end
  if type(size) == "number" then return size end
  local pct = tonumber(size:match("^(%d+)%%$"))
  return math.floor(available * pct / 100)
end

---@param specs table[]
---@param available integer
---@return integer[]
local function resolve_sizes(specs, available)
  local sizes = {}
  local used = 0
  local omitted = {}

  for i, spec in ipairs(specs) do
    local size = resolve_explicit_size(spec.size, available)
    if size == nil then
      omitted[#omitted + 1] = i
    else
      if size < 1 then
        error("[nvim-dapper.panel.main] open: split size resolves below one cell", 2)
      end
      sizes[i] = size
      used = used + size
    end
  end

  if used > available then
    error(string.format(
      "[nvim-dapper.panel.main] open: configured split sizes require %d cells but only %d are available",
      used, available), 2)
  end

  local remaining = available - used
  if #omitted > 0 then
    if remaining < #omitted then
      error(string.format(
        "[nvim-dapper.panel.main] open: configured split sizes leave %d cells for %d omitted-size splits",
        remaining, #omitted), 2)
    end
    local base = math.floor(remaining / #omitted)
    local extra = remaining % #omitted
    for pos, idx in ipairs(omitted) do
      sizes[idx] = base + ((pos <= extra) and 1 or 0)
    end
  elseif remaining > 0 and #sizes > 0 then
    sizes[#sizes] = sizes[#sizes] + remaining
  end

  return sizes
end

---@param wins integer[]
---@param sizes integer[]
---@param orientation "horizontal"|"vertical"
local function apply_sizes(wins, sizes, orientation)
  for i, win in ipairs(wins) do
    if api.nvim_win_is_valid(win) then
      if orientation == "horizontal" then
        pcall(api.nvim_win_set_width, win, sizes[i])
      else
        pcall(api.nvim_win_set_height, win, sizes[i])
      end
    end
  end
end

---@param outer_win integer
---@param buffers integer[]
---@param specs table[]
---@param orientation "horizontal"|"vertical"
---@return integer[]
function M.create(outer_win, buffers, specs, orientation)
  local wins = { outer_win }
  apply_common_options(outer_win)

  local available
  if orientation == "horizontal" then
    available = api.nvim_win_get_width(outer_win)
  else
    available = api.nvim_win_get_height(outer_win)
  end
  local sizes = resolve_sizes(specs, available)

  for i = 2, #buffers do
    api.nvim_set_current_win(wins[i - 1])
    if orientation == "horizontal" then
      vim.cmd("rightbelow vsplit")
    else
      vim.cmd("rightbelow split")
    end
    local win = api.nvim_get_current_win()
    api.nvim_win_set_buf(win, buffers[i])
    apply_common_options(win)
    wins[i] = win
  end

  apply_sizes(wins, sizes, orientation)
  return wins
end

return M
