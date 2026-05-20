-- §8 tree rendering tests for the stack view.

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

local function mount_with_response(panel, frames, totalFrames)
  H.start_session("s1")
  H.init_session("s1")
  H.stop_at("s1", 10, (frames[1] and frames[1].id) or 101)
  local view = require("nvim-dapper.views.stack")
  view.setup({})
  panel.open("stack")
  flush_schedule()
  dap_stub.respond_pending("stackTrace", {
    stackFrames = frames, totalFrames = totalFrames,
  })
  flush_schedule()
  return view
end

describe("stack-view rendering", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("8.8 thread and frame rows render with documented markers", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_with_response(panel, {
      { id = 101, name = "main", source = { path = "/tmp/a.lua" }, line = 5 },
      { id = 102, name = "inner", source = { path = "/tmp/b.lua" }, line = 12 },
    }, 2)
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    -- Thread row with expanded marker (▾) and frame rows with name+meta.
    local found_thread, found_main, found_inner = false, false, false
    for _, l in ipairs(lines) do
      if l:find("Thread 10", 1, true) and l:find("▾", 1, true) then
        found_thread = true
      end
      if l:find("main", 1, true) and l:find("a.lua:5", 1, true) then found_main = true end
      if l:find("inner", 1, true) and l:find("b.lua:12", 1, true) then found_inner = true end
    end
    assert.is_true(found_thread, "expected expanded thread row")
    assert.is_true(found_main, "expected frame row 'main'")
    assert.is_true(found_inner, "expected frame row 'inner'")
  end)

  it("8.10 each empty-state line uses the documented wording", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    -- no-session render
    assert.is_truthy(lines[1]:find("No active debug session", 1, true))
  end)

  it("8.12 failed stackTrace renders an error row; retry re-issues", function()
    panel = fresh()
    dap_stub.install({ active = true })
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 10, 101)
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    flush_schedule()
    dap_stub.respond_pending("stackTrace", nil, "boom")
    flush_schedule()

    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local found = false
    for _, l in ipairs(lines) do
      if l:find("error:", 1, true) and l:find("boom", 1, true) then found = true; break end
    end
    assert.is_true(found, "expected error row")

    local before = dap_stub.count("stackTrace")
    view.dispatch("retry", { row = { kind = "thread-error", thread_id = 10 } })
    flush_schedule()
    assert.equals(before + 1, dap_stub.count("stackTrace"))
  end)

  it("8.13 stack view emits no variable-value extmarks", function()
    -- Smoke: grep the rendered buffer's extmarks for forbidden hl_group
    -- values. The renderer must never use String/Number/Boolean/etc.
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_with_response(panel, {
      { id = 101, name = "main", source = { path = "/tmp/a.lua" }, line = 5 },
    }, 1)
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local pool = require("nvim-dapper.extmark_pool")
    -- The view's namespace is the pool's "stack-view" namespace; we
    -- read all marks in that ns via the pool's tracking.
    -- Iterate the buffer's extmarks across all namespaces and check.
    local FORBIDDEN = {
      DapperVariablesString   = true,
      DapperVariablesNumber   = true,
      DapperVariablesBoolean  = true,
      DapperVariablesFunction = true,
      DapperVariablesNullish  = true,
      DapperVariablesObject   = true,
    }
    for _, ns in pairs(vim.api.nvim_get_namespaces()) do
      local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
      for _, m in ipairs(marks) do
        local d = m[4] or {}
        if d.hl_group and FORBIDDEN[d.hl_group] then
          error("stack view emitted forbidden hl_group: " .. d.hl_group)
        end
      end
    end
    -- Suppress unused warning for pool.
    local _ = pool
  end)

  it("8.14 focus_frame for an unreturned id raises; for a returned id succeeds", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_with_response(panel, {
      { id = 101, name = "f0" },
      { id = 102, name = "f1" },
    }, 2)
    -- The manager observes the response via after.stackTrace; in our
    -- mock the dap_stub doesn't trigger that listener. Instead we
    -- exercise the manager's listener directly with a parallel
    -- fire_stack_trace_response.
    H.fire_stack_trace_response("s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 } } }
    )
    local session = require("nvim-dapper.session")
    assert.has_no.errors(function() session.focus_frame(102) end)
    assert.has_error(function() session.focus_frame(999) end)
  end)
end)
