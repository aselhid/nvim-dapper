-- §11 configuration & reset hook tests for the stack view.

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

describe("stack-view configuration & reset", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("11.3 defaults: eager_window=20, page_size=50, lookahead=16, debounce_ms=16", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    view.setup({})
    local c = view.config()
    assert.equals(20, c.eager_window)
    assert.equals(50, c.page_size)
    assert.equals(16, c.lookahead)
    assert.equals(16, c.debounce_ms)
  end)

  it("11.4 invalid eager_window = 0 rejected with a clear error", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    local ok, err = pcall(view.setup, { eager_window = 0 })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("eager_window", 1, true))
  end)

  it("11.5 unknown option key rejected", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    local ok, err = pcall(view.setup, { frobnicate = true })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("frobnicate", 1, true))
  end)

  it("11.6 repeated setup does not double-register", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    view.setup({})
    view.setup({ eager_window = 10 })
    local count = 0
    for _, id in ipairs(panel.list_views()) do
      if id == "stack" then count = count + 1 end
    end
    assert.equals(1, count)
    assert.equals(10, view.config().eager_window)
  end)

  it("11.7 _reset clears subscription, tree, and generation counter", function()
    panel = fresh()
    dap_stub.install({ active = true })
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 10, 101)
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    vim.wait(20, function() return false end)

    -- After _reset the fetch state should be empty.
    view._reset()
    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    assert.is_nil(next(snap.threads))
  end)

  it("11.8 setup after view-only _reset (without panel._reset) raises duplicate-id", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    view.setup({})
    view._reset()
    -- panel still has the view registered.
    local ok, err = pcall(view.setup, {})
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("duplicate", 1, true))
    assert.is_truthy(tostring(err):find("stack", 1, true))
  end)
end)
