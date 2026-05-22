--- Test helper: reload the console-view modules and their dependencies.

local M = {}

local MODULES = {
  "nvim-dapper.views.console",
  "nvim-dapper.views.console.init",
  "nvim-dapper.views.console.entries",
  "nvim-dapper.views.console.fetch",
  "nvim-dapper.views.console.tree",
  "nvim-dapper.views.console.prompt",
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
