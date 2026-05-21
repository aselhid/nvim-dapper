--- Test helper: reload the inline_values module and its dependencies.

local M = {}

local MODULES = {
  "nvim-dapper.views.inline_values",
  "nvim-dapper.views.conventions",
  "nvim-dapper.extmark_pool",
}

function M.reload()
  for _, mod in ipairs(MODULES) do
    package.loaded[mod] = nil
  end
end

return M
