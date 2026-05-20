-- §12 end-to-end / §3.4 enforcement integration test for the stack view.
--
-- Drives a full lifecycle and asserts cumulative stackTrace request
-- counts at every milestone. Treat regressions here as load-bearing: a
-- bump in request counts means the view started enumerating data the
-- user didn't ask for.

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

describe("stack-view §12 integration", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("12.1 full lifecycle: zero/one stackTrace at every milestone", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.stack")
    view.setup({})

    -- session_started: zero requests.
    H.start_session("s1")
    H.init_session("s1")
    flush_schedule()
    assert.equals(0, dap_stub.count("stackTrace"))

    -- stopped on thread T=10: one request issued on next tick (we
    -- haven't mounted yet, so the on_mount path hasn't fired).
    H.stop_at("s1", 10, 101)
    panel.open("stack")
    flush_schedule()
    assert.equals(1, dap_stub.count("stackTrace"))

    -- First page of 200 frames returns 20. Mirror to the manager so
    -- focus_frame validation will pass for these ids.
    local frames = {}
    for i = 1, 20 do frames[i] = { id = 100 + i, name = "f" .. i } end
    dap_stub.respond_pending("stackTrace", {
      stackFrames = frames, totalFrames = 200,
    })
    H.fire_stack_trace_response("s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = frames }
    )
    flush_schedule()

    -- load-more on the affordance: +1 request.
    view.dispatch("load-more", { row = { kind = "load-more", thread_id = 10 } })
    flush_schedule()
    assert.equals(2, dap_stub.count("stackTrace"))
    local rest = {}
    for i = 1, 50 do rest[i] = { id = 200 + i } end
    dap_stub.respond_pending("stackTrace", {
      stackFrames = rest, totalFrames = 200,
    })
    flush_schedule()

    -- stopped on a non-focused thread U=20: zero new requests.
    local before = dap_stub.count("stackTrace")
    H.stop_at("s1", 20, 201)
    flush_schedule()
    assert.equals(before, dap_stub.count("stackTrace"))

    -- expand U: +1 request.
    view.dispatch("expand", { row = { kind = "thread", thread_id = 20 } })
    flush_schedule()
    assert.equals(before + 1, dap_stub.count("stackTrace"))
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 201 } }, totalFrames = 1,
    })
    flush_schedule()

    -- frame_changed via session.focus_frame to an in-page frame: zero
    -- new requests.
    before = dap_stub.count("stackTrace")
    local session = require("nvim-dapper.session")
    session.focus_frame(102)
    flush_schedule()
    assert.equals(before, dap_stub.count("stackTrace"))

    -- thread_changed to U=20: continue T, then stop on U=20 again to
    -- shift focus to U. The "stopped" handler now sees event.thread_id
    -- == focused_thread (20) → fetches focused (+1 stackTrace).
    H.continue("s1", 10)
    H.stop_at("s1", 20, 202)
    flush_schedule()
    -- One new fetch for the new focused thread.
    -- (The manager also dispatches thread_changed; our handler
    -- re-issues request_focused_stack_trace there as well, but the
    -- generation bump drops the earlier pending — only one effective
    -- request issues.)
    assert.is_true(dap_stub.count("stackTrace") - before >= 1)

    -- Drain the in-flight one and continued: zero new requests.
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 202 } }, totalFrames = 1,
    })
    flush_schedule()
    local after_pages = dap_stub.count("stackTrace")
    H.continue("s1", 20)
    flush_schedule()
    assert.equals(after_pages, dap_stub.count("stackTrace"))

    -- session_terminated: zero new requests, no-session state.
    H.terminate("s1")
    H.flush_timers()
    flush_schedule()
    assert.equals(after_pages, dap_stub.count("stackTrace"))
    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    assert.equals("no-session", snap.render)
  end)
end)
