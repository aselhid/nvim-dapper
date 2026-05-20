-- Section 12 tests for nvim-dapper.views.watches config validation + _reset.

local H = require("tests.session.mock_adapter")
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

describe("watches-view config + reset", function()
  local panel, view, persist_path

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(H.teardown)
    if persist_path then
      pcall(os.remove, persist_path)
      pcall(os.remove, persist_path .. ".tmp")
    end
    persist_path = nil
  end)

  it("12.3 defaults are eager_window=32, page_size=100, lookahead=16, debounce_ms=16, clear_on_terminate=false", function()
    panel = fresh()
    persist_path = tmp_path()
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    local cfg = view.config()
    assert.equals(32, cfg.eager_window)
    assert.equals(100, cfg.page_size)
    assert.equals(16, cfg.lookahead)
    assert.equals(16, cfg.debounce_ms)
    assert.equals(false, cfg.clear_on_terminate)
  end)

  it("12.4 invalid eager_window=0 is rejected with a clear error", function()
    panel = fresh()
    persist_path = tmp_path()
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    local ok, err = pcall(view.setup, { eager_window = 0 })
    assert.is_false(ok)
    assert.is_truthy(err:find("eager_window"))
  end)

  it("12.5 unknown option key is rejected", function()
    panel = fresh()
    persist_path = tmp_path()
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    local ok, err = pcall(view.setup, { frobnicate = true })
    assert.is_false(ok)
    assert.is_truthy(err:find("frobnicate"))
  end)

  it("12.6 repeated setup does not double-register and does not re-read the file", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a" })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})

    -- Mutate via add-watch (in-memory + persisted).
    vim.ui.input = function(_, cb) cb("b") end  -- luacheck: ignore
    view.dispatch("add-watch", {})
    local fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({ "a", "b" }, fetch._watches())

    -- Reset the disk file to simulate "external write" — repeated setup
    -- must NOT re-read it.
    write_watches(persist_path, { "z" })
    view.setup({ eager_window = 16 })

    -- In-memory list unchanged.
    assert.same({ "a", "b" }, fetch._watches())
    -- Config updated.
    assert.equals(16, view.config().eager_window)
    -- Still registered exactly once.
    local count = 0
    for _, id in ipairs(panel.list_views()) do
      if id == "watches" then count = count + 1 end
    end
    assert.equals(1, count)
  end)

  it("12.7 _reset() preserves the on-disk file; the next setup re-reads it", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "persisted_a", "persisted_b" })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    local fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({ "persisted_a", "persisted_b" }, fetch._watches())

    view._reset()
    -- File still present.
    local persisted = read_persisted(persist_path)
    assert.same({ "persisted_a", "persisted_b" }, persisted.watches)

    -- Panel must also be reset before re-setup (the canonical cycle).
    panel._reset()
    panel.setup({})
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({ "persisted_a", "persisted_b" }, fetch._watches())
  end)

  it("12.8 setup after view-only _reset raises the panel's duplicate-id error", function()
    panel = fresh()
    persist_path = tmp_path()
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    view._reset()
    -- panel NOT reset → re-register triggers duplicate-id.
    local ok, err = pcall(view.setup, {})
    assert.is_false(ok)
    assert.is_truthy(err:lower():find("watches") or err:lower():find("duplicate") or err:lower():find("already"))
  end)
end)
