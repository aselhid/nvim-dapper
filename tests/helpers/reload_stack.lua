--- Test helper: reload the stack-view modules and their dependencies.
---
--- Mirrors `tests.helpers.reload_breakpoints` / `tests.helpers.reload_watches`
--- so every stack-view spec can restart from a clean module-load state.

local M = {}

local MODULES = {
  "nvim-dapper.views.stack",
  "nvim-dapper.views.stack.actions",
  "nvim-dapper.views.stack.fetch",
  "nvim-dapper.views.stack.tree",
  "nvim-dapper.views.conventions",
  "nvim-dapper.panel.main",
  "nvim-dapper.panel.main.placement",
  "nvim-dapper.extmark_pool",
}

function M.reload()
  for _, mod in ipairs(MODULES) do
    package.loaded[mod] = nil
  end
end

return M
