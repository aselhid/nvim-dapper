-- Unit tests for the nvim-dapper session manager.
-- Run with: nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests/session/"

local H = require("tests.session.mock_adapter")
local events = require("nvim-dapper.session.events")
local non_bp = require("tests.helpers.non_bp_event_recorder")

local kinds = non_bp.kinds

describe("Session manager", function()
  before_each(function()
    -- Reset recorded events and timers, then install a fresh mock dap + manager.
    H.reset()
    H.setup()
  end)

  after_each(function()
    H.teardown()
  end)

  -- ── 5.1: lifecycle ordering ─────────────────────────────────────────────

  it("5.1 session lifecycle: started → stopped → continued → terminated, no extra frame_changed", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)
    H.continue("s1", 1)
    H.terminate("s1")
    H.flush_timers()

    local evs = H.recorded_events()
    local k = kinds(evs)
    assert.are.same(
      { "session_started", "stopped", "continued", "session_terminated" },
      k
    )
  end)

  -- ── 5.2: stopped payload ────────────────────────────────────────────────

  it("5.2 stopped event carries thread_id, frame_id, reason", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 42, 7, "breakpoint")

    local stopped = H.events_of_kind("stopped")
    assert.equals(1, #stopped)
    assert.equals(42, stopped[1].thread_id)
    assert.equals(7,  stopped[1].frame_id)
    assert.equals("breakpoint", stopped[1].reason)
    assert.is_not_nil(stopped[1].session_id)
  end)

  -- ── 5.3: output payload ─────────────────────────────────────────────────

  it("5.3 output event carries text and reason (category)", function()
    H.start_session("s1")
    H.init_session("s1")
    H.output("s1", "stdout", "hello world\n")

    local out = H.events_of_kind("output")
    assert.equals(1, #out)
    assert.equals("hello world\n", out[1].text)
    assert.equals("stdout", out[1].reason)
  end)

  -- ── 5.4: mid-session pull ───────────────────────────────────────────────

  it("5.4 mid-session pull: is_paused and current_frame after stopped", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 5)

    assert.is_true(mgr.is_paused())
    assert.equals(5, mgr.current_frame())
  end)

  -- ── 5.5: no-session pull ────────────────────────────────────────────────

  it("5.5 accessors return nil/false when no session is active", function()
    local mgr = require("nvim-dapper.session.manager")
    assert.is_nil(mgr.current_session())
    assert.is_nil(mgr.current_thread())
    assert.is_nil(mgr.current_frame())
    assert.is_false(mgr.is_paused())
    assert.is_false(mgr.is_running())
  end)

  -- ── 5.6: push+pull synchronisation (frame_changed) ──────────────────────

  it("5.6 handler inside frame_changed sees new frame via current_frame()", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)

    local seen_frame = nil
    mgr.subscribe("fc-test", function(e)
      if e.kind == "frame_changed" then
        seen_frame = mgr.current_frame()
      end
    end)

    H.move_frame("s1", 11)
    assert.equals(11, seen_frame)
  end)

  -- ── 5.7: push+pull synchronisation (session_terminated) ─────────────────

  it("5.7 handler inside session_terminated sees nil current_session (no other live)", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("s1")
    H.init_session("s1")

    local seen_session = "NOT_CALLED"
    mgr.subscribe("term-test", function(e)
      if e.kind == "session_terminated" then
        seen_session = mgr.current_session()
      end
    end)

    H.terminate("s1")
    H.flush_timers()

    assert.is_nil(seen_session)
  end)

  it("5.7b handler inside session_terminated sees next focused session when one exists", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("s1")
    H.init_session("s1")
    H.start_session("s2")
    H.init_session("s2")

    local seen_session = "NOT_CALLED"
    mgr.subscribe("term-test", function(e)
      if e.kind == "session_terminated" then
        seen_session = mgr.current_session()
      end
    end)

    H.terminate("s1")
    H.flush_timers()

    -- After s1 terminates, focus moved to s2.
    assert.is_not_nil(seen_session)
  end)

  -- ── 5.8: continued sticky focus ─────────────────────────────────────────

  it("5.8 continued: is_paused false, current_frame nil, current_thread unchanged", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 5, 10)

    local paused_in_handler, frame_in_handler, thread_in_handler
    mgr.subscribe("cont-test", function(e)
      if e.kind == "continued" then
        paused_in_handler = mgr.is_paused()
        frame_in_handler  = mgr.current_frame()
        thread_in_handler = mgr.current_thread()
      end
    end)

    H.continue("s1", 5)

    assert.is_false(paused_in_handler)
    assert.is_nil(frame_in_handler)
    assert.equals(5, thread_in_handler)
  end)

  -- ── 5.9: step-on-multithread ────────────────────────────────────────────

  it("5.9 step-on-multithread: no thread_changed between continue(T) and stop(T)", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)   -- T=1 focused
    H.stop_at("s1", 2, 20)   -- V=2 also stopped (no refocus because T still stopped)

    -- Clear events to observe only the step sequence.
    H.reset()
    H.setup()  -- re-setup installs recorder fresh

    -- Re-enter state: two sessions with T focused, V stopped
    H.start_session("s1")
    H.init_session("s1")

    local mgr = require("nvim-dapper.session.manager")
    -- Manually drive the state: T focused+stopped, V stopped.
    H.stop_at("s1", 1, 10)
    H.stop_at("s1", 2, 20)
    -- Clear events again so only the step appears.
    local recorded_before = #H.recorded_events()

    H.continue("s1", 1)
    H.stop_at("s1", 1, 10)

    local evs = H.recorded_events()
    local step_evs = {}
    for i = recorded_before + 1, #evs do
      table.insert(step_evs, evs[i])
    end

    local k = kinds(step_evs)
    assert.are.same({ "continued", "stopped" }, k)
    assert.equals(1, mgr.current_thread())
  end)

  -- ── 5.9a: stopped on non-focused while focused still stopped ────────────

  it("5.9a stopped on non-focused thread while focused still stopped", function()
    H.start_session("s1")
    H.init_session("s1")

    local mgr = require("nvim-dapper.session.manager")
    H.stop_at("s1", 1, 10)  -- T=1 focused
    local before = #H.recorded_events()

    H.stop_at("s1", 2, 20)  -- U=2 stops; T still stopped

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    assert.equals(1, #new_evs)
    assert.equals("stopped", new_evs[1].kind)
    assert.equals(2, new_evs[1].thread_id)
    -- Focus unchanged.
    assert.equals(1, mgr.current_thread())
  end)

  -- ── 5.9b: stopped on non-focused after focused continued ────────────────

  it("5.9b stopped on non-focused thread after focused continued", function()
    H.start_session("s1")
    H.init_session("s1")

    local mgr = require("nvim-dapper.session.manager")
    H.stop_at("s1", 1, 10)  -- T=1 focused
    H.continue("s1", 1)     -- T continues; focus stays sticky on T

    local before = #H.recorded_events()
    local thread_in_changed = nil
    mgr.subscribe("refocus-test", function(e)
      if e.kind == "thread_changed" then
        thread_in_changed = mgr.current_thread()
      end
    end)

    H.stop_at("s1", 2, 20)  -- U=2 stops; T no longer stopped → refocus to U

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    local k = kinds(new_evs)
    -- Order: stopped(U), thread_changed(U, prev=T), frame_changed(U's frame)
    assert.are.same({ "stopped", "thread_changed", "frame_changed" }, k)
    assert.equals(2, new_evs[1].thread_id)
    assert.equals(2, new_evs[2].thread_id)
    assert.equals(1, new_evs[2].previous_thread_id)
    assert.equals(2, thread_in_changed)
  end)

  -- ── 5.9c: focused-thread death with another stopped ─────────────────────

  it("5.9c focused-thread death with another stopped thread", function()
    H.start_session("s1")
    H.init_session("s1")

    H.stop_at("s1", 1, 10)  -- T=1 focused
    H.stop_at("s1", 2, 20)  -- V=2 also stopped

    local mgr = require("nvim-dapper.session.manager")
    local before = #H.recorded_events()

    H.thread_exited("s1", 1)  -- T dies

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    local k = kinds(new_evs)
    -- thread_changed must precede frame_changed.
    assert.are.same({ "thread_changed", "frame_changed" }, k)
    assert.equals(2, new_evs[1].thread_id)
    assert.equals(1, new_evs[1].previous_thread_id)
    assert.equals(2, mgr.current_thread())
  end)

  it("5.9c2 focused-thread death moves current_frame to replacement stopped thread", function()
    H.start_session("s1")
    H.init_session("s1")

    H.stop_at("s1", 1, 10)
    H.stop_at("s1", 2, 20)

    local mgr = require("nvim-dapper.session.manager")
    local frame_seen_inside
    mgr.subscribe("replacement-frame-test", function(e)
      if e.kind == "frame_changed" then
        frame_seen_inside = mgr.current_frame()
      end
    end)
    local before = #H.recorded_events()

    H.thread_exited("s1", 1)

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    assert.are.same({ "thread_changed", "frame_changed" }, kinds(new_evs))
    assert.equals(2, mgr.current_thread())
    assert.equals(20, mgr.current_frame())
    assert.equals(20, new_evs[2].frame_id)
    assert.equals(20, frame_seen_inside)
  end)

  -- ── 5.9d: focused-thread death with no other stopped ────────────────────

  it("5.9d focused-thread death with no other stopped thread", function()
    H.start_session("s1")
    H.init_session("s1")

    H.stop_at("s1", 1, 10)  -- T=1 focused; only stopped thread

    local mgr = require("nvim-dapper.session.manager")
    local before = #H.recorded_events()

    H.thread_exited("s1", 1)

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    local k = kinds(new_evs)
    assert.are.same({ "thread_changed" }, k)
    assert.is_nil(new_evs[1].thread_id)
    assert.equals(1, new_evs[1].previous_thread_id)
    assert.is_nil(mgr.current_thread())
  end)

  -- ── 5.9e: non-focused thread death is silent ────────────────────────────

  it("5.9e non-focused thread death is silent", function()
    H.start_session("s1")
    H.init_session("s1")

    H.stop_at("s1", 1, 10)  -- T=1 focused

    local before = #H.recorded_events()
    H.thread_exited("s1", 2)  -- V=2 (never stopped)

    local evs = H.recorded_events()
    assert.equals(before, #evs)
  end)

  -- ── 5.9f: deterministic refocus ─────────────────────────────────────────

  it("5.9f deterministic refocus: lowest-numbered stopped thread", function()
    H.start_session("s1")
    H.init_session("s1")

    H.stop_at("s1", 1, 10)   -- T=1 focused
    H.stop_at("s1", 5, 50)   -- thread 5 stopped
    H.stop_at("s1", 2, 20)   -- thread 2 stopped

    local mgr = require("nvim-dapper.session.manager")
    H.thread_exited("s1", 1)  -- T dies; should focus 2 (not 5)

    assert.equals(2, mgr.current_thread())
  end)

  -- ── 5.9g: stopped on unannounced thread ─────────────────────────────────

  it("5.9g stopped on unannounced thread is accepted", function()
    H.start_session("s1")
    H.init_session("s1")

    H.stop_at("s1", 99, 7)  -- no thread_started(99) was sent

    local stopped = H.events_of_kind("stopped")
    assert.equals(1, #stopped)
    assert.equals(99, stopped[1].thread_id)
  end)

  -- ── 5.9h: first stopped sets focus without thread_changed ───────────────

  it("5.9h first stopped sets focused thread without separate thread_changed", function()
    H.start_session("s1")
    H.init_session("s1")

    local before = #H.recorded_events()
    H.stop_at("s1", 3, 1)

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    local k = kinds(new_evs)
    assert.are.same({ "stopped" }, k)

    local mgr = require("nvim-dapper.session.manager")
    assert.equals(3, mgr.current_thread())
  end)

  -- ── 5.10: subscriber-key teardown ───────────────────────────────────────

  it("5.10 subscriber-key teardown: neither handler runs after unsubscribe", function()
    local mgr = require("nvim-dapper.session.manager")
    local count = 0
    mgr.subscribe("view-a", function() count = count + 1 end)
    mgr.subscribe("view-a", function() count = count + 1 end)
    mgr.unsubscribe("view-a")

    H.start_session("s1")
    H.init_session("s1")

    assert.equals(0, count)
  end)

  -- ── 5.11: cross-subscriber isolation ────────────────────────────────────

  it("5.11 unsubscribing one id does not affect others", function()
    local mgr = require("nvim-dapper.session.manager")
    local a_count, b_count = 0, 0
    mgr.subscribe("view-a", function() a_count = a_count + 1 end)
    mgr.subscribe("view-b", function() b_count = b_count + 1 end)
    mgr.unsubscribe("view-a")

    H.start_session("s1")
    H.init_session("s1")

    assert.equals(0, a_count)
    assert.is_true(b_count > 0)
  end)

  -- ── 5.12: mount/unmount cycle ────────────────────────────────────────────

  it("5.12 subscribe+unsubscribe 100x leaves exactly one invocation", function()
    local mgr = require("nvim-dapper.session.manager")
    local count = 0
    local handler = non_bp.skip_bp(function(_e)
      count = count + 1
    end)
    for _ = 1, 100 do
      mgr.subscribe("cycling-view", handler)
      mgr.unsubscribe("cycling-view")
    end
    mgr.subscribe("cycling-view", handler)

    H.start_session("s1")
    H.init_session("s1")

    assert.equals(1, count)
  end)

  -- ── 5.13: per-subscriber error isolation ─────────────────────────────────

  it("5.13 erroring handler does not block next; error names the subscriber_id", function()
    local mgr = require("nvim-dapper.session.manager")
    local b_called = false
    local notified_msgs = {}  -- collect all notify calls; a later call must not clobber

    -- Stub vim.notify to capture all error messages during the test.
    local orig_notify = vim.notify
    vim.notify = function(msg, level)
      table.insert(notified_msgs, msg)
    end

    mgr.subscribe("bad-view", function(e)
      if e.kind == "session_started" then error("oops") end
    end)
    mgr.subscribe("good-view", function(e)
      if e.kind == "session_started" then b_called = true end
    end)

    H.start_session("s1")
    H.init_session("s1")

    vim.notify = orig_notify

    assert.is_true(b_called)
    assert.is_true(#notified_msgs > 0)
    local has_bad_view = false
    for _, msg in ipairs(notified_msgs) do
      -- Use plain=true (4th arg) because "-" is a magic char in Lua patterns.
      if msg:find("bad-view", 1, true) then has_bad_view = true; break end
    end
    assert.is_true(has_bad_view, "expected at least one notify mentioning 'bad-view'")
  end)

  -- ── 5.13a: mid-dispatch subscribe ───────────────────────────────────────

  it("5.13a handler added mid-dispatch is not invoked for in-flight event", function()
    local mgr = require("nvim-dapper.session.manager")
    local late_count = 0
    local next_count = 0

    mgr.subscribe("early", function(e)
      if e.kind == "session_started" then
        mgr.subscribe("late-joiner", non_bp.skip_bp(function(_ev)
          late_count = late_count + 1
        end))
      end
    end)

    H.start_session("s1")
    H.init_session("s1")    -- fires session_started

    -- late-joiner was registered during session_started, must NOT have been called.
    assert.equals(0, late_count)

    -- But it IS called for the next event.
    H.stop_at("s1", 1, 1)
    assert.is_true(late_count > 0)
  end)

  -- ── 5.13b: mid-dispatch unsubscribe-self ────────────────────────────────

  it("5.13b one-shot handler unsubscribes itself during dispatch; remaining handlers still run", function()
    local mgr = require("nvim-dapper.session.manager")
    local one_shot_count = 0
    local other_count = 0

    mgr.subscribe("one-shot", function(e)
      if e.kind == "session_started" then
        one_shot_count = one_shot_count + 1
        mgr.unsubscribe("one-shot")
      end
    end)
    mgr.subscribe("other-view", function(e)
      if e.kind == "session_started" then
        other_count = other_count + 1
      end
    end)

    H.start_session("s1")
    H.init_session("s1")   -- fires session_started: one-shot fires+removes itself; other-view fires
    H.stop_at("s1", 1, 1)  -- second event: one-shot must NOT fire again

    assert.equals(1, one_shot_count)  -- one-shot ran exactly once for the in-flight event
    assert.equals(1, other_count)     -- other-view ran for the same in-flight event
  end)

  -- ── 5.13c: unsubscribe + subscribe under same id mid-dispatch ───────────

  it("5.13c resubscribe under same id mid-dispatch does not replay new handler for in-flight event", function()
    local mgr = require("nvim-dapper.session.manager")
    local old_count = 0
    local new_count = 0

    local new_handler = non_bp.skip_bp(function(_ev)
      new_count = new_count + 1
    end)

    mgr.subscribe("swap", function(e)
      if e.kind == "session_started" then
        old_count = old_count + 1
        -- Remove ourselves and immediately install a replacement under the same id.
        mgr.unsubscribe("swap")
        mgr.subscribe("swap", new_handler)
      end
    end)

    H.start_session("s1")
    H.init_session("s1")   -- fires session_started

    -- The original handler ran exactly once.  The replacement under the same id
    -- must NOT have fired for the in-flight session_started event.
    assert.equals(1, old_count)
    assert.equals(0, new_count)

    -- But it IS in effect for the next event.
    H.stop_at("s1", 1, 1)
    assert.is_true(new_count > 0)
  end)

  -- ── 5.14: unknown event kinds rejected ──────────────────────────────────

  it("5.14 unknown event kind is rejected and not dispatched", function()
    local events_mod = require("nvim-dapper.session.events")

    local notified = nil
    local orig = vim.notify
    vim.notify = function(msg) notified = msg end

    -- Directly attempt to dispatch an unknown kind via events.make should fail.
    local ok = pcall(events_mod.make, "not_a_real_kind", {})
    vim.notify = orig

    assert.is_false(ok)
  end)

  -- ── 5.15: adapter_failed reasons ─────────────────────────────────────────
  -- Note: "spawn_failed" is a reserved reason in the design but nvim-dap 0.8.0
  -- does not expose a synchronous spawn-failure callback.  Spawn failures
  -- surface as "init_timeout" instead.  See docs/session-manager.md for details.

  it("5.15 adapter_failed early_exit: exit before init emits adapter_failed", function()
    H.start_session("s1", false)
    H.exit("s1", 1)   -- exits before init_session

    local failed = H.events_of_kind("adapter_failed")
    assert.equals(1, #failed)
    assert.equals("early_exit", failed[1].reason)
    assert.equals(0, #H.events_of_kind("session_started"))
  end)

  it("5.15b adapter_failed init_timeout: timer fires when init never arrives", function()
    H.start_session("s1", false)
    -- Don't call init_session; flush timers to simulate timeout.
    H.flush_timers()

    local failed = H.events_of_kind("adapter_failed")
    assert.equals(1, #failed)
    assert.equals("init_timeout", failed[1].reason)
  end)

  -- ── 5.16: attach_failed reasons ─────────────────────────────────────────
  -- The former 5.16a (`attach_error_response`) exercised a buggy code path
  -- where the JSON-RPC error envelope was misread as a response body whose
  -- `error` field then drove an `attach_failed` dispatch. After the
  -- (session, err, body, request_args) signature fix, the equivalent
  -- scenario is covered by `after_listener_error_spec.lua::4.6` — adapter
  -- errors surface as a WARN notify; cleanup is the init_timeout_timer's
  -- responsibility.

  it("5.16b attach_failed connection_closed_pre_init", function()
    H.start_session("s1", true)
    H.disconnect("s1")  -- disconnect before init

    local failed = H.events_of_kind("attach_failed")
    assert.equals(1, #failed)
    assert.equals("connection_closed_pre_init", failed[1].reason)
    -- A launch-vs-attach mismatch here would emit adapter_failed instead.
    assert.equals(0, #H.events_of_kind("adapter_failed"))
  end)

  it("5.16c adapter_failed connection_closed_pre_init (launch session)", function()
    H.start_session("s1", false)  -- launch (not attach)
    H.disconnect("s1")             -- disconnect before init

    local failed = H.events_of_kind("adapter_failed")
    assert.equals(1, #failed)
    assert.equals("connection_closed_pre_init", failed[1].reason)
    -- attach_failed must NOT fire for launch-session pre-init disconnect.
    assert.equals(0, #H.events_of_kind("attach_failed"))
  end)

  -- ── 5.17: termination dedup ──────────────────────────────────────────────

  it("5.17a exited then terminated within window → one session_terminated with exited+terminated", function()
    H.start_session("s1")
    H.init_session("s1")
    H.exit("s1", 0)
    H.terminate("s1")
    H.flush_timers()

    local term = H.events_of_kind("session_terminated")
    assert.equals(1, #term)
    assert.equals("exited+terminated", term[1].reason)
  end)

  it("5.17b terminated then exited within window → one event with exited+terminated", function()
    H.start_session("s1")
    H.init_session("s1")
    H.terminate("s1")
    H.exit("s1", 0)
    H.flush_timers()

    local term = H.events_of_kind("session_terminated")
    assert.equals(1, #term)
    assert.equals("exited+terminated", term[1].reason)
  end)

  it("5.17c only exited → reason is 'exited'", function()
    H.start_session("s1")
    H.init_session("s1")
    H.exit("s1", 1)
    H.flush_timers()

    local term = H.events_of_kind("session_terminated")
    assert.equals(1, #term)
    assert.equals("exited", term[1].reason)
  end)

  it("5.17d only terminated → reason is 'terminated'", function()
    H.start_session("s1")
    H.init_session("s1")
    H.terminate("s1")
    H.flush_timers()

    local term = H.events_of_kind("session_terminated")
    assert.equals(1, #term)
    assert.equals("terminated", term[1].reason)
  end)

  it("5.17e terminate request response completes termination immediately", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1", false, { name = "Debug API" })
    H.init_session("s1")

    H.terminate_request("s1")

    local term = H.events_of_kind("session_terminated")
    assert.equals(1, #term)
    assert.equals("terminated", term[1].reason)
    assert.is_nil(session.current_session())
    local status = session.current_status()
    assert.equals("stopped", status.state)
    assert.equals("STOPPED", status.label)
    assert.equals("Debug API", status.profile)
  end)

  it("5.17f raw session close completes stale disconnect timeout path", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1", false, { name = "Debug API" })
    H.init_session("s1")

    H.close_session("s1")
    H.flush_timers()

    local term = H.events_of_kind("session_terminated")
    assert.equals(1, #term)
    assert.equals("terminated", term[1].reason)
    assert.is_nil(session.current_session())
    local status = session.current_status()
    assert.equals("stopped", status.state)
    assert.equals("STOPPED", status.label)
    assert.equals("Debug API", status.profile)
  end)

  -- ── 5.18: child-session observation ─────────────────────────────────────

  it("5.18 child session started: session_started for child, no termination of parent", function()
    H.start_session("parent")
    H.init_session("parent")
    H.start_child_session("parent", "child")

    local started = H.events_of_kind("session_started")
    local terminated = H.events_of_kind("session_terminated")

    assert.equals(2, #started)  -- parent + child
    assert.equals(0, #terminated)
  end)

  -- ── 5.19: focus shift on stopped in another session ──────────────────────

  it("5.19 focus shift on stopped in session B", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("A")
    H.init_session("A")
    H.stop_at("A", 1, 1)

    H.start_session("B")
    H.init_session("B")

    local before = #H.recorded_events()
    H.stop_at("B", 1, 1)  -- B stops → focus shifts from A to B

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    local k = kinds(new_evs)
    -- stopped(B) then focus_changed(B, prev=A).
    assert.are.same({ "stopped", "focus_changed" }, k)
    assert.equals("B", new_evs[2].session_id)
    assert.equals("A", new_evs[2].previous_session_id)
    assert.equals("B", mgr.current_session())
  end)

  -- ── 5.20: focus shift on termination of focused session ─────────────────

  it("5.20 focus shifts to remaining session when focused session terminates", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("A")
    H.init_session("A")
    H.start_session("B")
    H.init_session("B")

    -- A is focused (initialised first; or drive a stopped on A to be sure)
    local a_id = mgr.current_session()

    H.terminate(a_id)
    H.flush_timers()

    local term = H.events_of_kind("session_terminated")
    local fc   = H.events_of_kind("focus_changed")

    assert.equals(1, #term)
    assert.equals(1, #fc)
    -- Focus changed from A to the other session.
    assert.is_not_nil(mgr.current_session())
    assert.are_not.equal(a_id, mgr.current_session())
  end)

  -- ── 5.21: no focus_changed when stopped in already-focused session ───────

  it("5.21 no focus_changed when stopped fires in the already-focused session", function()
    H.start_session("A")
    H.init_session("A")

    local before = #H.recorded_events()
    H.stop_at("A", 1, 1)

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    for _, e in ipairs(new_evs) do
      assert.are_not.equal("focus_changed", e.kind)
    end
  end)

  -- ── 5.22: frame_changed on move_frame; no duplicate on initial pause ─────

  it("5.22a frame_changed fires on dap.up/dap.down", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)

    local before = #H.recorded_events()
    H.move_frame("s1", 11)

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    assert.equals(1, #new_evs)
    assert.equals("frame_changed", new_evs[1].kind)
    assert.equals(11, new_evs[1].frame_id)
  end)

  it("5.22b no-op stackTrace does not emit frame_changed", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)

    local before = #H.recorded_events()
    H.stacktrace_noop("s1")  -- fires after.stackTrace but frame didn't change

    local evs = H.recorded_events()
    assert.equals(before, #evs)
  end)

  it("5.22c initial pause exception: no frame_changed after first stopped + stackTrace for same frame", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)   -- first stop; last_frame_id_seen = 10

    local before = #H.recorded_events()
    -- Fire stackTrace for the same frame id that stopped carried.
    H.stacktrace_noop("s1")  -- session.current_frame.id is still 10

    local evs = H.recorded_events()
    assert.equals(before, #evs)  -- no frame_changed
  end)

  it("5.22d re-stop of focused thread at new frame emits frame_changed without stackTrace", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)   -- first stop at frame 10; last_frame_id_seen = 10
    H.continue("s1", 1)      -- continue; frame_id cleared, last_frame_id_seen retained = 10

    local before = #H.recorded_events()
    H.stop_at("s1", 1, 11)   -- re-stop at frame 11 (no stackTrace fires)

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    local k = kinds(new_evs)
    assert.are.same({ "stopped", "frame_changed" }, k)
    assert.equals(11, new_evs[2].frame_id)
  end)

  it("5.22e re-stop of focused thread at same frame does not emit frame_changed", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)   -- first stop at frame 10
    H.continue("s1", 1)

    local before = #H.recorded_events()
    H.stop_at("s1", 1, 10)   -- re-stop at same frame 10

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    local k = kinds(new_evs)
    assert.are.same({ "stopped" }, k)  -- no frame_changed: same frame as before continue
  end)

  it("5.22f continued without allThreadsContinued defaults to all threads continued", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)
    H.stop_at("s1", 2, 20)

    local before = #H.recorded_events()
    H.continue_with_body("s1", { threadId = 1 })

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    assert.are.same({ "continued" }, kinds(new_evs))
    assert.is_nil(new_evs[1].thread_id)
    assert.is_false(mgr.is_paused())
    assert.is_nil(mgr.current_frame())

    H.thread_exited("s1", 1)
    assert.is_nil(mgr.current_thread())
  end)

  it("5.22g continued with explicit allThreadsContinued=false keeps other stopped threads", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)
    H.stop_at("s1", 2, 20)

    local before = #H.recorded_events()
    H.continue_with_body("s1", { threadId = 1, allThreadsContinued = false })

    local evs = H.recorded_events()
    local new_evs = {}
    for i = before + 1, #evs do table.insert(new_evs, evs[i]) end

    assert.are.same({ "continued" }, kinds(new_evs))
    assert.equals(1, new_evs[1].thread_id)

    H.thread_exited("s1", 1)
    assert.equals(2, mgr.current_thread())
  end)

  it("5.22h stopped without threadId dispatches safely without changing focus", function()
    local mgr = require("nvim-dapper.session.manager")
    H.start_session("s1")
    H.init_session("s1")

    local stopped
    mgr.subscribe("threadless-stop-test", function(e)
      if e.kind == "stopped" then stopped = e end
    end)

    assert.has_no.errors(function()
      H.stop_with_body("s1", { reason = "pause" })
    end)

    assert.is_truthy(stopped)
    assert.is_nil(stopped.thread_id)
    assert.equals("pause", stopped.reason)
    assert.is_nil(mgr.current_thread())
    assert.is_nil(mgr.current_frame())
  end)

  -- ── 5.23: zero buffers / windows / namespaces ────────────────────────────

  it("5.23 manager creates zero buffers, windows, and nvim_create_namespace calls", function()
    local ns_calls = 0
    local orig_ns = vim.api.nvim_create_namespace
    vim.api.nvim_create_namespace = function(name)
      ns_calls = ns_calls + 1
      return orig_ns(name)
    end

    local buf_count_before = #vim.api.nvim_list_bufs()
    local win_count_before = #vim.api.nvim_list_wins()

    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 1)
    H.continue("s1", 1)
    H.terminate("s1")
    H.flush_timers()

    vim.api.nvim_create_namespace = orig_ns

    assert.equals(buf_count_before, #vim.api.nvim_list_bufs())
    assert.equals(win_count_before, #vim.api.nvim_list_wins())
    assert.equals(0, ns_calls)
  end)

  -- ── 5.24: stopped triggers no DAP requests ───────────────────────────────

  it("5.24 stopped does not trigger any stackTrace/scopes/variables request", function()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 1)

    assert.equals(0, H.request_count("s1"))
  end)

  -- ── 5.25: wall-clock backstop ────────────────────────────────────────────

  it("5.25 full lifecycle completes under 50 ms wall-clock", function()
    local start = vim.uv and vim.uv.hrtime() or (vim.loop and vim.loop.hrtime()) or 0
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 1)
    H.continue("s1", 1)
    H.terminate("s1")
    H.flush_timers()
    local elapsed_ms = ((vim.uv and vim.uv.hrtime() or (vim.loop and vim.loop.hrtime()) or 0) - start) / 1e6
    assert.is_true(elapsed_ms < 50, string.format("lifecycle took %.2f ms", elapsed_ms))
  end)

  -- ── 5.26: focused status snapshot ───────────────────────────────────────

  it("5.26a current_status is idle before any session", function()
    local session = require("nvim-dapper.session")
    local status = session.current_status()

    assert.equals("idle", status.state)
    assert.equals("IDLE", status.label)
    assert.is_nil(status.profile)
    assert.is_nil(status.target)
    assert.is_nil(status.connection)
    assert.is_nil(status.pid)
    assert.is_nil(status.location)
  end)

  it("5.26b current_status captures launch profile and target", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1", false, {
      name = "Debug API",
      request = "launch",
      program = "/repo/server.js",
    })
    H.init_session("s1")

    local status = session.current_status()
    assert.equals("running", status.state)
    assert.equals("RUNNING", status.label)
    assert.equals("Debug API", status.profile)
    assert.equals("launch", status.request)
    assert.equals("/repo/server.js", status.target)
  end)

  it("5.26c current_status captures attach connection and pid", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1", true, {
      name = "Remote-Docker",
      request = "attach",
      host = "192.168.1.50",
      port = 9229,
      processId = 12345,
    })
    H.init_session("s1")

    local status = session.current_status()
    assert.equals("running", status.state)
    assert.equals("Remote-Docker", status.profile)
    assert.equals("attach", status.request)
    assert.equals("192.168.1.50:9229", status.connection)
    assert.equals(12345, status.pid)
  end)

  it("5.26c2 current_status captures nested launch or attach arguments", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1", true, {
      command = "attach",
      arguments = {
        name = "Remote-Docker",
        request = "attach",
        host = "192.168.1.50",
        port = 9229,
        processId = 12345,
      },
    })
    H.init_session("s1")

    local status = session.current_status()
    assert.equals("running", status.state)
    assert.equals("Remote-Docker", status.profile)
    assert.equals("attach", status.request)
    assert.equals("192.168.1.50:9229", status.connection)
    assert.equals(12345, status.pid)
  end)

  it("5.26c3 current_status captures session config when initialized arrives before start response", function()
    local session = require("nvim-dapper.session")
    H.create_session_without_start("s1", {
      name = "Debug API",
      request = "launch",
      program = "/repo/server.js",
    })
    H.init_session("s1")

    local status = session.current_status()
    assert.equals("running", status.state)
    assert.equals("Debug API", status.profile)
    assert.equals("launch", status.request)
    assert.equals("/repo/server.js", status.target)
  end)

  it("5.26d current_status derives paused location from observed current frame", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10, "breakpoint", {
      source = { path = "/repo/src/auth.js" },
      line = 18,
    })

    local status = session.current_status()
    assert.equals("paused", status.state)
    assert.equals("PAUSED", status.label)
    assert.equals("@ auth.js:18", status.location)
  end)

  it("5.26e continued status clears paused location", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10, "breakpoint", {
      source = { path = "/repo/src/auth.js" },
      line = 18,
    })
    H.continue("s1", 1)

    local status = session.current_status()
    assert.equals("running", status.state)
    assert.is_nil(status.location)
  end)

  it("5.26f terminated session retains last display metadata as stopped", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1", true, {
      name = "Remote-Docker",
      host = "192.168.1.50",
    })
    H.init_session("s1")
    H.terminate("s1")
    H.flush_timers()

    local status = session.current_status()
    assert.equals("stopped", status.state)
    assert.equals("STOPPED", status.label)
    assert.equals("Remote-Docker", status.profile)
    assert.equals("192.168.1.50", status.connection)
  end)

  it("5.26g new session replaces stopped metadata", function()
    local session = require("nvim-dapper.session")
    H.start_session("old", true, {
      name = "Remote-Docker",
      host = "192.168.1.50",
      processId = 12345,
    })
    H.init_session("old")
    H.terminate("old")
    H.flush_timers()

    H.start_session("new", false, {
      name = "Debug API",
      program = "/repo/server.js",
    })
    H.init_session("new")

    local status = session.current_status()
    assert.equals("running", status.state)
    assert.equals("Debug API", status.profile)
    assert.equals("/repo/server.js", status.target)
    assert.is_nil(status.connection)
    assert.is_nil(status.pid)
  end)

  it("5.26h current_status returns a fresh copy", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1", false, { name = "Debug API" })
    H.init_session("s1")

    local one = session.current_status()
    one.state = "mutated"
    one.profile = "mutated"

    local two = session.current_status()
    assert.equals("running", two.state)
    assert.equals("Debug API", two.profile)
  end)

  it("5.26i missing paused location does not trigger DAP requests", function()
    local session = require("nvim-dapper.session")
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 10)

    local status = session.current_status()
    assert.equals("paused", status.state)
    assert.is_nil(status.location)
    assert.equals(0, H.request_count("s1"))
  end)

  it("5.26j focused child target uses root profile while running and paused", function()
    local session = require("nvim-dapper.session")
    H.start_session("root", false, {
      name = "Chrome Debug",
      request = "launch",
      url = "http://localhost:3000",
    })
    H.init_session("root")
    H.start_child_session("root", "target", nil, {
      name = "about:blank",
      request = "launch",
      url = "about:blank",
    })

    H.stop_at("target", 1, 10, "breakpoint", {
      source = { path = "/repo/src/app.js" },
      line = 18,
    })

    local paused = session.current_status()
    assert.equals("paused", paused.state)
    assert.equals("Chrome Debug", paused.profile)
    assert.equals("@ app.js:18", paused.location)

    H.continue("target", 1)

    local running = session.current_status()
    assert.equals("running", running.state)
    assert.equals("Chrome Debug", running.profile)
    assert.are_not.equal("about:blank", running.profile)
  end)

  it("5.26k root termination is visible while only an internal child remains", function()
    local session = require("nvim-dapper.session")
    H.start_session("root", false, {
      name = "Chrome Debug",
      request = "launch",
      url = "http://localhost:3000",
    })
    H.init_session("root")
    H.start_child_session("root", "target", nil, {
      name = "about:blank",
      request = "launch",
      url = "about:blank",
    })
    H.stop_at("target", 1, 10)
    H.continue("target", 1)

    H.terminate("root")
    H.flush_timers()

    local status = session.current_status()
    assert.equals("stopped", status.state)
    assert.equals("STOPPED", status.label)
    assert.equals("Chrome Debug", status.profile)
  end)

  it("5.27 dapper.SessionEventKind annotation includes breakpoint", function()
    local lines = table.concat(vim.fn.readfile("lua/nvim-dapper/session/types.lua"), "\n")
    assert.is_truthy(lines:find('---| "breakpoint"', 1, true))
  end)

end)
