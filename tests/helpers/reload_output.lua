--- Test helper: reload the output-view modules and their dependencies.

local M = {}

local MODULES = {
  "nvim-dapper.views.output",
  "nvim-dapper.views.output.init",
  "nvim-dapper.views.output.fetch",
  "nvim-dapper.views.output.tree",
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
