-- Section 6 tests for nvim-dapper.views.watches fetch scheduler & lazy policy.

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

describe("watches-view fetch scheduler", function()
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

  it("6.5 stopped with four watches drains evaluates serially (max one in flight)", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a", "b", "c", "d" })
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    H.stop_at("s1", 1, 42)
    -- Drive the scheduled tick.
    vim.wait(100, function() return dap_stub.count("evaluate") >= 1 end)

    local fetch = require("nvim-dapper.views.watches.fetch")
    -- After exactly one schedule tick, one evaluate is in flight; three
    -- are queued. The serial-drain rule means count("evaluate") is 1.
    assert.equals(1, dap_stub.count("evaluate"))
    local depth, inflight = fetch._queue_depth()
    assert.equals(3, depth)
    assert.is_true(inflight)

    -- Respond → next drains.
    dap_stub.respond_pending("evaluate", { result = "1", type = "number", variablesReference = 0 })
    vim.wait(100, function() return dap_stub.count("evaluate") >= 2 end)
    assert.equals(2, dap_stub.count("evaluate"))
    depth = select(1, fetch._queue_depth())
    assert.equals(2, depth)
    dap_stub.respond_pending("evaluate", { result = "2", type = "number", variablesReference = 0 })
    vim.wait(100, function() return dap_stub.count("evaluate") >= 3 end)
    dap_stub.respond_pending("evaluate", { result = "3", type = "number", variablesReference = 0 })
    vim.wait(100, function() return dap_stub.count("evaluate") >= 4 end)
    assert.equals(4, dap_stub.count("evaluate"))
    dap_stub.respond_pending("evaluate", { result = "4", type = "number", variablesReference = 0 })
    -- Queue drained.
    depth, inflight = fetch._queue_depth()
    assert.equals(0, depth)
    assert.is_false(inflight)
  end)

  it("6.6 evaluate response with variablesReference > 0 does not auto-fetch children", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "obj" })
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", { result = "Object{x:1}", type = "object", variablesReference = 5 })
    -- After the response, zero variables requests should have been issued.
    assert.equals(0, dap_stub.count("variables"))
  end)

  it("6.7 expand on the row fetches reference 5 exactly once", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "obj" })
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", { result = "{...}", type = "object", variablesReference = 5 })

    -- Now dispatch expand for the watch row.
    view.dispatch("expand", {}, { variablesReference = 5 })
    -- The expand handler enqueues a variables fetch; serial queue drains
    -- it because no other request is in flight.
    assert.equals(1, dap_stub.count("variables"))
    local calls = dap_stub.calls()
    local last = calls[#calls]
    assert.equals(5, last.args.variablesReference)
    assert.equals(0, last.args.start)
    assert.equals(100, last.args.count)  -- default page_size

    -- A second expand on the same ref is a no-op (already expanded + fetched).
    dap_stub.respond_pending("variables", { variables = { { name = "x", value = "1", type = "number", variablesReference = 0 } } })
    view.dispatch("expand", {}, { variablesReference = 5 })
    assert.equals(1, dap_stub.count("variables"))
  end)

  it("6.8 lookahead does not auto-expand watches", function()
    -- The fetch scheduler's window-of-interest scan only operates on
    -- already-rendered paging rows (Load-more affordances). A collapsed
    -- watch row with variablesReference > 0 must NOT trigger an
    -- auto-fetch when the cursor / viewport moves over it.
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "obj" })
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", { result = "{...}", type = "object", variablesReference = 7 })

    -- Move the cursor (no-op since panel buf is tiny) and verify no
    -- variables request fires.
    local fetch = require("nvim-dapper.views.watches.fetch")
    fetch.recompute_window_of_interest({ win = panel.get_win() })
    vim.wait(30)
    assert.equals(0, dap_stub.count("variables"))
  end)
end)
