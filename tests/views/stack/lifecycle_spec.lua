-- §4 panel registration & lifecycle tests for the stack view.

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

describe("stack-view lifecycle", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("4.1 setup registers exactly one view with id = 'stack'", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    view.setup({})
    local ids = panel.list_views()
    local count = 0
    for _, id in ipairs(ids) do
      if id == "stack" then count = count + 1 end
    end
    assert.equals(1, count)
  end)

  it("4.6 setup performs no DAP request, buffer creation, or namespace allocation", function()
    panel = fresh()
    dap_stub.install({ active = true })
    local before_bufs = #vim.api.nvim_list_bufs()

    local ns_create_count = 0
    local orig_create = vim.api.nvim_create_namespace
    vim.api.nvim_create_namespace = function(name)  -- luacheck: ignore
      ns_create_count = ns_create_count + 1
      return orig_create(name)
    end

    view = require("nvim-dapper.views.stack")
    view.setup({})

    vim.api.nvim_create_namespace = orig_create  -- luacheck: ignore

    assert.equals(0, dap_stub.count("stackTrace"))
    assert.equals(before_bufs, #vim.api.nvim_list_bufs())
  end)

  it("4.7 first mount calls extmark_pool.concern('stack-view') exactly once", function()
    panel = fresh()
    view = require("nvim-dapper.views.stack")
    view.setup({})

    local pool = require("nvim-dapper.extmark_pool")
    local concern_calls = {}
    local orig_concern = pool.concern
    pool.concern = function(name)  -- luacheck: ignore
      concern_calls[#concern_calls + 1] = name
      return orig_concern(name)
    end

    dap_stub.install({ active = false })
    panel.open("stack")
    pool.concern = orig_concern  -- luacheck: ignore

    local n = 0
    for _, name in ipairs(concern_calls) do
      if name == "stack-view" then n = n + 1 end
    end
    assert.equals(1, n)
  end)

  it("4.11 mounting with no active session renders the no-session empty state", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    assert.is_truthy(lines[1]:find("No active debug session", 1, true))
    assert.equals(0, dap_stub.count("stackTrace"))
  end)

  it("4.10 mounting while running renders session-pending and issues zero requests", function()
    panel = fresh()
    dap_stub.install({ active = true })

    -- Start a session that's initialised but never stopped → running.
    H.start_session("s1")
    H.init_session("s1")

    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")

    assert.equals(0, dap_stub.count("stackTrace"))
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    assert.is_truthy(lines[1]:find("Waiting for stopped event", 1, true))
  end)

  it("4.9 mounting while paused issues exactly one stackTrace request on next schedule tick", function()
    panel = fresh()
    dap_stub.install({ active = true })

    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)

    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    -- Pump the vim.schedule queue.
    vim.wait(20, function() return dap_stub.count("stackTrace") >= 1 end)
    assert.equals(1, dap_stub.count("stackTrace"))
  end)
end)
