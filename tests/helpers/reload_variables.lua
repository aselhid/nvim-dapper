--- Test helper: reload the variables-view modules and their dependencies.
---
--- The variables view spans five Lua modules plus the panel and extmark pool;
--- every spec that exercises mount/setup needs a clean slate. Centralising the
--- module list here means new section-N modules (tree details, fetch
--- internals) only need to be added in one place.

local M = {}

local MODULES = {
  "nvim-dapper.views.variables",
  "nvim-dapper.views.variables.actions",
  "nvim-dapper.views.variables.conventions",
  "nvim-dapper.views.variables.fetch",
  "nvim-dapper.views.variables.tree",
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
