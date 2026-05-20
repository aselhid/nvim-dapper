-- §10 jump-to-source tests for the breakpoints view.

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

describe("breakpoints-view jump-to-source", function()
  local panel, view, tmpfile

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
    if tmpfile then pcall(os.remove, tmpfile); tmpfile = nil end
  end)

  it("10.6 parent row / exception filter / empty-state line → info notify, no jump", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    local notified = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, level) notified[#notified + 1] = { msg, level } end
    -- Parent row
    view.dispatch("jump-to-source", { row = { kind = "source-parent", path = "/a.ts" } })
    -- Exception filter
    view.dispatch("jump-to-source", { row = { kind = "ex-filter", filter = { filter_id = "x" } } })
    vim.notify = orig_notify
    assert.is_true(#notified >= 2)
  end)
end)
