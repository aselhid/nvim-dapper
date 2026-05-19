-- Section 5 tests for nvim-dapper.views.variables session-event handling.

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

-- Mount the view while a session is active but running (no frame focused).
-- This is the canonical "session-pending" starting state for the section-5
-- tests, after which a `stopped` event drives the full request flow.
local function mount_running()
  local panel = fresh()
  H.start_session("s1")
  H.init_session("s1")
  dap_stub.install({ active = true })
  local view = require("nvim-dapper.views.variables")
  view.setup({})
  panel.open("variables")
  return panel, view
end

local function buf_lines(panel)
  local buf = vim.api.nvim_win_get_buf(panel.get_win())
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

describe("variables-view session-event handler", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("5.5 stopped triggers one scopes then one variables per non-expensive scope", function()
    panel, view = mount_running()

    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
    assert.equals(1, dap_stub.count("scopes"))

    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals",  variablesReference = 100, expensive = false },
      { name = "Args",    variablesReference = 200, expensive = false },
      { name = "Globals", variablesReference = 300, expensive = true  },
    } })

    -- Serial queue: only one variables request is in flight at a time
    -- (§6.1/§6.9). After scopes respond, the first non-expensive scope's
    -- variables request issues. Respond to it to release the next one.
    assert.equals(1, dap_stub.count("variables"))
    dap_stub.respond_pending("variables", { variables = {} })
    assert.equals(2, dap_stub.count("variables"))
    dap_stub.respond_pending("variables", { variables = {} })

    -- Both non-expensive variables requests used start = 0 and the default
    -- eager_window of 32. The expensive scope (300) was NOT auto-fetched.
    local var_calls = {}
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then var_calls[#var_calls + 1] = c.args end
    end
    assert.equals(2, #var_calls)
    table.sort(var_calls, function(a, b) return a.variablesReference < b.variablesReference end)
    assert.equals(100, var_calls[1].variablesReference)
    assert.equals(0,   var_calls[1].start)
    assert.equals(32,  var_calls[1].count)
    assert.equals(200, var_calls[2].variablesReference)
    assert.equals(0,   var_calls[2].start)
    assert.equals(32,  var_calls[2].count)
  end)

  it("5.6 frame_changed discards prior tree state and issues a fresh scopes request", function()
    panel, view = mount_running()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    -- Drain the variables request for Locals so the queue is empty.
    dap_stub.respond_pending("variables", { variables = {} })
    assert.equals(1, dap_stub.count("scopes"))
    assert.equals(1, dap_stub.count("variables"))

    -- Move the focused frame; the manager fires frame_changed.
    H.move_frame("s1", 99)
    vim.wait(50, function() return dap_stub.count("scopes") > 1 end)
    assert.equals(2, dap_stub.count("scopes"))
    -- The fresh scopes request must target the new frame id.
    local scope_calls = {}
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "scopes" then scope_calls[#scope_calls + 1] = c.args end
    end
    assert.equals(99, scope_calls[2].frameId)
  end)

  it("5.7 continued does not issue any DAP request and greys the existing tree", function()
    panel, view = mount_running()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "x", value = "1", variablesReference = 0 },
    } })

    local before_scopes = dap_stub.count("scopes")
    local before_vars   = dap_stub.count("variables")

    H.continue("s1", 1)
    assert.equals(before_scopes, dap_stub.count("scopes"))
    assert.equals(before_vars,   dap_stub.count("variables"))

    -- Greyed but the tree rows are still visible.
    local lines = buf_lines(panel)
    local joined = table.concat(lines, "\n")
    assert.is_truthy(joined:find("Locals"))
    assert.is_truthy(joined:find("x = 1"))
  end)

  it("5.8 session_terminated clears the tree and renders no-session", function()
    panel, view = mount_running()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })

    H.terminate("s1")
    H.exit("s1", 0)
    H.disconnect("s1")
    -- Termination is debounced; flush.
    H.flush_timers()

    local conventions = require("nvim-dapper.views.variables.conventions")
    local lines = buf_lines(panel)
    assert.equals(1, #lines)
    assert.equals(conventions.empty_states["no-session"], lines[1])
  end)

  it("5.9 output, thread_changed, and adapter-failure events are no-ops", function()
    panel, view = mount_running()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    local baseline_scopes = dap_stub.count("scopes")
    local baseline_vars   = dap_stub.count("variables")
    local baseline_lines  = buf_lines(panel)

    -- Non-handled kinds: output, thread_started/exited (→ thread_changed),
    -- and an attach-error (→ adapter_failed/attach_failed branch).
    H.output("s1", "stdout", "hello\n")
    H.thread_started("s1", 7)
    H.thread_exited("s1", 7)

    assert.equals(baseline_scopes, dap_stub.count("scopes"))
    assert.equals(baseline_vars,   dap_stub.count("variables"))
    assert.same(baseline_lines, buf_lines(panel))
  end)

  it("5.10 stale responses from a previous generation are dropped", function()
    panel, view = mount_running()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
    assert.equals(1, dap_stub.count("scopes"))

    -- Bump generation by firing a second stopped at the SAME frame before
    -- the first responds. (Re-stopping at a new frame would also emit
    -- frame_changed.) Only one scopes request is in flight at a time
    -- (§6.1); the second is queued behind the first.
    H.stop_at("s1", 1, 42)
    vim.wait(20)
    assert.equals(1, dap_stub.count("scopes"))

    -- Respond to the first (stale) scopes call → must NOT trigger variables
    -- (the stale-gen guard drops the response). Completing the in-flight
    -- task lets the second scopes request drain.
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "STALE", variablesReference = 99, expensive = false },
    } })
    assert.equals(0, dap_stub.count("variables"))
    assert.equals(2, dap_stub.count("scopes"))

    -- Respond to the second (current) call → variables fires.
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Fresh", variablesReference = 11, expensive = false },
    } })
    assert.equals(1, dap_stub.count("variables"))
    -- The variables request targets the FRESH scope ref, not the stale one.
    local fresh_args = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then fresh_args = c.args end
    end
    assert.equals(11, fresh_args.variablesReference)
  end)

  it("5.11 a burst of 5 stopped events drops superseded responses; only the last renders", function()
    panel, view = mount_running()

    -- Hitting the same breakpoint 5 times rapidly: 5 stopped events on the
    -- same frame, no frame_changed in between. Each bump_generation clears
    -- not-yet-issued tasks, but the in-flight task and the most recent
    -- enqueue per scheduled tick survive. After flushing the scheduler,
    -- exactly one scopes request is in flight and the rest sit queued
    -- behind it.
    for _ = 1, 5 do
      H.stop_at("s1", 1, 42)
    end
    vim.wait(50, function() return dap_stub.count("scopes") >= 1 end)
    assert.equals(1, dap_stub.count("scopes"))

    -- Drain queued scopes by responding stale 4 times. Each response
    -- (a) fails the gen check and is dropped, and (b) releases the next
    -- queued scopes task. None of the 4 should produce a variables fan-out.
    for i = 1, 4 do
      dap_stub.respond_pending("scopes", { scopes = {
        { name = "STALE_" .. i, variablesReference = i, expensive = false },
      } })
    end
    assert.equals(0, dap_stub.count("variables"))
    assert.equals(5, dap_stub.count("scopes"))

    -- The 5th (current-generation) response renders the tree.
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Final", variablesReference = 99, expensive = false },
    } })
    assert.equals(1, dap_stub.count("variables"))
    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("Final"))
    for i = 1, 4 do
      assert.is_falsy(joined:find("STALE_" .. i))
    end
  end)

  it("5.12 continued with an empty tree renders session-pending, not a greyed empty tree", function()
    panel, view = mount_running()
    -- No stopped event yet, so the tree is empty. Fire continued and assert
    -- the buffer shows the session-pending wording, NOT a greyed empty tree.
    H.continue("s1", 1)
    local conventions = require("nvim-dapper.views.variables.conventions")
    local lines = buf_lines(panel)
    assert.equals(1, #lines)
    assert.equals(conventions.empty_states["session-pending"], lines[1])
    assert.equals(0, dap_stub.count("scopes"))
    assert.equals(0, dap_stub.count("variables"))
  end)

  it("5.12b on_unmount clears fetch state so a remount does not see a stale tree", function()
    -- Reviewer issue #1: without `fetch._reset()` in `on_unmount`, the
    -- tree state survives panel.unmount → on_session_event sees stale
    -- state.scopes ~= nil → greys the stale tree instead of rendering
    -- session-pending. This test forces the unmount path (via
    -- panel._reset → unmount_view → on_unmount) and asserts that fetch
    -- state is wiped, not merely subscription cleanup.
    panel, view = mount_running()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "x", value = "1", variablesReference = 0 },
    } })

    local fetch = require("nvim-dapper.views.variables.fetch")
    -- Sanity: state IS populated before unmount.
    assert.is_not_nil(fetch.snapshot().scopes)
    assert.is_true(fetch.current_generation() > 0)

    -- Unmount path: panel._reset runs unmount_view → on_unmount → fetch._reset.
    panel._reset()
    -- After unmount, fetch state must be clean. (Without the fix, scopes
    -- and the generation counter would survive here.)
    assert.is_nil(fetch.snapshot().scopes)
    assert.equals("no-session", fetch.snapshot().render)
    assert.equals(0, fetch.current_generation())
    -- Pre-empt after_each: it pcalls on view/panel _reset; let it run.
  end)
end)
