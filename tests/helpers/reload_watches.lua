--- Test helper: reload the watches-view modules and their dependencies.
---
--- Mirrors `tests.helpers.reload_variables` so every watches spec can
--- restart from a clean module-load state.

local M = {}

local MODULES = {
  "nvim-dapper.views.watches",
  "nvim-dapper.views.watches.actions",
  "nvim-dapper.views.watches.fetch",
  "nvim-dapper.views.watches.persist",
  "nvim-dapper.views.watches.tree",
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
