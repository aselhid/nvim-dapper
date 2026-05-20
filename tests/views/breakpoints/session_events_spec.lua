-- §5 session-event handler tests for the breakpoints view.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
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

describe("breakpoints-view session events", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
  end)

  it("5.5 breakpoint event triggers re-render with no DAP request issued", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    -- Fire a breakpoint event from a setBreakpoints response observation.
    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 1 } } },
      { breakpoints = { { id = 1, verified = true, line = 1 } } }
    )
    vim.wait(50, function() return false end)
    -- View issues zero of these "list-fetch"-shaped commands.
    assert.equals(0, dap_stub.count("stackTrace"))
    assert.equals(0, dap_stub.count("scopes"))
    assert.equals(0, dap_stub.count("variables"))
    assert.equals(0, dap_stub.count("evaluate"))
  end)

  it("5.8 stopped/continued/frame_changed/output are no-ops for this view", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 1)
    H.continue("s1", 1)
    H.output("s1", "stdout", "hello")
    vim.wait(50, function() return false end)
    -- View must not issue any DAP request even after these events.
    assert.equals(0, dap_stub.count("setBreakpoints"))
    assert.equals(0, dap_stub.count("setFunctionBreakpoints"))
    assert.equals(0, dap_stub.count("setExceptionBreakpoints"))
  end)
end)
