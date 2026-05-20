-- §11 configuration & reset hook tests.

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

describe("breakpoints-view config", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
  end)

  it("11.3 defaults: show_disabled=true, lookahead=16, debounce_ms=16", function()
    panel = fresh()
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    local cfg = view.config()
    assert.is_true(cfg.show_disabled)
    assert.equals(16, cfg.lookahead)
    assert.equals(16, cfg.debounce_ms)
  end)

  it("11.4 invalid debounce_ms=-1 rejected", function()
    panel = fresh()
    view = require("nvim-dapper.views.breakpoints")
    local ok, err = pcall(view.setup, { debounce_ms = -1 })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("debounce_ms", 1, true))
  end)

  it("11.5 unknown option key rejected", function()
    panel = fresh()
    view = require("nvim-dapper.views.breakpoints")
    local ok, err = pcall(view.setup, { frobnicate = true })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("frobnicate", 1, true))
  end)

  it("11.6 repeated setup does not double-register", function()
    panel = fresh()
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    view.setup({ show_disabled = false })
    local ids = panel.list_views()
    local n = 0
    for _, id in ipairs(ids) do
      if id == "breakpoints" then n = n + 1 end
    end
    assert.equals(1, n)
    assert.is_false(view.config().show_disabled)
  end)

  it("11.8 setup after view-only reset raises duplicate-id error from the panel", function()
    panel = fresh()
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    view._reset()
    local ok, err = pcall(view.setup, {})
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("breakpoints", 1, true))
  end)
end)
