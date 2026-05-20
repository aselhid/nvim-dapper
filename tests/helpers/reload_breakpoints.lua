--- Test helper: reload the breakpoints-view modules and their dependencies.
---
--- Mirrors `tests.helpers.reload_watches` so every breakpoints spec can
--- restart from a clean module-load state.

local M = {}

local MODULES = {
  "nvim-dapper.views.breakpoints",
  "nvim-dapper.views.breakpoints.actions",
  "nvim-dapper.views.breakpoints.preview",
  "nvim-dapper.views.breakpoints.tree",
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
