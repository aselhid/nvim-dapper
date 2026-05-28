local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_console = require("tests.helpers.reload_console")
local source_session = require("tests.helpers.source_session")

local function fresh()
  H.reset()
  H.setup()
  reload_console.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

local function tmp_source()
  local p = vim.fn.tempname() .. ".js"
  vim.fn.writefile({ "one", "two", "three" }, p)
  return p
end

describe("console-view jump-to-source", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("passes sourceReference nodes to the DAP-aware source helper with session context", function()
    panel = fresh()
    local path = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.console")
    view.setup({})
    panel.open("console")

    local session = source_session.make("console-session", "console\nsource")
    view.dispatch("jump-to-source", { win = panel.get_win(), session = session }, {
      source = { path = "generated-console.js", sourceReference = 33 },
      line = 2,
      column = 1,
    })

    assert.equals(1, #session.calls)
    assert.equals(33, session.calls[1].args.sourceReference)
    assert.same({ "console", "source" }, vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false))
  end)
end)
