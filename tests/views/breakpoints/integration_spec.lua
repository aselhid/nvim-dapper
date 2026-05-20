-- §12 end-to-end & §3.4 enforcement integration spec.
--
-- Full lifecycle: session_started (empty bootstrap) → breakpoint events
-- from event_breakpoint adding two source bps to a.ts + one fn bp → user
-- invokes toggle-enabled on one row → user invokes edit-condition with
-- a new expression → user invokes remove on another row → adapter fires
-- event_breakpoint with verified = false + message → session_terminated.
--
-- Request-count assertions at every milestone:
--   * zero "list-fetch" DAP requests (stackTrace/scopes/variables/evaluate)
--   * one setBreakpoints per side-effecting action
--   * zero confirmation prompts (no vim.ui.select / vim.ui.input outside
--     edit-condition)

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_breakpoints = require("tests.helpers.reload_breakpoints")

local function fresh()
  H.reset()
  H.setup()
  H.install_dap_breakpoints_stub({})
  reload_breakpoints.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

describe("breakpoints-view §3.4 integration", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
  end)

  it("12.1 full lifecycle issues 3 setBreakpoints, zero list-fetch requests, zero confirmations", function()
    panel = fresh()
    dap_stub.install({ active = true })
    -- Pre-queue successful responses so the serial drain advances after
    -- each side-effecting request (otherwise the second action's request
    -- would stay queued behind an in-flight one without a cb).
    for _ = 1, 10 do
      dap_stub.queue_response("setBreakpoints", { breakpoints = {} })
      dap_stub.queue_response("setFunctionBreakpoints", { breakpoints = {} })
      dap_stub.queue_response("setExceptionBreakpoints", {})
    end
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")

    -- Track vim.ui.select calls (confirmation surface) and vim.ui.input.
    local ui_select_count = 0
    local ui_input_count = 0
    local orig_select = vim.ui.select
    local orig_input = vim.ui.input
    vim.ui.select = function(...) ui_select_count = ui_select_count + 1; return orig_select and orig_select(...) end
    vim.ui.input  = function(...) ui_input_count = ui_input_count + 1; return orig_input and orig_input(...) end

    -- 1. session_started (empty bootstrap).
    H.start_session("s1")
    H.init_session("s1")
    assert.equals(0, dap_stub.count("stackTrace"))
    assert.equals(0, dap_stub.count("setBreakpoints"))

    -- 2. event_breakpoint arrivals: two source bps in a.ts.
    H.fire_event_breakpoint("s1", {
      reason = "new",
      breakpoint = { id = 1, verified = true, source = { path = "/tmp/a.ts" }, line = 10 },
    })
    H.fire_event_breakpoint("s1", {
      reason = "new",
      breakpoint = { id = 2, verified = true, source = { path = "/tmp/a.ts" }, line = 20 },
    })

    -- 3. user invokes toggle-enabled on row 1.
    local row1 = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 1, source_path = "/tmp/a.ts", line = 10, enabled = true },
    }
    view.dispatch("toggle-enabled", { row = row1 })
    assert.equals(1, dap_stub.count("setBreakpoints"))

    -- 4. user invokes edit-condition with a new expression on row 2.
    local row2 = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 2, source_path = "/tmp/a.ts", line = 20, enabled = true },
    }
    view.dispatch("edit-condition", { row = row2, expression = "x > 5" })
    assert.equals(2, dap_stub.count("setBreakpoints"))

    -- 5. user invokes remove on row 1.
    view.dispatch("remove", { row = row1 })
    assert.equals(3, dap_stub.count("setBreakpoints"))

    -- 6. adapter fires event_breakpoint with verified=false + message.
    H.fire_event_breakpoint("s1", {
      reason = "changed",
      breakpoint = { id = 2, verified = false, message = "no symbol",
                     source = { path = "/tmp/a.ts" }, line = 20 },
    })

    -- 7. session_terminated.
    H.terminate("s1")
    H.flush_timers()

    vim.ui.select = orig_select
    vim.ui.input = orig_input

    -- Final assertions: no list-fetch DAP requests at all.
    assert.equals(0, dap_stub.count("stackTrace"))
    assert.equals(0, dap_stub.count("scopes"))
    assert.equals(0, dap_stub.count("variables"))
    assert.equals(0, dap_stub.count("evaluate"))
    assert.equals(0, dap_stub.count("threads"))
    -- No confirmation prompts.
    assert.equals(0, ui_select_count)
    -- vim.ui.input was bypassed by ctx.expression in every dispatch.
    assert.equals(0, ui_input_count)
    -- Exactly 3 set*Breakpoints requests total.
    assert.equals(3, dap_stub.count("setBreakpoints"))
    assert.equals(0, dap_stub.count("setFunctionBreakpoints"))
    assert.equals(0, dap_stub.count("setExceptionBreakpoints"))
  end)
end)
