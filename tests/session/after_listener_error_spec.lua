-- Error-path specs for the six `after.<command>` request-response
-- listeners owned by the session manager. nvim-dap delivers a non-nil
-- `err` table on the second positional when a request fails; the manager
-- MUST notify (WARN) carrying the request name and the error message,
-- and MUST NOT mutate the bp/frame/exception/focused-session state.

local H = require("tests.session.mock_adapter")

local function with_notify_capture(fn)
  local captured = {}
  local orig = vim.notify
  vim.notify = function(msg, level)
    table.insert(captured, { msg = msg, level = level })
  end
  local ok, err = pcall(fn, captured)
  vim.notify = orig
  if not ok then error(err) end
  return captured
end

local function assert_one_warn(captured, request_name, err_substring)
  assert.equals(1, #captured,
    "expected exactly one notify; got " .. tostring(#captured))
  assert.equals(vim.log.levels.WARN, captured[1].level)
  assert.is_truthy(captured[1].msg:find(request_name, 1, true),
    "notify msg missing request name '" .. request_name .. "': " .. captured[1].msg)
  assert.is_truthy(captured[1].msg:find(err_substring, 1, true),
    "notify msg missing err substring '" .. err_substring .. "': " .. captured[1].msg)
end

describe("after.<command> error-path listeners", function()
  before_each(function()
    H.reset()
    H.setup()
    H.install_dap_breakpoints_stub({})
  end)
  after_each(function()
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
  end)

  -- 4.1 setBreakpoints error: no bp_by_path mutation; one WARN.
  it("4.1 setBreakpoints err: no bp_by_path mutation, one WARN", function()
    H.start_session("s1")
    H.init_session("s1")
    -- Seed a tracked breakpoint via the success path first.
    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 10 } } },
      { breakpoints = { { id = 1, verified = true, line = 10 } } }
    )
    local session = require("nvim-dapper.session")
    local seeded = session.current_breakpoints()
    local seeded_for_path = 0
    for _, bp in ipairs(seeded) do
      if bp.source_path == "/tmp/a.ts" then seeded_for_path = seeded_for_path + 1 end
    end
    assert.equals(1, seeded_for_path)
    local events_before = #H.events_of_kind("breakpoint")

    local captured = with_notify_capture(function()
      H.fire_set_breakpoints_error("s1",
        { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 99 } } },
        { message = "invalid line" }
      )
    end)

    assert_one_warn(captured, "setBreakpoints", "invalid line")
    -- bp_by_path unchanged: still exactly the seeded breakpoint.
    local list = session.current_breakpoints()
    local count = 0
    for _, bp in ipairs(list) do
      if bp.source_path == "/tmp/a.ts" then count = count + 1 end
    end
    assert.equals(1, count)
    -- No subscriber dispatch.
    assert.equals(events_before, #H.events_of_kind("breakpoint"))
  end)

  -- 4.2 setFunctionBreakpoints error: no fn_bps mutation; one WARN.
  it("4.2 setFunctionBreakpoints err: no fn_bps mutation, one WARN", function()
    H.start_session("s1")
    H.init_session("s1")
    -- Seed via success path.
    H.fire_set_function_breakpoints_response("s1",
      { breakpoints = { { name = "main" } } },
      { breakpoints = { { id = 1, verified = true } } }
    )
    local session = require("nvim-dapper.session")
    local seeded = #session.current_function_breakpoints()
    local events_before = #H.events_of_kind("breakpoint")

    local captured = with_notify_capture(function()
      H.fire_set_function_breakpoints_error("s1",
        { breakpoints = { { name = "broken" } } },
        { message = "no such function" }
      )
    end)

    assert_one_warn(captured, "setFunctionBreakpoints", "no such function")
    assert.equals(seeded, #session.current_function_breakpoints())
    assert.equals(events_before, #H.events_of_kind("breakpoint"))
  end)

  -- 4.3 setExceptionBreakpoints error: no exception_filters mutation; one WARN.
  it("4.3 setExceptionBreakpoints err: no exception_filters mutation, one WARN", function()
    H.start_session("s1")
    H.init_session("s1")
    local session = require("nvim-dapper.session")
    local before_filters = session.current_exception_filters()
    local events_before = #H.events_of_kind("breakpoint")

    local captured = with_notify_capture(function()
      H.fire_set_exception_breakpoints_error("s1",
        { filters = { "uncaught" } },
        { message = "filter not supported" }
      )
    end)

    assert_one_warn(captured, "setExceptionBreakpoints", "filter not supported")
    assert.equals(#before_filters, #session.current_exception_filters())
    assert.equals(events_before, #H.events_of_kind("breakpoint"))
  end)

  -- 4.4 stackTrace error: no frame-tracking mutation; one WARN.
  it("4.4 stackTrace err: no frame-tracking mutation, one WARN", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 1)
    local session = require("nvim-dapper.session")
    local frame_before = session.current_frame()
    local frame_changed_before = #H.events_of_kind("frame_changed")

    local captured = with_notify_capture(function()
      H.fire_stack_trace_error("s1",
        { threadId = 10, startFrame = 0, levels = 20 },
        { message = "no such frame" }
      )
    end)

    assert_one_warn(captured, "stackTrace", "no such frame")
    assert.equals(frame_before, session.current_frame())
    assert.equals(frame_changed_before, #H.events_of_kind("frame_changed"))
  end)

  -- 4.5 disconnect error: removal still proceeds (the session is gone whether
  -- or not the ack succeeded); WARN carries the error.
  it("4.5 disconnect err: WARN + tracked-session removal still proceeds", function()
    H.start_session("s1")
    H.init_session("s1")
    local session = require("nvim-dapper.session")
    assert.equals("s1", session.current_session())

    local captured = with_notify_capture(function()
      H.fire_disconnect_error("s1", { message = "ack timeout" })
      -- schedule_termination fires after the 50ms dedup window.
      H.flush_timers()
    end)

    assert_one_warn(captured, "disconnect", "ack timeout")
    assert.is_nil(session.current_session())
  end)

  -- 4.6 attach error: no expected_sessions mutation; one WARN. The session
  -- entry MUST remain — cleanup is the init_timeout_timer's responsibility.
  it("4.6 attach err: WARN only, no state mutation", function()
    H.start_session("s1", true)   -- attach-based
    local session = require("nvim-dapper.session")
    local attach_failed_before = #H.events_of_kind("attach_failed")
    local adapter_failed_before = #H.events_of_kind("adapter_failed")

    local captured = with_notify_capture(function()
      H.fire_attach_error("s1", { message = "connection refused" })
    end)

    assert_one_warn(captured, "attach", "connection refused")
    -- No subscriber dispatch from the attach error path itself.
    assert.equals(attach_failed_before, #H.events_of_kind("attach_failed"))
    assert.equals(adapter_failed_before, #H.events_of_kind("adapter_failed"))
  end)
end)
