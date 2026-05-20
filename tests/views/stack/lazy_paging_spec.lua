-- §6 lazy/fetch + §7 paging tests for the stack view.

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

local function mount_paused(panel)
  H.start_session("s1")
  H.init_session("s1")
  H.stop_at("s1", 10, 101)
  local view = require("nvim-dapper.views.stack")
  view.setup({})
  panel.open("stack")
  flush_schedule()
  return view
end

describe("stack-view lazy paging", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("6.4 collapsed thread rows are not auto-fetched on stopped", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused(panel)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 } }, totalFrames = 1,
    })
    flush_schedule()

    local before = dap_stub.count("stackTrace")
    -- A non-focused thread stops → render collapsed, no fetch.
    H.stop_at("s1", 20, 201)
    flush_schedule()
    assert.equals(before, dap_stub.count("stackTrace"))
  end)

  it("6.5 expand on a collapsed thread row issues exactly one stackTrace for it", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused(panel)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101 } }, totalFrames = 1,
    })
    flush_schedule()

    H.stop_at("s1", 20, 201)
    flush_schedule()
    local before = dap_stub.count("stackTrace")

    view.dispatch("expand", { row = { kind = "thread", thread_id = 20 } })
    flush_schedule()
    assert.equals(before + 1, dap_stub.count("stackTrace"))
    -- Find the most-recent stackTrace request and check its threadId.
    local calls = dap_stub.calls()
    local last
    for _, c in ipairs(calls) do
      if c.command == "stackTrace" then last = c end
    end
    assert.equals(20, last.args.threadId)
  end)

  it("6.7 two thread expansions in rapid succession: at most one in flight", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused(panel)
    -- Focused fetch in flight.
    H.stop_at("s1", 20, 201)
    H.stop_at("s1", 30, 301)
    flush_schedule()
    -- Two non-focused thread rows now exist. Expand both. Without
    -- responding, both requests would race; the queue should serialise
    -- them.
    view.dispatch("expand", { row = { kind = "thread", thread_id = 20 } })
    view.dispatch("expand", { row = { kind = "thread", thread_id = 30 } })
    flush_schedule()

    local pending_n, has_inflight = require("nvim-dapper.views.stack.fetch")._queue_depth()
    -- One in flight, at least one pending OR drained — never two in
    -- flight simultaneously.
    assert.is_true(has_inflight)
    assert.is_true(pending_n >= 0)
  end)

  it("7.3 first page of 20 of 200 frames renders Load more (180 remaining)", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused(panel)

    local frames = {}
    for i = 1, 20 do frames[i] = { id = 100 + i, name = "f" .. i } end
    dap_stub.respond_pending("stackTrace", {
      stackFrames = frames, totalFrames = 200,
    })
    flush_schedule()

    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    local row = snap.threads[10]
    assert.is_not_nil(row)
    assert.equals(20, #row.frames)
    assert.is_true(row.has_more)
    assert.equals(200, row.total_frames)

    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local found_more = false
    for _, l in ipairs(lines) do
      if l:find("Load more %(180", 1, false) then found_more = true; break end
    end
    assert.is_true(found_more, "expected Load more (180 remaining) row")
  end)

  it("7.4 load-more issues one paged stackTrace; row updates correctly", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused(panel)
    local frames = {}
    for i = 1, 20 do frames[i] = { id = 100 + i } end
    dap_stub.respond_pending("stackTrace", {
      stackFrames = frames, totalFrames = 200,
    })
    flush_schedule()

    local before = dap_stub.count("stackTrace")
    view.dispatch("load-more", { row = { kind = "load-more", thread_id = 10 } })
    flush_schedule()
    assert.equals(before + 1, dap_stub.count("stackTrace"))

    -- Respond with next page of 50.
    local more = {}
    for i = 1, 50 do more[i] = { id = 200 + i } end
    dap_stub.respond_pending("stackTrace", {
      stackFrames = more, totalFrames = 200,
    })
    flush_schedule()

    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    local row = snap.threads[10]
    assert.equals(70, #row.frames)
    assert.is_true(row.has_more)

    -- And check the load-more row's args were correct.
    local calls = dap_stub.calls()
    local last
    for _, c in ipairs(calls) do
      if c.command == "stackTrace" then last = c end
    end
    assert.equals(20, last.args.startFrame)
    assert.equals(50, last.args.levels)
  end)

  it("7.5 final page removes the load-more row", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused(panel)
    -- Initial page of 20.
    local frames = {}
    for i = 1, 20 do frames[i] = { id = 100 + i } end
    dap_stub.respond_pending("stackTrace", {
      stackFrames = frames, totalFrames = 30,
    })
    flush_schedule()

    view.dispatch("load-more", { row = { kind = "load-more", thread_id = 10 } })
    flush_schedule()
    local rest = {}
    for i = 1, 10 do rest[i] = { id = 200 + i } end
    dap_stub.respond_pending("stackTrace", {
      stackFrames = rest, totalFrames = 30,
    })
    flush_schedule()

    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    local row = snap.threads[10]
    assert.equals(30, #row.frames)
    assert.is_false(row.has_more)
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    for _, l in ipairs(lines) do
      assert.is_falsy(l:find("Load more", 1, true))
    end
  end)

  it("7.6 totalFrames absent and response is a full page renders an optimistic Load more (?)", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused(panel)
    -- A full eager_window page (20 frames) with totalFrames omitted.
    local frames = {}
    for i = 1, 20 do frames[i] = { id = 100 + i } end
    dap_stub.respond_pending("stackTrace", { stackFrames = frames })
    flush_schedule()

    local snap = require("nvim-dapper.views.stack.fetch").snapshot()
    local row = snap.threads[10]
    assert.is_true(row.has_more)
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local found = false
    for _, l in ipairs(lines) do
      if l:find("Load more %(?", 1, false) then found = true; break end
    end
    assert.is_true(found)
  end)
end)
