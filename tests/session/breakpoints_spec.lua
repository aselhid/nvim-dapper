-- §2 session-manager delta tests for breakpoint state tracking.

local H = require("tests.session.mock_adapter")

describe("session-manager breakpoint delta", function()
  before_each(function()
    H.reset()
    H.setup()
    H.install_dap_breakpoints_stub({})
  end)
  after_each(function()
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
  end)

  it("2.5/2.6 event_breakpoint id=7 verified=true dispatches one breakpoint event", function()
    H.start_session("s1")
    H.init_session("s1")
    -- Drop session_started's seed-time `breakpoint` event from the recorder.
    local before = #H.events_of_kind("breakpoint")

    H.fire_event_breakpoint("s1", {
      reason = "new",
      breakpoint = {
        id = 7, verified = true,
        source = { path = "/tmp/a.ts" },
        line = 10,
      },
    })

    local evts = H.events_of_kind("breakpoint")
    assert.equals(before + 1, #evts)
    assert.equals("s1", evts[#evts].session_id)

    local session = require("nvim-dapper.session")
    local list = session.current_breakpoints()
    local found = false
    for _, bp in ipairs(list) do
      if bp.id == 7 and bp.verified == true then found = true; break end
    end
    assert.is_true(found, "expected current_breakpoints to surface id=7 verified=true")
  end)

  it("2.7 setBreakpoints response for a.ts replaces tracked bps and dispatches", function()
    H.start_session("s1")
    H.init_session("s1")
    local before = #H.events_of_kind("breakpoint")

    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" },
        breakpoints = { { line = 10 }, { line = 22 } } },
      { breakpoints = { { id = 1, verified = true, line = 10 },
                        { id = 2, verified = true, line = 22 } } }
    )

    local evts = H.events_of_kind("breakpoint")
    assert.equals(before + 1, #evts)
    local list = require("nvim-dapper.session").current_breakpoints()
    local count = 0
    for _, bp in ipairs(list) do
      if bp.source_path == "/tmp/a.ts" then count = count + 1 end
    end
    assert.equals(2, count)
  end)

  it("setExceptionBreakpoints response updates exception filters and dispatches once", function()
    H.start_session("s1")
    H.set_session_capabilities("s1", {
      exceptionBreakpointFilters = {
        { filter = "caught", label = "Caught" },
        { filter = "uncaught", label = "Uncaught", supportsCondition = true },
      },
    })
    H.init_session("s1")
    local before = #H.events_of_kind("breakpoint")

    H.fire_set_exception_breakpoints_response("s1",
      { filters = { "uncaught" } },
      {}
    )

    local evts = H.events_of_kind("breakpoint")
    assert.equals(before + 1, #evts)
    assert.equals("s1", evts[#evts].session_id)

    local filters = require("nvim-dapper.session").current_exception_filters()
    local uncaught
    for _, filter in ipairs(filters) do
      if filter.filter_id == "uncaught" then uncaught = filter; break end
    end
    assert.is_truthy(uncaught)
    assert.is_true(uncaught.enabled)
  end)

  it("seeds exception filters from the initialized listener session when dap.session is unavailable", function()
    H.start_session("s1")
    H.set_session_capabilities("s1", {
      exceptionBreakpointFilters = {
        { filter = "uncaught", label = "Uncaught" },
      },
    })
    H.clear_active_session_accessor()

    H.init_session("s1")

    local filters = require("nvim-dapper.session").current_exception_filters()
    assert.equals(1, #filters)
    assert.equals("uncaught", filters[1].filter_id)
  end)

  it("2.8 accessors return empty arrays before bootstrap completes", function()
    -- No session has started yet.
    local session = require("nvim-dapper.session")
    assert.equals(0, #session.current_breakpoints())
    assert.equals(0, #session.current_function_breakpoints())
    assert.equals(0, #session.current_exception_filters())
  end)

  it("2.8a breakpoint event outside any session has session_id == vim.NIL", function()
    -- No session started; just call sync_breakpoints().
    local session = require("nvim-dapper.session")
    session.sync_breakpoints()
    local evts = H.events_of_kind("breakpoint")
    assert.is_true(#evts >= 1)
    -- session_id == vim.NIL when no session is focused.
    assert.equals(vim.NIL, evts[#evts].session_id)
  end)

  it("2.9 manager issues no DAP request while tracking breakpoints", function()
    H.start_session("s1")
    H.init_session("s1")
    H.fire_event_breakpoint("s1", {
      reason = "new",
      breakpoint = { id = 1, verified = true, source = { path = "/tmp/a.ts" }, line = 5 },
    })
    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 5 } } },
      { breakpoints = { { id = 1, verified = true, line = 5 } } }
    )
    -- Manager logs no DAP requests on its session object.
    assert.equals(0, H.request_count("s1"))
  end)

  it("2.10 session_terminated re-syncs and dispatches a breakpoint event", function()
    H.start_session("s1")
    H.init_session("s1")
    local before = #H.events_of_kind("breakpoint")
    H.terminate("s1")
    H.flush_timers()
    local evts = H.events_of_kind("breakpoint")
    assert.is_true(#evts > before, "expected breakpoint event after session_terminated")
    assert.equals(vim.NIL, evts[#evts].session_id)
  end)

  it("2.11 breakpoint accessors return fresh record tables", function()
    local path = "/tmp/nvim-dapper-breakpoint-immutability.ts"
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, path)
    path = vim.api.nvim_buf_get_name(bufnr)

    H.install_dap_breakpoints_stub({
      [bufnr] = {
        { id = 1, line = 10, enabled = true },
      },
    }, {
      function_breakpoints = {
        { id = 2, name = "main", enabled = true },
      },
    })

    H.start_session("s1")
    H.set_session_capabilities("s1", {
      exceptionBreakpointFilters = {
        { filter = "uncaught", label = "Uncaught" },
      },
    })
    H.init_session("s1")
    H.fire_set_exception_breakpoints_response("s1", { filters = { "uncaught" } }, {})

    local session = require("nvim-dapper.session")

    local source_bps = session.current_breakpoints()
    assert.equals(1, #source_bps)
    source_bps[1].line = 99
    assert.equals(10, session.current_breakpoints()[1].line)

    local fn_bps = session.current_function_breakpoints()
    assert.equals(1, #fn_bps)
    fn_bps[1].name = "changed"
    assert.equals("main", session.current_function_breakpoints()[1].name)

    local filters = session.current_exception_filters()
    assert.equals(1, #filters)
    filters[1].enabled = false
    assert.is_true(session.current_exception_filters()[1].enabled)
  end)
end)
