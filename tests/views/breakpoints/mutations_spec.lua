-- §9 side-effecting action tests for the breakpoints view.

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

---Seed the manager with a specific tracked source breakpoint by firing
---`after.setBreakpoints` with the matching request/response.
local function arm_source_bp(session_id, path, line, id, opts)
  opts = opts or {}
  H.fire_set_breakpoints_response(session_id,
    { source = { path = path }, breakpoints = { { line = line, condition = opts.condition } } },
    { breakpoints = { { id = id, verified = true, line = line } } }
  )
end

local function source_buf(path)
  local bufnr = vim.fn.bufadd(path)
  vim.fn.bufload(bufnr)
  return bufnr
end

local function has_line(bps, path, line)
  for _, bp in ipairs(bps) do
    if bp.source_path == path and bp.line == line then return true end
  end
  return false
end

describe("breakpoints-view mutations", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
  end)

  it("9.6 toggle-enabled issues exactly one setBreakpoints request", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    arm_source_bp("s1", "/tmp/a.ts", 10, 1)
    -- Build a row at the cursor position via ctx.row.
    local row = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 1, source_path = "/tmp/a.ts", line = 10, enabled = true },
    }
    view.dispatch("toggle-enabled", { row = row })
    assert.equals(1, dap_stub.count("setBreakpoints"))
    -- The issued request inverts `enabled`; with enabled=false, the row
    -- is dropped from the request body.
    local calls = dap_stub.calls()
    local last = calls[#calls]
    assert.equals("/tmp/a.ts", last.args.source.path)
    assert.equals(0, #last.args.breakpoints)  -- row excluded because enabled=false
  end)

  it("9.7 remove issues exactly one setBreakpoints request with row excluded", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    arm_source_bp("s1", "/tmp/a.ts", 10, 1)
    arm_source_bp("s1", "/tmp/a.ts", 20, 2)
    -- Wait, arm_source_bp fires setBreakpoints which replaces the path; the second call
    -- replaces id=1 with id=2. Adjust: pass both at once.
    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 10 }, { line = 20 } } },
      { breakpoints = { { id = 1, verified = true, line = 10 }, { id = 2, verified = true, line = 20 } } }
    )
    local before = dap_stub.count("setBreakpoints")
    local row = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 1, source_path = "/tmp/a.ts", line = 10, enabled = true },
    }
    view.dispatch("remove", { row = row })
    assert.equals(before + 1, dap_stub.count("setBreakpoints"))
    local last = dap_stub.calls()[#dap_stub.calls()]
    -- Only line=20 should remain.
    assert.equals(1, #last.args.breakpoints)
    assert.equals(20, last.args.breakpoints[1].line)
  end)

  it("9.7a remove deletes the source breakpoint by adapter id before sync can restore it", function()
    panel = fresh()
    dap_stub.install({ active = true })
    local path = vim.fn.tempname() .. ".ts"
    local bufnr = source_buf(path)
    path = vim.api.nvim_buf_get_name(bufnr)
    local by_buf = {
      [bufnr] = {
        { id = 1, line = 10, enabled = true },
        { id = 2, line = 20, enabled = true },
      },
    }
    H.install_dap_breakpoints_stub(by_buf)
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    H.fire_set_breakpoints_response("s1",
      { source = { path = path }, breakpoints = { { line = 10 }, { line = 20 } } },
      { breakpoints = { { id = 1, verified = true, line = 10 }, { id = 2, verified = true, line = 20 } } }
    )

    local row = {
      kind = "source-bp", path = path,
      bp = { id = 1, source_path = path, line = 10, enabled = true },
    }
    view.dispatch("remove", { row = row })

    assert.equals(1, #by_buf[bufnr])
    assert.equals(20, by_buf[bufnr][1].line)

    require("nvim-dapper.session").sync_breakpoints()
    local synced = require("nvim-dapper.session").current_breakpoints()
    assert.is_false(has_line(synced, path, 10))
    assert.is_true(has_line(synced, path, 20))
  end)

  it("9.7b remove falls back to deleting a source breakpoint by buffer and line", function()
    panel = fresh()
    dap_stub.install({ active = true })
    local path = vim.fn.tempname() .. ".ts"
    local bufnr = source_buf(path)
    path = vim.api.nvim_buf_get_name(bufnr)
    local by_buf = {
      [bufnr] = {
        { line = 10, enabled = true },
        { id = 2, line = 20, enabled = true },
      },
    }
    H.install_dap_breakpoints_stub(by_buf)
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    H.fire_set_breakpoints_response("s1",
      { source = { path = path }, breakpoints = { { line = 10 }, { line = 20 } } },
      { breakpoints = { { verified = true, line = 10 }, { id = 2, verified = true, line = 20 } } }
    )

    local row = {
      kind = "source-bp", path = path,
      bp = { source_path = path, line = 10, enabled = true },
    }
    view.dispatch("remove", { row = row })

    assert.equals(1, #by_buf[bufnr])
    assert.equals(20, by_buf[bufnr][1].line)
  end)

  it("9.8 edit-condition non-empty issues setBreakpoints with new condition", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 10 } } },
      { breakpoints = { { id = 1, verified = true, line = 10 } } }
    )
    local before = dap_stub.count("setBreakpoints")
    local row = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 1, source_path = "/tmp/a.ts", line = 10, enabled = true },
    }
    view.dispatch("edit-condition", { row = row, expression = "x > 5" })
    assert.equals(before + 1, dap_stub.count("setBreakpoints"))
    local last = dap_stub.calls()[#dap_stub.calls()]
    assert.equals("x > 5", last.args.breakpoints[1].condition)
  end)

  it("9.8 edit-condition empty input clears the condition", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 10, condition = "old" } } },
      { breakpoints = { { id = 1, verified = true, line = 10 } } }
    )
    local before = dap_stub.count("setBreakpoints")
    local row = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 1, source_path = "/tmp/a.ts", line = 10, enabled = true, condition = "old" },
    }
    view.dispatch("edit-condition", { row = row, expression = "" })
    assert.equals(before + 1, dap_stub.count("setBreakpoints"))
    local last = dap_stub.calls()[#dap_stub.calls()]
    assert.is_nil(last.args.breakpoints[1].condition)
  end)

  it("9.9 with no active session each action notifies and issues zero requests", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    local notified = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, level) notified[#notified + 1] = { msg, level } end

    local row = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 1, source_path = "/tmp/a.ts", line = 10, enabled = true },
    }
    view.dispatch("toggle-enabled", { row = row })
    view.dispatch("remove", { row = row })
    view.dispatch("edit-condition", { row = row, expression = "x" })

    vim.notify = orig_notify

    assert.is_true(#notified >= 3)
    assert.equals(0, dap_stub.count("setBreakpoints"))
  end)

  it("9.12 rapid toggle on two rows queues serially (≤1 in flight)", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.init_session("s1")
    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 10 }, { line = 20 } } },
      { breakpoints = { { id = 1, verified = true, line = 10 }, { id = 2, verified = true, line = 20 } } }
    )
    -- Important: prevent the stub from auto-completing the request so we
    -- can observe the in-flight state.
    -- The stub fires queued responses synchronously inside request(); to make
    -- requests "pending" we just don't queue any response (cb stays pending).
    local before = dap_stub.count("setBreakpoints")
    local row1 = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 1, source_path = "/tmp/a.ts", line = 10, enabled = true },
    }
    local row2 = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 2, source_path = "/tmp/a.ts", line = 20, enabled = true },
    }
    view.dispatch("toggle-enabled", { row = row1 })
    view.dispatch("toggle-enabled", { row = row2 })
    -- Only one request in flight at a time: the second action is queued.
    assert.equals(before + 1, dap_stub.count("setBreakpoints"))
    local _, in_flight = view._queue_depth()
    assert.is_true(in_flight)
  end)

  it("uses the active session helper when enabling uncaught exceptions without mutating dap.defaults", function()
    panel = fresh()
    dap_stub.install({
      active = true,
      defaults = { fallback = { exception_breakpoints = { "caught" } } },
      capabilities = {
        exceptionBreakpointFilters = {
          { filter = "caught", label = "Caught" },
          { filter = "uncaught", label = "Uncaught", supportsCondition = true },
        },
      },
    })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.set_session_capabilities("s1", {
      exceptionBreakpointFilters = {
        { filter = "caught", label = "Caught" },
        { filter = "uncaught", label = "Uncaught", supportsCondition = true },
      },
    })
    H.init_session("s1")

    local dap = require("dap")
    local defaults_before = vim.deepcopy(dap.defaults)
    local row = {
      kind = "ex-filter",
      filter = {
        filter_id = "uncaught",
        label = "Uncaught",
        enabled = false,
        supports_condition = true,
      },
    }

    view.dispatch("toggle-enabled", { row = row })

    assert.equals(1, dap_stub.count("set_exception_breakpoints"))
    assert.equals(0, dap_stub.count("setExceptionBreakpoints"))
    local helper_call = dap_stub.calls()[#dap_stub.calls()]
    assert.same({ "uncaught" }, helper_call.filters)
    assert.same(defaults_before, dap.defaults)
  end)

  it("arms child target sessions when the active js-debug session is a pwa-chrome root", function()
    panel = fresh()
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")

    local caps = {
      exceptionBreakpointFilters = {
        { filter = "all", label = "Caught Exceptions", supportsCondition = true },
        { filter = "uncaught", label = "Uncaught Exceptions", supportsCondition = true },
      },
    }
    H.start_session("root")
    H.set_session_capabilities("root", caps)
    H.init_session("root")
    H.start_child_session("root", "target", caps)
    H.set_active_session("root")

    local row = {
      kind = "ex-filter",
      filter = {
        filter_id = "all",
        label = "Caught Exceptions",
        enabled = false,
        supports_condition = true,
      },
    }

    view.dispatch("toggle-enabled", { row = row })

    assert.equals(1, H.exception_call_count("root"))
    assert.equals(1, H.exception_call_count("target"))
    assert.same({ "all" }, H.last_exception_call("target").filters)
  end)

  it("queues an exception-filter mutation behind source mutations and drains after helper failure", function()
    panel = fresh()
    dap_stub.install({
      active = true,
      capabilities = {
        exceptionBreakpointFilters = {
          { filter = "uncaught", label = "Uncaught" },
        },
      },
    })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    H.start_session("s1")
    H.set_session_capabilities("s1", {
      exceptionBreakpointFilters = {
        { filter = "uncaught", label = "Uncaught" },
      },
    })
    H.init_session("s1")
    H.fire_set_breakpoints_response("s1",
      { source = { path = "/tmp/a.ts" }, breakpoints = { { line = 10 }, { line = 20 } } },
      { breakpoints = { { id = 1, verified = true, line = 10 }, { id = 2, verified = true, line = 20 } } }
    )

    local row1 = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 1, source_path = "/tmp/a.ts", line = 10, enabled = true },
    }
    local row2 = {
      kind = "source-bp", path = "/tmp/a.ts",
      bp = { id = 2, source_path = "/tmp/a.ts", line = 20, enabled = true },
    }
    local ex_row = {
      kind = "ex-filter",
      filter = { filter_id = "uncaught", label = "Uncaught", enabled = false },
    }

    local before = dap_stub.count("setBreakpoints")
    view.dispatch("toggle-enabled", { row = row1 })
    view.dispatch("toggle-enabled", { row = ex_row })
    view.dispatch("toggle-enabled", { row = row2 })

    assert.equals(before + 1, dap_stub.count("setBreakpoints"))
    assert.equals(0, dap_stub.count("set_exception_breakpoints"))

    assert.is_true(dap_stub.respond_pending("setBreakpoints", {}))
    assert.equals(1, dap_stub.count("set_exception_breakpoints"))
    assert.equals(before + 1, dap_stub.count("setBreakpoints"))

    assert.is_true(dap_stub.respond_pending("set_exception_breakpoints", {}, "adapter rejected"))
    assert.equals(before + 2, dap_stub.count("setBreakpoints"))
  end)
end)
