-- Placement adapters for the main panel.
--
-- Each adapter's `open(buf, geometry)` creates a window with `buf` already
-- attached, so the user never sees a one-frame flash of whatever buffer the
-- split inherits. See design.md D5b "Why mount before placement.open".

local api = vim.api

local M = {}

---@param value number|nil
---@param default number
---@param global_dim number
---@return integer
local function resolve_size(value, default, global_dim)
  local v = value or default
  if v > 0 and v < 1 then
    return math.max(1, math.floor(v * global_dim))
  end
  return math.floor(v)
end

---@param win integer
local function apply_common_options(win)
  vim.wo[win].signcolumn = "no"
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].cursorline = true
end

-- ─── Bottom split ───────────────────────────────────────────────────────────

local bottom = {}

---@param buf integer
---@param geometry { height: number|nil, width: number|nil }
---@return integer
function bottom.open(buf, geometry)
  local h = resolve_size(geometry.height, 15, vim.o.lines)
  vim.cmd("botright " .. h .. "split")
  -- Attach the target buffer BEFORE any redraw so no other buffer is visible.
  api.nvim_win_set_buf(0, buf)
  local win = api.nvim_get_current_win()
  vim.wo[win].winfixheight = true
  apply_common_options(win)
  return win
end

---@param win integer
function bottom.close(win)
  if win and api.nvim_win_is_valid(win) then
    api.nvim_win_close(win, true)
  end
end

-- ─── Right split ────────────────────────────────────────────────────────────

local right = {}

---@param buf integer
---@param geometry { height: number|nil, width: number|nil }
---@return integer
function right.open(buf, geometry)
  local w = resolve_size(geometry.width, 60, vim.o.columns)
  vim.cmd("botright " .. w .. "vsplit")
  api.nvim_win_set_buf(0, buf)
  local win = api.nvim_get_current_win()
  vim.wo[win].winfixwidth = true
  apply_common_options(win)
  return win
end

---@param win integer
function right.close(win)
  if win and api.nvim_win_is_valid(win) then
    api.nvim_win_close(win, true)
  end
end

-- ─── Float ──────────────────────────────────────────────────────────────────

local float = {}

---@param buf integer
---@param geometry { height: number|nil, width: number|nil }
---@return integer
function float.open(buf, geometry)
  local cols = vim.o.columns
  local rows = vim.o.lines
  local w = resolve_size(geometry.width, 0.6, cols)
  local h = resolve_size(geometry.height, 0.4, rows)
  w = math.max(1, math.min(w, cols))
  h = math.max(1, math.min(h, rows - 2))
  local row = math.max(0, math.floor((rows - h) / 2))
  local col = math.max(0, math.floor((cols - w) / 2))
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row      = row,
    col      = col,
    width    = w,
    height   = h,
    border   = "rounded",
    style    = "minimal",
  })
  apply_common_options(win)
  return win
end

---@param win integer
function float.close(win)
  if win and api.nvim_win_is_valid(win) then
    api.nvim_win_close(win, true)
  end
end

-- ─── Registry ───────────────────────────────────────────────────────────────

M.bottom = bottom
M.right  = right
M.float  = float

---@param placement string
---@param height number|nil
---@param width number|nil
function M.validate_geometry(placement, height, width)
  if height ~= nil then
    if type(height) ~= "number" or height <= 0 then
      error(string.format(
        "[nvim-dapper.panel.main] setup: height must be a positive number (got %s)",
        tostring(height)), 3)
    end
  end
  if width ~= nil then
    if type(width) ~= "number" or width <= 0 then
      error(string.format(
        "[nvim-dapper.panel.main] setup: width must be a positive number (got %s)",
        tostring(width)), 3)
    end
  end
end

---@param placement string
function M.get(placement)
  local adapter = M[placement]
  if not adapter then
    error(string.format(
      "[nvim-dapper.panel.main] unknown placement %q (allowed: 'bottom', 'right', 'float')",
      tostring(placement)), 3)
  end
  return adapter
end

return M
