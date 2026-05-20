-- Section 5 tests for nvim-dapper.views.watches session-event handler.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_watches = require("tests.helpers.reload_watches")

local function fresh()
  H.reset()
  H.setup()
  reload_watches.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

local function tmp_path() return vim.fn.tempname() .. "-watches.json" end

local function write_watches(path, list)
  local f = assert(io.open(path, "w"))
  f:write(vim.json.encode({ version = 1, watches = list }))
  f:close()
end

---Drain the next N evaluates: wait for each to land then respond.
---Each response (with the given body) advances the serial queue. `baseline`
---is the cumulative count of `evaluate` requests already issued before the
---batch of interest started.
local function drain_evaluates(n, body_fn, baseline)
  baseline = baseline or 0
  for k = 1, n do
    vim.wait(150, function() return dap_stub.count("evaluate") >= baseline + k end)
    if not dap_stub.respond_pending("evaluate", body_fn and body_fn(k) or
        { result = "v" .. k, type = "string", variablesReference = 0 }) then
      error(string.format(
        "no pending evaluate to respond to (k=%d, count=%d, baseline=%d)",
        k, dap_stub.count("evaluate"), baseline
      ))
    end
  end
end

describe("watches-view session-event handler", function()
  local panel, view, persist_path

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
    if persist_path then
      pcall(os.remove, persist_path)
      pcall(os.remove, persist_path .. ".tmp")
    end
    persist_path = nil
  end)

  it("5.5 stopped issues exactly one evaluate per watch with context='watch'", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a", "b", "c" })
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })

    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    H.stop_at("s1", 1, 42)
    drain_evaluates(3)

    assert.equals(3, dap_stub.count("evaluate"))
    local calls = dap_stub.calls()
    for _, c in ipairs(calls) do
      assert.equals("watch", c.args.context)
      assert.equals(42, c.args.frameId)
    end
    assert.equals("a", calls[1].args.expression)
    assert.equals("b", calls[2].args.expression)
    assert.equals("c", calls[3].args.expression)
  end)

  it("5.6 frame_changed discards prior child-tree state and re-issues N evaluates", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "x", "y" })
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })

    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    drain_evaluates(2)
    assert.equals(2, dap_stub.count("evaluate"))

    H.move_frame("s1", 99)
    drain_evaluates(2, function(k) return { result = "f99-" .. k, type = "string", variablesReference = 0 } end, 2)
    assert.equals(4, dap_stub.count("evaluate"))
    local calls = dap_stub.calls()
    assert.equals(99, calls[3].args.frameId)
    assert.equals(99, calls[4].args.frameId)
  end)

  it("5.7 continued greys all values without DAP requests", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a" })
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    drain_evaluates(1)
    local before = dap_stub.count("evaluate")

    H.continue("s1", 1)
    vim.wait(20)
    assert.equals(before, dap_stub.count("evaluate"))
    local snap = require("nvim-dapper.views.watches.fetch").snapshot()
    assert.is_true(snap.greyed)
  end)

  it("5.8 session_terminated (clear_on_terminate=true) renders em-dash without requests", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a", "b" })
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({ clear_on_terminate = true })
    panel.open("watches")
    drain_evaluates(2)
    local before = dap_stub.count("evaluate")

    H.terminate("s1")
    -- The session manager's termination dedup window uses vim.defer_fn,
    -- which the mock adapter intercepts; flush to drive the dispatch.
    H.flush_timers()
    assert.equals(before, dap_stub.count("evaluate"))
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.is_truthy(lines[1]:find("a = —", 1, true), "expected 'a = —', got: " .. tostring(lines[1]))
    assert.is_truthy(lines[2]:find("b = —", 1, true), "expected 'b = —', got: " .. tostring(lines[2]))
  end)

  it("5.7b continued with non-empty rows greys; with empty rows renders no-data", function()
    -- Bonus: covers the §5.12 (no-data) branch when the list is empty.
    panel = fresh()
    persist_path = tmp_path()
    -- Empty list
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    -- Empty list + paused → no-data state, no requests.
    assert.equals(0, dap_stub.count("evaluate"))
    H.continue("s1", 1)
    vim.wait(20)
    assert.equals(0, dap_stub.count("evaluate"))
    local snap = require("nvim-dapper.views.watches.fetch").snapshot()
    assert.equals("no-data", snap.render)
  end)

  it("5.9 unrelated event kinds are no-ops", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a" })
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    H.output("s1", "stdout", "hello\n")
    H.thread_started("s1", 2)
    vim.wait(20)
    assert.equals(0, dap_stub.count("evaluate"))
  end)

  it("5.10 stale-generation evaluate responses are dropped", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a" })
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    -- Advance the generation BEFORE responding to the gen-old evaluate.
    H.move_frame("s1", 99)
    vim.wait(50)
    -- The stale evaluate's callback is still pending. Responding to it must
    -- be a no-op for row state.
    local fetch = require("nvim-dapper.views.watches.fetch")
    local before_result = fetch.snapshot().rows[1].result
    dap_stub.respond_pending("evaluate", { result = "STALE", type = "string", variablesReference = 0 })
    local after_result = fetch.snapshot().rows[1].result
    assert.equals(before_result, after_result)
  end)
end)
