-- §2 session-manager delta tests for add-stack-view: the internal
-- `after.stackTrace` known-frame projection and the `focus_frame`
-- mutator.

local H = require("tests.session.mock_adapter")

describe("session-manager focus_frame + known-frame tracking", function()
  before_each(function()
    H.reset()
    H.setup()
  end)
  after_each(function()
    pcall(H.teardown)
  end)

  it("2.6 stackTrace response populates the known-frame set for its threadId", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)

    H.fire_stack_trace_response(
      "s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101, name = "f0" }, { id = 102, name = "f1" }, { id = 103, name = "f2" } } }
    )

    local mgr = require("nvim-dapper.session.manager")
    local set = mgr._known_frames_for(10)
    assert.is_not_nil(set, "expected known-frame set to be populated for thread 10")
    assert.is_true(set[101])
    assert.is_true(set[102])
    assert.is_true(set[103])

    -- The listener itself dispatched no event (the manager already emits
    -- frame_changed from the existing maybe_emit_frame_changed path on
    -- session.current_frame; the projection adds no new events).
    local before = #H.events_of_kind("frame_changed")
    -- Re-fire a *paged* response: not the first page, no frame_changed.
    H.fire_stack_trace_response(
      "s1",
      { threadId = 10, startFrame = 3, levels = 50 },
      { stackFrames = { { id = 104, name = "f3" } } }
    )
    assert.equals(before, #H.events_of_kind("frame_changed"))
  end)

  it("2.7 focus_frame mutates state, dispatches one frame_changed", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)
    H.fire_stack_trace_response(
      "s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 }, { id = 103 } } }
    )

    local session = require("nvim-dapper.session")
    local seen_inside
    session.subscribe("__handler_test__", function(evt)
      if evt.kind == "frame_changed" then
        seen_inside = require("nvim-dapper.session").current_frame()
      end
    end)
    local before = #H.events_of_kind("frame_changed")
    session.focus_frame(102)
    local evts = H.events_of_kind("frame_changed")
    assert.equals(before + 1, #evts)
    assert.equals(102, evts[#evts].frame_id)
    assert.equals(10,  evts[#evts].thread_id)
    assert.equals("s1", evts[#evts].session_id)
    assert.equals(102, session.current_frame())
    assert.equals(102, seen_inside)
    session.unsubscribe("__handler_test__")
  end)

  it("2.8 focus_frame with an unobserved id raises and emits no event", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)
    H.fire_stack_trace_response(
      "s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 } } }
    )

    local session = require("nvim-dapper.session")
    local before = #H.events_of_kind("frame_changed")
    local ok, err = pcall(session.focus_frame, 999)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("not a known frame", 1, true))
    assert.equals(before, #H.events_of_kind("frame_changed"))
    assert.equals(101, session.current_frame())  -- unchanged
  end)

  it("2.8a overlapping thread ids in different sessions do not share known frames", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 101)
    H.fire_stack_trace_response(
      "s1",
      { threadId = 1, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 } } }
    )

    H.start_session("s2")
    H.init_session("s2")
    H.stop_at("s2", 1, 201)

    local session = require("nvim-dapper.session")
    local before = #H.events_of_kind("frame_changed")
    local ok, err = pcall(session.focus_frame, 101)

    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("not a known frame", 1, true))
    assert.equals(before, #H.events_of_kind("frame_changed"))
    assert.equals(201, session.current_frame())
  end)

  it("2.9 focus_frame(nil) raises and emits no event", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)

    local session = require("nvim-dapper.session")
    local before = #H.events_of_kind("frame_changed")
    local ok = pcall(session.focus_frame, nil)
    assert.is_false(ok)
    assert.equals(before, #H.events_of_kind("frame_changed"))
  end)

  it("2.10 focus_frame on the already-focused frame is a no-op", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)
    H.fire_stack_trace_response(
      "s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 } } }
    )

    local session = require("nvim-dapper.session")
    local before = #H.events_of_kind("frame_changed")
    session.focus_frame(101)  -- already focused (current_frame == 101)
    assert.equals(before, #H.events_of_kind("frame_changed"))
    assert.equals(101, session.current_frame())
  end)

  it("2.11 thread_changed clears the previous thread's known-frame set", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)
    H.fire_stack_trace_response(
      "s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 } } }
    )
    -- Switch focus to a non-focused, then make it the focused thread.
    H.continue("s1", 10)
    -- Stopped on a different thread now refocuses (focused thread no
    -- longer stopped → new thread becomes focused).
    H.stop_at("s1", 20, 201)
    H.fire_stack_trace_response(
      "s1",
      { threadId = 20, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 201 } } }
    )

    local mgr = require("nvim-dapper.session.manager")
    assert.is_nil(mgr._known_frames_for(10), "previous thread set should have been cleared")

    -- focus_frame against 101 now raises (not in current thread 20's set).
    local session = require("nvim-dapper.session")
    local ok = pcall(session.focus_frame, 101)
    assert.is_false(ok)
  end)

  it("2.12 session_terminated clears every per-thread known-frame set", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)
    H.fire_stack_trace_response(
      "s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 } } }
    )

    H.terminate("s1")
    H.flush_timers()

    local mgr = require("nvim-dapper.session.manager")
    assert.is_nil(mgr._known_frames_for(10))
  end)

  it("2.13 listener and focus_frame issue no DAP requests and create no buffers/namespaces", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)
    H.fire_stack_trace_response(
      "s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 } } }
    )

    local session = require("nvim-dapper.session")

    -- Wrap nvim_create_namespace so we can assert zero calls.
    local ns_create_count = 0
    local orig_create = vim.api.nvim_create_namespace
    vim.api.nvim_create_namespace = function(name)  -- luacheck: ignore
      ns_create_count = ns_create_count + 1
      return orig_create(name)
    end
    local bufs_before = #vim.api.nvim_list_bufs()

    session.focus_frame(102)

    vim.api.nvim_create_namespace = orig_create  -- luacheck: ignore

    assert.equals(0, H.request_count("s1"))
    assert.equals(0, ns_create_count)
    assert.equals(bufs_before, #vim.api.nvim_list_bufs())
  end)
end)
