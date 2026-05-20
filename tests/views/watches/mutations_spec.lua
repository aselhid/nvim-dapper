-- Section 10 tests for nvim-dapper.views.watches list-mutation actions.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_watches = require("tests.helpers.reload_watches")

local function fresh()
  H.reset(); H.setup(); reload_watches.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(function() require("nvim-dapper.extmark_pool")._reset() end)
  return panel
end

local function tmp_path() return vim.fn.tempname() .. "-watches.json" end

local function read_persisted(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  return vim.json.decode(s)
end

local function write_watches(path, list)
  local f = assert(io.open(path, "w"))
  f:write(vim.json.encode({ version = 1, watches = list }))
  f:close()
end

describe("watches-view list-mutation actions", function()
  local panel, view, persist_path
  local saved_ui_input

  before_each(function()
    saved_ui_input = vim.ui.input
  end)

  after_each(function()
    vim.ui.input = saved_ui_input  -- luacheck: ignore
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

  it("10.5 add-watch with non-empty submit appends, persists, evaluates if paused", function()
    panel = fresh()
    persist_path = tmp_path()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    -- Stub vim.ui.input to feed an expression.
    vim.ui.input = function(_opts, cb) cb("x + 1") end  -- luacheck: ignore
    view.dispatch("add-watch", {})

    -- In-memory list updated.
    local fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({ "x + 1" }, fetch._watches())
    -- On-disk file rewritten.
    local persisted = read_persisted(persist_path)
    assert.same({ "x + 1" }, persisted.watches)
    -- Exactly one evaluate issued for the new watch (paused at frame 42).
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    assert.equals(1, dap_stub.count("evaluate"))
    local last = dap_stub.calls()[1]
    assert.equals("x + 1", last.args.expression)
    assert.equals(42, last.args.frameId)
    assert.equals("watch", last.args.context)
  end)

  it("10.6 add-watch with empty submit is a no-op (list and file unchanged, no DAP)", function()
    panel = fresh()
    persist_path = tmp_path()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    vim.ui.input = function(_opts, cb) cb("") end  -- luacheck: ignore
    view.dispatch("add-watch", {})
    local fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({}, fetch._watches())
    assert.is_nil(read_persisted(persist_path))
    assert.equals(0, dap_stub.count("evaluate"))
  end)

  it("10.6 add-watch with cancel is a no-op", function()
    panel = fresh()
    persist_path = tmp_path()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    vim.ui.input = function(_opts, cb) cb(nil) end  -- luacheck: ignore
    view.dispatch("add-watch", {})
    local fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({}, fetch._watches())
    assert.is_nil(read_persisted(persist_path))
    assert.equals(0, dap_stub.count("evaluate"))
  end)

  it("10.7 remove-watch removes and persists with zero DAP requests", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a", "b", "c" })
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    -- Drain the three mount-time evaluates so we can compare.
    vim.wait(100, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", { result = "1", type = "number", variablesReference = 0 })
    vim.wait(100, function() return dap_stub.count("evaluate") >= 2 end)
    dap_stub.respond_pending("evaluate", { result = "2", type = "number", variablesReference = 0 })
    vim.wait(100, function() return dap_stub.count("evaluate") >= 3 end)
    dap_stub.respond_pending("evaluate", { result = "3", type = "number", variablesReference = 0 })
    local before = dap_stub.count("evaluate")

    view.dispatch("remove-watch", { index = 2 })  -- removes "b"
    local fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({ "a", "c" }, fetch._watches())
    local persisted = read_persisted(persist_path)
    assert.same({ "a", "c" }, persisted.watches)
    assert.equals(before, dap_stub.count("evaluate"))
  end)

  it("10.8 edit-watch-expression replaces, persists, discards prior child-tree, issues one evaluate", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "old_expr" })
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    vim.wait(100, function() return dap_stub.count("evaluate") >= 1 end)
    -- Respond with an expandable value so we have a child tree state to discard.
    dap_stub.respond_pending("evaluate", { result = "Obj{}", type = "object", variablesReference = 7 })
    view.dispatch("expand", {}, { variablesReference = 7 })
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    dap_stub.respond_pending("variables", { variables = { { name = "k", value = "1", type = "number", variablesReference = 0 } } })
    -- Now edit the watch expression.
    vim.ui.input = function(_opts, cb) cb("new_expr") end  -- luacheck: ignore
    local before = dap_stub.count("evaluate")
    view.dispatch("edit-watch-expression", { index = 1 })
    local fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({ "new_expr" }, fetch._watches())
    -- Child tree discarded.
    assert.same({}, fetch.snapshot().variables_by_ref)
    -- Persisted.
    assert.same({ "new_expr" }, read_persisted(persist_path).watches)
    -- One new evaluate issued for the new expression (after _set_watches the
    -- evaluate fires on the next schedule tick).
    vim.wait(50, function() return dap_stub.count("evaluate") >= before + 1 end)
    assert.equals(before + 1, dap_stub.count("evaluate"))
    local calls = dap_stub.calls()
    assert.equals("new_expr", calls[#calls].args.expression)
  end)

  it("10.9 no action invokes vim.ui.select; only add/edit invoke vim.ui.input", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a" })
    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    -- Stub vim.ui.select to record any call.
    local select_calls = 0
    local saved_select = vim.ui.select
    vim.ui.select = function(_, _, _) select_calls = select_calls + 1 end  -- luacheck: ignore
    -- Stub input to count calls and accept any expression.
    local input_calls = 0
    vim.ui.input = function(_opts, cb)  -- luacheck: ignore
      input_calls = input_calls + 1
      cb("expr-from-input")
    end

    view.dispatch("add-watch", {})
    view.dispatch("remove-watch", { index = 1 })
    -- Re-add to have something to edit.
    view.dispatch("add-watch", {})
    view.dispatch("edit-watch-expression", { index = 1 })

    vim.ui.select = saved_select  -- luacheck: ignore
    assert.equals(0, select_calls, "vim.ui.select must not be invoked for any list-mutation action")
    assert.equals(3, input_calls, "expected 3 vim.ui.input calls: 2 add-watch + 1 edit-watch-expression")
  end)
end)
