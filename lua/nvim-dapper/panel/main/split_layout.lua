-- Split-layout helper for the main panel.
--
-- Given an outer window (already created by a placement adapter with the
-- left pane's buffer attached), `split.split(outer_win, right_buf)` runs
-- `:vsplit` inside that window, attaches `right_buf` to the new window in a
-- single step (no one-frame flash), balances the two panes to a 50/50
-- horizontal split, and applies the panel's common window-local options to
-- the new pane window. Returns the right pane's window handle.

local api = vim.api

local M = {}

---@param win integer
local function apply_common_options(win)
  vim.wo[win].signcolumn = "no"
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].cursorline = true
end

---@param outer_win integer  the window holding the left pane's buffer
---@param right_buf integer  buffer to attach to the new right pane
---@return integer right_win
function M.split(outer_win, right_buf)
  -- Focus the outer window so `:vsplit` creates the new pane inside it.
  api.nvim_set_current_win(outer_win)
  vim.cmd("vsplit")
  -- The new (right-hand) window inherited some buffer; attach the target
  -- buffer immediately before any redraw.
  local right_win = api.nvim_get_current_win()
  api.nvim_win_set_buf(right_win, right_buf)
  apply_common_options(right_win)
  apply_common_options(outer_win)

  -- Balance the two panes to 50/50 (±1 column).
  local total = api.nvim_win_get_width(outer_win) + api.nvim_win_get_width(right_win)
  local half = math.floor(total / 2)
  api.nvim_win_set_width(outer_win, half)
  -- The other pane absorbs the remainder via :wincmd =, which preserves
  -- winfixwidth elsewhere in the tabpage.
  pcall(api.nvim_win_set_width, right_win, total - half)

  return right_win
end

return M
