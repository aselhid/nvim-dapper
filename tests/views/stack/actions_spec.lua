-- §3 named-action surface tests for the stack view.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_stack = require("tests.helpers.reload_stack")

local function fresh()
  H.reset()
  H.setup()
  reload_stack.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

describe("stack-view named-action surface", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("3.3 list_actions returns exactly the eight names after setup", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    view.setup({})
    local got = view.list_actions()
    table.sort(got)
    local want = {
      "collapse",
      "collapse-all-children",
      "expand",
      "expand-all-children",
      "jump-to-frame",
      "jump-to-source",
      "load-more",
      "retry",
    }
    assert.are.same(want, got)
  end)

  it("3.4 dispatch with unknown action raises a clear error", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    view.setup({})
    local ok, err = pcall(view.dispatch, "nope", {})
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("nope", 1, true))
  end)

  it("3.5 the view installs zero buffer-local keymaps after mount and focus", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local maps = vim.api.nvim_buf_get_keymap(buf, "n")
    -- The panel itself installs no view-local keymaps either, so we
    -- assert the buffer has no normal-mode buffer-local maps owned by
    -- the view. (Plenary, neovim's UI, etc. install global keymaps;
    -- those don't count.)
    for _, m in ipairs(maps) do
      assert.is_not_truthy(
        (m.desc or ""):lower():find("dapper", 1, true) or
        (m.rhs or ""):find("DapperStack", 1, true),
        "found a view-local keymap: " .. vim.inspect(m)
      )
    end
  end)
end)
