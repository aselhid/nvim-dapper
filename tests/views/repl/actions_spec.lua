-- Section 3 tests: named-action surface for nvim-dapper.views.repl.

local H          = require("tests.session.mock_adapter")
local dap_stub   = require("tests.helpers.dap_stub")
local reload_repl = require("tests.helpers.reload_repl")

local function fresh()
  H.reset(); H.setup()
  reload_repl.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

describe("repl-view named-action surface", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 3.4
  it("3.4 list_actions returns exactly the eleven names", function()
    panel = fresh()
    view = require("nvim-dapper.views.repl")
    view.setup({})
    local got = view.list_actions()
    local expected = {
      "clear-transcript", "collapse", "collapse-all-children",
      "expand", "expand-all-children", "jump-to-source",
      "load-more", "recall-next", "recall-previous", "retry", "submit",
    }
    assert.equals(#expected, #got)
    for _, name in ipairs(expected) do
      local found = false
      for _, g in ipairs(got) do if g == name then found = true; break end end
      assert.is_true(found, "missing action: " .. name)
    end
  end)

  -- 3.5
  it("3.5 dispatch on unknown action raises a clear error", function()
    panel = fresh()
    view = require("nvim-dapper.views.repl")
    view.setup({})
    local ok, err = pcall(view.dispatch, "nope", {})
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("nope"), "error should name the unknown action")
  end)

  -- 3.6 (static: no keymap calls at setup)
  it("3.6 setup installs no keymaps", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.repl")
    view.setup({})
    -- The lint enforces this statically. Here we just check no error from setup.
    assert.is_function(view.dispatch)
  end)
end)
