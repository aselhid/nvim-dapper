--- Top-level entry point for nvim-dapper.
---
--- Wires the main panel and the bundled views together so users only need a
--- single `require("nvim-dapper").setup(opts)` call. Without this, the panel's
--- `:DebugPanel` command is registered at module load but no views exist,
--- causing `M.open()` to error with "no views registered".
---
--- opts = {
---   panel       = { ... },  -- forwarded to panel.main.setup
---   variables   = { ... },  -- forwarded to views.variables.setup
---   breakpoints = { ... },  -- forwarded to views.breakpoints.setup
---   stack       = { ... },  -- forwarded to views.stack.setup
---   watches     = { ... },  -- forwarded to views.watches.setup
--- }

local M = {}

---@param opts table|nil
function M.setup(opts)
  opts = opts or {}

  require("nvim-dapper.panel.main").setup(opts.panel or {})
  require("nvim-dapper.views.variables").setup(opts.variables or {})
  require("nvim-dapper.views.breakpoints").setup(opts.breakpoints or {})
  require("nvim-dapper.views.stack").setup(opts.stack or {})
  require("nvim-dapper.views.watches").setup(opts.watches or {})
end

return M
