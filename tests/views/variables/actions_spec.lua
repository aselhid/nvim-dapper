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

  it("3.5 the view installs zero keymaps after mount and focus", function()
    -- Open the panel — this mounts + focuses the variables view.
    panel.open("variables")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())

    local buf_maps = vim.api.nvim_buf_get_keymap(buf, "n")
    -- We can't assert "exactly zero" globally (the test harness may have
    -- user mappings), but we CAN assert nothing was installed by the view:
    -- buffer-local keymap count for the view's scratch buffer must be 0.
    local view_installed = 0
    for _, m in ipairs(buf_maps) do
      -- buffer-local maps appear here only if they were set on this buf.
      if m.buffer == buf then view_installed = view_installed + 1 end
    end
    assert.equals(0, view_installed)
  end)
end)
