-- Section 3 tests for nvim-dapper.views.watches named-action surface.

local H = require("tests.session.mock_adapter")
local reload_watches = require("tests.helpers.reload_watches")

local EXPECTED_ACTIONS = {
  "add-watch",
  "collapse",
  "collapse-all-children",
  "edit-watch-expression",
  "expand",
  "expand-all-children",
  "jump-to-source",
  "load-more",
  "remove-watch",
  "retry",
}

local function fresh()
  H.reset()
  H.setup()
  reload_watches.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  return panel
end

describe("watches-view actions", function()
  local view, panel

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(H.teardown)
  end)

  it("3.3 list_actions returns exactly the ten registered action names", function()
    panel = fresh()
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(vim.fn.tempname() .. "-watches.json")
    view.setup({})
    local actions = view.list_actions()
    assert.same(EXPECTED_ACTIONS, actions)
  end)

  it("3.4 dispatching an unregistered action raises a clear error", function()
    panel = fresh()
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(vim.fn.tempname() .. "-watches.json")
    view.setup({})
    local ok, err = pcall(view.dispatch, "no-such-action", {})
    assert.is_false(ok)
    assert.is_string(err)
    assert.is_truthy(err:find("no%-such%-action"))
  end)

  it("3.5 setup does not install any keymaps anywhere in the editor", function()
    -- We assert no buffer-local OR global keymaps were installed by the
    -- view module. We compare maparg counts before/after setup over a
    -- fixed set of left-hand sides commonly bound by views.
    panel = fresh()
    local samples = { "<CR>", "<Tab>", "<Space>", "p", "q" }
    local before = {}
    for _, lhs in ipairs(samples) do
      before[lhs] = vim.fn.maparg(lhs, "n")
    end
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(vim.fn.tempname() .. "-watches.json")
    view.setup({})
    for _, lhs in ipairs(samples) do
      assert.equals(before[lhs], vim.fn.maparg(lhs, "n"),
        "view installed an unexpected global keymap on " .. lhs)
    end
  end)
end)
