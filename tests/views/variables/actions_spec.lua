-- Section 3 tests for nvim-dapper.views.variables.actions.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_variables = require("tests.helpers.reload_variables")

describe("variables-view named-action surface", function()
  local view
  local panel

  before_each(function()
    H.reset()
    H.setup()
    dap_stub.install({ active = false })
    reload_variables.reload()
    panel = require("nvim-dapper.panel.main")
    panel.setup({})
    view = require("nvim-dapper.views.variables")
    view.setup({})
  end)

  after_each(function()
    pcall(function() view._reset() end)
    pcall(function() panel._reset() end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("3.3 list_actions returns exactly the seven names after setup", function()
    local got = view.list_actions()
    table.sort(got)
    local expected = {
      "collapse", "collapse-all-children",
      "expand", "expand-all-children",
      "jump-to-source", "load-more", "retry",
    }
    assert.same(expected, got)
  end)

  it("3.4 dispatch on unknown action raises a clear error", function()
    local ok, err = pcall(view.dispatch, "nope", {})
    assert.is_false(ok)
    assert.is_string(err)
    assert.is_truthy(err:find("nope"))
  end)

  it("3.5 the view installs buffer-local default keymaps after mount", function()
    -- Per add-debugger-keybinds: view-local defaults are always-on. Pressing
    -- the bundled keys must route through the view's `dispatch`.
    panel.open("variables")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())

    local buf_maps = vim.api.nvim_buf_get_keymap(buf, "n")
    local view_installed = 0
    for _, m in ipairs(buf_maps) do
      if m.buffer == buf then view_installed = view_installed + 1 end
    end
    assert.is_true(view_installed > 0, "expected default keymaps to be installed")
  end)
end)
