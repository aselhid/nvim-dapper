-- §3 named-action surface tests for the breakpoints view.

local H = require("tests.session.mock_adapter")
local reload_breakpoints = require("tests.helpers.reload_breakpoints")

local function fresh()
  H.reset()
  H.setup()
  H.install_dap_breakpoints_stub({})
  reload_breakpoints.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

describe("breakpoints-view actions", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
  end)

  it("3.3 list_actions returns the nine names after setup", function()
    panel = fresh()
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    local names = view.list_actions()
    table.sort(names)
    assert.are.same({
      "collapse",
      "collapse-all-children",
      "edit-condition",
      "expand",
      "expand-all-children",
      "jump-to-source",
      "remove",
      "retry",
      "toggle-enabled",
    }, names)
  end)

  it("3.4 dispatch on unknown action raises", function()
    panel = fresh()
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    local ok, err = pcall(function() view.dispatch("nope", {}) end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("nope", 1, true))
  end)
end)
