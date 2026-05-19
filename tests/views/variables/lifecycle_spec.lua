-- Section 4 tests for nvim-dapper.views.variables panel registration & lifecycle.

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

describe("variables-view lifecycle", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("4.6 setup registers the view without DAP requests, buffers, or namespaces", function()
    panel = fresh()
    dap_stub.install({ active = true })
    local before_bufs = #vim.api.nvim_list_bufs()

    -- Monkey-patch nvim_create_namespace to detect any allocation.
    local ns_create_count = 0
    local orig_create = vim.api.nvim_create_namespace
    vim.api.nvim_create_namespace = function(name)  -- luacheck: ignore
      ns_create_count = ns_create_count + 1
      return orig_create(name)
    end

    view = require("nvim-dapper.views.variables")
    view.setup({})

    vim.api.nvim_create_namespace = orig_create  -- luacheck: ignore

    assert.equals(0, dap_stub.count("scopes"))
    assert.equals(0, dap_stub.count("variables"))
    assert.equals(before_bufs, #vim.api.nvim_list_bufs())
    -- We allow the static panel setup to allocate namespaces; the assertion
    -- is that the variables-view setup itself did not.
    assert.equals(0, ns_create_count)
  end)

  it("4.7 first mount calls extmark_pool.concern(\"variables-view\") exactly once and returns a stable handle", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.variables")
    view.setup({})

    local pool = require("nvim-dapper.extmark_pool")
    local concern_calls = 0
    local last_handle = nil
    local orig = pool.concern
    pool.concern = function(name)  -- luacheck: ignore
      local h = orig(name)
      if name == "variables-view" then
        concern_calls = concern_calls + 1
        last_handle = h
      end
      return h
    end

    panel.open("variables")
    -- Re-render path must NOT re-request the concern namespace; assert that
    -- a second render leaves the call count unchanged (regression guard for
    -- the deleted "defensive namespace allocation" branch).
    panel.request_redraw("variables")
    pool.concern = orig  -- luacheck: ignore

    assert.equals(1, concern_calls)
    assert.is_not_nil(last_handle)
  end)

  it("4.8 unmount unsubscribes the variables-view subscriber id", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.variables")
    view.setup({})
    -- Wrap session.subscribe / session.unsubscribe to record the (id) the
    -- view passes. After mount we expect exactly one subscribe under
    -- "variables-view"; after unmount we expect exactly one unsubscribe.
    local session = require("nvim-dapper.session")
    local subs, unsubs = {}, {}
    local orig_sub, orig_unsub = session.subscribe, session.unsubscribe
    session.subscribe = function(id, h)  -- luacheck: ignore
      if id == "variables-view" then subs[#subs + 1] = id end
      return orig_sub(id, h)
    end
    session.unsubscribe = function(id)  -- luacheck: ignore
      if id == "variables-view" then unsubs[#unsubs + 1] = id end
      return orig_unsub(id)
    end

    panel.open("variables")
    -- `panel.close()` only blurs + closes the window; views stay mounted
    -- until `panel._reset()` (or buffer deletion) triggers `unmount_view`.
    panel._reset()
    panel = nil  -- after_each guard

    session.subscribe = orig_sub      -- luacheck: ignore
    session.unsubscribe = orig_unsub  -- luacheck: ignore

    assert.equals(1, #subs)
    assert.equals(1, #unsubs)
  end)

  it("4.9 mounting while paused issues exactly one scopes request on the next vim.schedule tick", function()
    panel = fresh()
    -- Drive the session into the paused state via the mock adapter.
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)

    -- Swap to the dap stub so the view's `require("dap").session():request`
    -- is observable. The session-manager state (built via the mock adapter
    -- before this swap) is unaffected — it stores session objects directly
    -- rather than re-requiring `dap`.
    dap_stub.install({ active = true })

    view = require("nvim-dapper.views.variables")
    view.setup({})
    panel.open("variables")

    -- Initial render must be the loading placeholder, NOT an empty state.
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    assert.is_truthy(lines[1]:lower():find("loading"))

    -- Before the scheduled tick: zero requests.
    assert.equals(0, dap_stub.count("scopes"))

    -- Flush the scheduled callbacks.
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)

    assert.equals(1, dap_stub.count("scopes"))
    assert.equals(0, dap_stub.count("variables"))
    -- The single request must target the focused frame id (42 per stop_at above).
    local calls = dap_stub.calls()
    assert.equals(42, calls[1].args.frameId)
  end)

  it("4.10 mounting while running renders session-pending, zero requests, then scopes on first subsequent stopped", function()
    panel = fresh()
    -- Session active but no thread stopped → "running" state at mount time.
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })

    view = require("nvim-dapper.views.variables")
    view.setup({})
    panel.open("variables")

    -- Initial render must be session-pending; zero requests issued.
    local conventions = require("nvim-dapper.views.variables.conventions")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(conventions.empty_states["session-pending"], lines[1])
    assert.equals(0, dap_stub.count("scopes"))

    -- First subsequent stopped → one scopes request.
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
    assert.equals(1, dap_stub.count("scopes"))
  end)

  it("4.11 mounting with no active session renders no-session and issues zero requests", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.variables")
    view.setup({})
    panel.open("variables")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    local conventions = require("nvim-dapper.views.variables.conventions")
    assert.equals(conventions.empty_states["no-session"], lines[1])
    assert.equals(0, dap_stub.count("scopes"))
    assert.equals(0, dap_stub.count("variables"))
  end)
end)
