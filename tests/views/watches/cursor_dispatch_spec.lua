-- Regression tests for the keymap-driven dispatch path in the watches
-- view. Mirrors tests/views/variables/cursor_dispatch_spec.lua — the
-- same node-resolver-missing bug existed here.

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

local function write_watches(path, list)
  local f = assert(io.open(path, "w"))
  f:write(vim.json.encode({ version = 1, watches = list }))
  f:close()
end

local function read_persisted(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return vim.json.decode(s)
end

local function setup_paused(persist_path, watches, evaluate_bodies)
  local panel = fresh()
  write_watches(persist_path, watches)
  H.start_session("s1"); H.init_session("s1")
  dap_stub.install({ active = true })
  local view = require("nvim-dapper.views.watches")
  view._set_persist_path(persist_path)
  view.setup({})
  panel.open("watches")
  H.stop_at("s1", 1, 42)
  for i = 1, #watches do
    vim.wait(100, function() return dap_stub.count("evaluate") >= i end)
    dap_stub.respond_pending("evaluate", evaluate_bodies[i])
  end
  return panel, view
end

local function buf_lines(panel)
  local buf = vim.api.nvim_win_get_buf(panel.get_win())
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function find_row(panel, needle)
  for i, line in ipairs(buf_lines(panel)) do
    if line:find(needle, 1, true) then return i end
  end
  return nil
end

describe("watches-view cursor-driven dispatch", function()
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

  it("dispatch('expand') with no explicit node fetches children for the cursor row", function()
    persist_path = tmp_path()
    panel, view = setup_paused(persist_path, { "myobj" }, {
      { result = "<object>", type = "object", variablesReference = 300 },
    })

    local row = find_row(panel, "myobj")
    assert.is_truthy(row)
    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { row, 0 })

    local before = dap_stub.count("variables")
    view.dispatch("expand", { win = win })

    -- The cursor-resolved watch row carries variablesReference = 300, so
    -- expand must enqueue exactly one variables request for that ref.
    vim.wait(50, function() return dap_stub.count("variables") > before end)
    assert.equals(before + 1, dap_stub.count("variables"))
    local last
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then last = c.args end
    end
    assert.equals(300, last.variablesReference)
  end)

  it("dispatch('remove-watch') with only ctx.win removes the cursor watch row", function()
    persist_path = tmp_path()
    panel, view = setup_paused(persist_path, { "a", "b", "c" }, {
      { result = "1", type = "number", variablesReference = 0 },
      { result = "2", type = "number", variablesReference = 0 },
      { result = "3", type = "number", variablesReference = 0 },
    })
    local fetch = require("nvim-dapper.views.watches.fetch")

    local row = find_row(panel, "b")
    assert.is_truthy(row)
    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    local before = dap_stub.count("evaluate")

    view.dispatch("remove-watch", { win = win })

    assert.same({ "a", "c" }, fetch._watches())
    assert.same({ "a", "c" }, read_persisted(persist_path).watches)
    assert.equals(before, dap_stub.count("evaluate"))
  end)

  it("dispatch('remove-watch') with only ctx.win removes a loading watch row", function()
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
    local fetch = require("nvim-dapper.views.watches.fetch")

    local row = find_row(panel, "b = loading")
    assert.is_truthy(row)
    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    local before_evaluate = dap_stub.count("evaluate")
    local before_variables = dap_stub.count("variables")

    view.dispatch("remove-watch", { win = win })

    assert.same({ "a", "c" }, fetch._watches())
    assert.same({ "a", "c" }, read_persisted(persist_path).watches)
    assert.equals(before_evaluate, dap_stub.count("evaluate"))
    assert.equals(before_variables, dap_stub.count("variables"))
  end)

  it("dispatch('remove-watch') with only ctx.win no-ops on an expanded child row", function()
    persist_path = tmp_path()
    panel, view = setup_paused(persist_path, { "obj" }, {
      { result = "<object>", type = "object", variablesReference = 300 },
    })
    local persist = require("nvim-dapper.views.watches.persist")
    local fetch = require("nvim-dapper.views.watches.fetch")

    local watch_row = find_row(panel, "obj")
    assert.is_truthy(watch_row)
    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { watch_row, 0 })
    view.dispatch("expand", { win = win })
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    dap_stub.respond_pending("variables", {
      variables = {
        { name = "child", value = "1", type = "number", variablesReference = 0 },
      },
    })

    local child_row = find_row(panel, "child")
    assert.is_truthy(child_row)
    vim.api.nvim_win_set_cursor(win, { child_row, 0 })
    local before_evaluate = dap_stub.count("evaluate")
    local before_variables = dap_stub.count("variables")
    local writes = 0
    local real_write = persist.write
    persist.write = function(...)
      writes = writes + 1
      return real_write(...)
    end

    local ok, err = pcall(function()
      view.dispatch("remove-watch", { win = win })
    end)
    persist.write = real_write
    if not ok then error(err) end
    assert.same({ "obj" }, fetch._watches())
    assert.same({ "obj" }, read_persisted(persist_path).watches)
    assert.equals(0, writes)
    assert.equals(before_evaluate, dap_stub.count("evaluate"))
    assert.equals(before_variables, dap_stub.count("variables"))
  end)
end)
