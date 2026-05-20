-- §9 expansion-state preservation tests for the stack view.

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

describe("stack-view expansion preservation", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("9.3 step within a function preserves non-focused-thread expansion", function()
    panel = fresh()
    dap_stub.install({ active = true })
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 10, 101)
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    flush_schedule()
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 } }, totalFrames = 1,
    })
    flush_schedule()

    -- Non-focused thread stops; user expands it.
    H.stop_at("s1", 20, 201)
    flush_schedule()
    view.dispatch("expand", { row = { kind = "thread", thread_id = 20 } })
    flush_schedule()
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 201 } }, totalFrames = 1,
    })
    flush_schedule()

    -- Now step focused thread: another stopped on T=10. U should stay expanded.
    H.stop_at("s1", 10, 102)
    flush_schedule()
    -- Respond to focused refetch.
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 102 } }, totalFrames = 1,
    })
    flush_schedule()

    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    assert.is_true(snap.threads[20].expanded,
      "non-focused thread row expansion should persist across focused-thread stopped")
  end)

  it("9.4 thread_changed collapses old focused row, expands new focused row", function()
    panel = fresh()
    dap_stub.install({ active = true })
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 10, 101)
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    flush_schedule()
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 } }, totalFrames = 1,
    })
    flush_schedule()

    -- Drive a thread_changed by: continuing T then stopping on U.
    H.continue("s1", 10)
    H.stop_at("s1", 20, 201)
    flush_schedule()
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 201 } }, totalFrames = 1,
    })
    flush_schedule()

    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    assert.is_not_nil(snap.threads[10])
    assert.is_false(snap.threads[10].expanded, "previously focused row should collapse")
    assert.is_true(snap.threads[20].expanded, "new focused row should expand")
    assert.is_true(snap.threads[20].is_focused)
  end)
end)
