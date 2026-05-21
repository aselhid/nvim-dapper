--- Test helper: reload the repl-view modules and their dependencies.

local M = {}

local MODULES = {
  "nvim-dapper.views.repl",
  "nvim-dapper.views.repl.init",
  "nvim-dapper.views.repl.fetch",
  "nvim-dapper.views.repl.tree",
  "nvim-dapper.views.repl.prompt",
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
