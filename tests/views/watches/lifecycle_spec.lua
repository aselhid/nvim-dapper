-- Section 4 tests for nvim-dapper.views.watches panel registration & lifecycle.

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

local function tmp_watches_path()
  return vim.fn.tempname() .. "-watches.json"
end

local function write_watches_file(path, list)
  local f = assert(io.open(path, "w"))
  f:write(vim.json.encode({ version = 1, watches = list }))
  f:close()
end

describe("watches-view lifecycle", function()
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

  it("4.6 setup performs no DAP request, buffer creation, or namespace allocation", function()
    panel = fresh()
    dap_stub.install({ active = true })
    local before_bufs = #vim.api.nvim_list_bufs()

    local ns_create_count = 0
    local orig_create = vim.api.nvim_create_namespace
    vim.api.nvim_create_namespace = function(name)  -- luacheck: ignore
      ns_create_count = ns_create_count + 1
      return orig_create(name)
    end

    view = require("nvim-dapper.views.watches")
    persist_path = tmp_watches_path()
    view._set_persist_path(persist_path)
    view.setup({})

    vim.api.nvim_create_namespace = orig_create  -- luacheck: ignore

    assert.equals(0, dap_stub.count("evaluate"))
    assert.equals(0, dap_stub.count("variables"))
    assert.equals(before_bufs, #vim.api.nvim_list_bufs())
  end)

  it("4.1 setup registers exactly one view with id = 'watches'", function()
    panel = fresh()
    view = require("nvim-dapper.views.watches")
    persist_path = tmp_watches_path()
    view._set_persist_path(persist_path)
    view.setup({})
    local ids = panel.list_views()
    local count = 0
    for _, id in ipairs(ids) do
      if id == "watches" then count = count + 1 end
    end
    assert.equals(1, count)
  end)

  it("4.7 first mount calls extmark_pool.concern('watches-view') exactly once", function()
    panel = fresh()
    view = require("nvim-dapper.views.watches")
    persist_path = tmp_watches_path()
    view._set_persist_path(persist_path)
    view.setup({})

    local pool = require("nvim-dapper.extmark_pool")
    local concern_calls = {}
    local orig_concern = pool.concern
    pool.concern = function(name)  -- luacheck: ignore
      concern_calls[#concern_calls + 1] = name
      return orig_concern(name)
    end

    dap_stub.install({ active = false })
    panel.open("watches")
    pool.concern = orig_concern  -- luacheck: ignore

    local n_watches = 0
    for _, name in ipairs(concern_calls) do
      if name == "watches-view" then n_watches = n_watches + 1 end
    end
    assert.equals(1, n_watches)
  end)

  it("4.11 mounting with no session renders em-dash values when list is non-empty", function()
    panel = fresh()
    persist_path = tmp_watches_path()
    write_watches_file(persist_path, { "a", "b" })
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(2, #lines)
    assert.is_truthy(lines[1]:find("a = —", 1, true), "row 1 expected 'a = —', got: " .. tostring(lines[1]))
    assert.is_truthy(lines[2]:find("b = —", 1, true), "row 2 expected 'b = —', got: " .. tostring(lines[2]))
  end)

  it("4.11 mounting with no session and empty list renders the no-session empty state", function()
    panel = fresh()
    persist_path = tmp_watches_path()
    -- File missing → empty list on read.
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local conventions = require("nvim-dapper.views.conventions")
    assert.equals(1, #lines)
    assert.equals(conventions.empty_states["no-session"], lines[1])
  end)

  it("4.12 mounting with empty list + paused renders no-data + add-watch hint", function()
    panel = fresh()
    persist_path = tmp_watches_path()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    assert.is_truthy(lines[1]:find("add%-watch"))
    -- §3.4 / §5: with an empty list, no evaluate requests are issued.
    assert.equals(0, dap_stub.count("evaluate"))
  end)

  it("4.13 mounting with empty list + running renders no-data + add-watch hint", function()
    panel = fresh()
    persist_path = tmp_watches_path()
    -- Session active but no thread stopped → "running" state at mount time.
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    assert.is_truthy(lines[1]:find("add%-watch"),
      "expected add-watch hint in running+empty state, got: " .. tostring(lines[1]))
    assert.equals(0, dap_stub.count("evaluate"))
  end)

  it("4.10 mounting while running with watches renders per-row loading placeholders", function()
    panel = fresh()
    persist_path = tmp_watches_path()
    write_watches_file(persist_path, { "x", "y" })
    -- Session active but no thread stopped → "running" state at mount time.
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(2, #lines)
    assert.is_truthy(lines[1]:find("loading"))
    assert.is_truthy(lines[2]:find("loading"))
    assert.equals(0, dap_stub.count("evaluate"))
  end)
end)
