-- Section 12 tests for nvim-dapper.views.variables configuration & reset hook.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_variables = require("tests.helpers.reload_variables")

local function fresh()
  H.reset()
  H.setup()
  reload_variables.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

describe("variables-view configuration & reset hook (§12)", function()
  local panel, view
  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("12.3 defaults are applied with setup({})", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.variables")
    view.setup({})
    local cfg = view.config()
    assert.equals(32,  cfg.eager_window)
    assert.equals(100, cfg.page_size)
    assert.equals(16,  cfg.lookahead)
    assert.equals(16,  cfg.debounce_ms)
  end)

  it("12.4 invalid eager_window = 0 is rejected with a clear error", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.variables")
    local ok, err = pcall(view.setup, { eager_window = 0 })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("eager_window"))
  end)

  it("12.5 unknown option key is rejected", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.variables")
    local ok, err = pcall(view.setup, { not_a_real_option = 1 })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("not_a_real_option"))
  end)

  it("12.6 repeated setup does not double-register with the panel", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.variables")
    view.setup({})
    view.setup({ eager_window = 64 })  -- second call OK; config updated
    -- panel.list_views() returns the registered view ids; should contain
    -- "variables" exactly once.
    local count = 0
    for _, id in ipairs(panel.list_views()) do
      if id == "variables" then count = count + 1 end
    end
    assert.equals(1, count)
    assert.equals(64, view.config().eager_window)
  end)

  it("12.8 setup after only view._reset raises the panel's duplicate-id error", function()
    -- Spec §12.8: when the user resets ONLY the view (no matching
    -- panel._reset), the next setup() call must surface the panel's
    -- standard duplicate-id error. The mechanism: view._reset clears
    -- its `registered` flag, the next setup() invokes register_view,
    -- and the panel — whose registry still holds "variables" from the
    -- prior setup — raises duplicate-id.
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.variables")
    view.setup({})
    -- Reset the view only; the panel still has "variables" registered.
    view._reset()
    local ok, err = pcall(view.setup, {})
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("duplicate id"))
  end)

  it("12.7 _reset clears subscription, tree, and generation counter", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.variables")
    view.setup({})
    -- Mount to subscribe.
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)
    panel.open("variables")
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)

    local fetch = require("nvim-dapper.views.variables.fetch")
    assert.is_true(fetch.current_generation() > 0)

    -- Canonical cycle from spec §12.7
    panel._reset()
    view._reset()
    panel.setup({})
    view.setup({})

    -- Exactly one registered id after the cycle.
    local count = 0
    for _, id in ipairs(panel.list_views()) do
      if id == "variables" then count = count + 1 end
    end
    assert.equals(1, count)
    -- Generation reset.
    assert.equals(0, require("nvim-dapper.views.variables.fetch").current_generation())
  end)
end)
