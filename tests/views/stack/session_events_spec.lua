-- §5 session-event handler tests for the stack view.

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

local function flush_schedule()
  vim.wait(20, function() return false end)
end

local function start_paused_and_mount(panel)
  H.start_session("s1")
  H.init_session("s1")
  H.stop_at("s1", 10, 101)
  local view = require("nvim-dapper.views.stack")
  view.setup({})
  panel.open("stack")
  flush_schedule()
  return view
end

describe("stack-view session-event handler", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("5.5 stopped on focused thread triggers exactly one stackTrace request", function()
    panel = fresh()
    dap_stub.install({ active = true })
    H.start_session("s1")
    H.init_session("s1")
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    flush_schedule()
    assert.equals(0, dap_stub.count("stackTrace"))

    H.stop_at("s1", 10, 101)
    flush_schedule()

    assert.equals(1, dap_stub.count("stackTrace"))
    local last_call
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "stackTrace" then last_call = c end
    end
    assert.equals(10, last_call.args.threadId)
    assert.equals(0,  last_call.args.startFrame)
    assert.equals(20, last_call.args.levels)
  end)

  it("5.6 stopped on a non-focused thread renders collapsed row, issues zero stackTrace for U", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = start_paused_and_mount(panel)
    -- Respond to the focused thread's initial fetch so it leaves
    -- "loading" state. We need to invoke the pending cb.
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101, name = "f0" } }, totalFrames = 1,
    })
    flush_schedule()

    local before = dap_stub.count("stackTrace")
    -- Stop on non-focused thread U while focused (T=10) still stopped.
    H.stop_at("s1", 20, 201)
    flush_schedule()

    -- No new stackTrace request for U.
    assert.equals(before, dap_stub.count("stackTrace"))
  end)

  it("5.8 frame_changed to an in-page frame issues zero stackTrace requests", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = start_paused_and_mount(panel)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 }, { id = 102 }, { id = 103 } },
      totalFrames = 3,
    })
    flush_schedule()

    -- Drive a frame_changed via the manager's after.stackTrace listener
    -- side: dap.up/down moves session.current_frame, fires stackTrace,
    -- which emits frame_changed for the new frame_id.
    local before = dap_stub.count("stackTrace")
    H.move_frame("s1", 102)
    flush_schedule()

    assert.equals(before, dap_stub.count("stackTrace"))
  end)

  it("5.9 continued greys the tree without issuing any stackTrace request", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = start_paused_and_mount(panel)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 } }, totalFrames = 1,
    })
    flush_schedule()

    local before = dap_stub.count("stackTrace")
    H.continue("s1", 10)
    flush_schedule()

    assert.equals(before, dap_stub.count("stackTrace"))
    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    assert.is_true(snap.greyed)
  end)

  it("5.10 session_terminated clears the tree and renders the no-session empty state", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = start_paused_and_mount(panel)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 } }, totalFrames = 1,
    })
    flush_schedule()

    H.terminate("s1")
    H.flush_timers()
    flush_schedule()

    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    assert.equals("no-session", snap.render)
    assert.is_nil(next(snap.threads))
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.is_truthy(lines[1]:find("No active debug session", 1, true))
  end)

  it("5.11 other event kinds are no-ops (no stackTrace, buffer unchanged)", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = start_paused_and_mount(panel)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 } }, totalFrames = 1,
    })
    flush_schedule()
    local before = dap_stub.count("stackTrace")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local before_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)

    -- Dispatch a few unrelated kinds via the manager. session_started
    -- is fired by init_session; output via H.output; focus_changed via
    -- a second session.
    H.output("s1", "stdout", "hello")
    flush_schedule()

    assert.equals(before, dap_stub.count("stackTrace"))
    local after_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.are.same(before_lines, after_lines)
  end)

  it("5.13 thread_changed event carries previous_thread_id (typed-field contract)", function()
    -- The stack view relies on `event.previous_thread_id` being a top-level
    -- promoted field on `thread_changed` (per session/types.lua). Lock this
    -- contract with a recorder subscribed to the session manager so that a
    -- rename / removal of the field surfaces here, not as a silent
    -- expansion-state regression in the stack view's snapshot.
    panel = fresh()
    dap_stub.install({ active = true })
    view = start_paused_and_mount(panel)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 } }, totalFrames = 1,
    })
    flush_schedule()

    local mgr = require("nvim-dapper.session.manager")
    local seen = nil
    mgr.subscribe("prev-thread-recorder", function(ev)
      if ev.kind == "thread_changed" then seen = ev end
    end)

    -- Continue T=10, then stop on U=20 → manager dispatches thread_changed
    -- with previous_thread_id = 10 and thread_id = 20.
    H.continue("s1", 10)
    H.stop_at("s1", 20, 201)
    flush_schedule()

    mgr.unsubscribe("prev-thread-recorder")
    assert.is_not_nil(seen, "expected a thread_changed event")
    assert.equals(20, seen.thread_id)
    assert.equals(10, seen.previous_thread_id)
  end)

  it("5.12 stale responses from a previous generation are dropped", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = start_paused_and_mount(panel)
    -- A request was issued at gen=N. Bump the generation by firing
    -- another stopped, THEN respond to the original (stale) request.
    -- The stale response must not mutate tree state.
    H.stop_at("s1", 10, 102)  -- bumps generation
    flush_schedule()

    -- Respond to the FIRST stackTrace (it remains the oldest pending);
    -- it should be dropped.
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 999, name = "stale" } }, totalFrames = 1,
    })
    flush_schedule()

    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    local row = snap.threads[10]
    assert.is_not_nil(row)
    -- The stale id 999 must NOT appear.
    for _, f in ipairs(row.frames or {}) do
      assert.is_not_equal(999, f.id)
    end
  end)
end)
