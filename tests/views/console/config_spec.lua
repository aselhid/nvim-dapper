-- Section 2 (tasks 2.23, 2.25): config validation + clear_on_terminate.

local H              = require("tests.session.mock_adapter")
local dap_stub       = require("tests.helpers.dap_stub")
local reload_console = require("tests.helpers.reload_console")

local function fresh()
  H.reset(); H.setup()
  reload_console.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

describe("console-view config & clear_on_terminate", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("2.25 defaults applied on setup({})", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    local cfg = view.config()
    assert.equals(500,  cfg.max_entries)
    assert.equals(false, cfg.clear_on_terminate)
    assert.equals(16,   cfg.debounce_ms)
    assert.equals(100,  cfg.page_size)
    assert.equals(100,  cfg.history_size)
    assert.is_true(cfg.show_categories.stdout)
    assert.is_false(cfg.show_categories.telemetry)
  end)

  it("2.25 unknown keys raise", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    assert.has_error(function() view.setup({ bogus = 1 }) end)
  end)

  it("2.25 out-of-range integers raise", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    assert.has_error(function() view.setup({ max_entries = 0 }) end)
    view._reset()
    assert.has_error(function() view.setup({ page_size = -1 }) end)
  end)

  it("2.25 legacy keys max_lines and max_transcript_entries raise naming max_entries", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    local ok, err = pcall(view.setup, { max_lines = 1000 })
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("max_entries"))
    view._reset()
    local ok2, err2 = pcall(view.setup, { max_transcript_entries = 500 })
    assert.is_false(ok2)
    assert.is_truthy(tostring(err2):find("max_entries"))
  end)

  it("2.23 clear_on_terminate=true: entries dropped on session_terminated", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({ clear_on_terminate = true })
    dap_stub.install({ active = false })
    panel.open("console")
    local fetch   = require("nvim-dapper.views.console.fetch")
    local entries = require("nvim-dapper.views.console.entries")
    fetch._inject({
      panel   = panel,
      session = require("nvim-dapper.session"),
      config  = view.config(),
    })
    entries.append_output("stdout", "x", nil, nil, nil)
    entries.append_repl("e", nil, "s1", 0)
    assert.equals(2, #fetch._entries())
    fetch.on_session_event({ kind = "session_terminated" })
    assert.equals(0, #fetch._entries())
  end)

  it("2.23 clear_on_terminate=false (default): entries retained on terminate", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = false })
    panel.open("console")
    local fetch   = require("nvim-dapper.views.console.fetch")
    local entries = require("nvim-dapper.views.console.entries")
    fetch._inject({
      panel   = panel,
      session = require("nvim-dapper.session"),
      config  = view.config(),
    })
    entries.append_output("stdout", "x", nil, nil, nil)
    fetch.on_session_event({ kind = "session_terminated" })
    assert.equals(1, #fetch._entries())
  end)
end)
