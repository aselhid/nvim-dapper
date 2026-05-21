-- Section 8.4-8.7 tests: configuration for nvim-dapper.views.output.

local reload_output = require("tests.helpers.reload_output")

local function fresh()
  reload_output.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  return panel
end

describe("output-view configuration", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
  end)

  -- 8.4: valid opts accepted
  it("8.4 setup({ max_lines = 50 }) sets max_lines = 50", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({ max_lines = 50 })
    assert.equals(50, view.config().max_lines)
  end)

  it("8.4 setup({ clear_on_terminate = true }) sets clear_on_terminate = true", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({ clear_on_terminate = true })
    assert.equals(true, view.config().clear_on_terminate)
  end)

  it("8.4 setup({}) applies all defaults", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    local cfg = view.config()
    assert.equals(1000,  cfg.max_lines)
    assert.equals(false, cfg.clear_on_terminate)
    assert.equals(16,    cfg.debounce_ms)
    assert.equals(true,  cfg.show_categories.stdout)
    assert.equals(true,  cfg.show_categories.stderr)
    assert.equals(true,  cfg.show_categories.console)
    assert.equals(false, cfg.show_categories.telemetry)
  end)

  -- 8.5: unknown key raises error
  it("8.5 setup({ unknown_key = true }) raises error naming the key", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    local ok, err = pcall(function() view.setup({ unknown_key = true }) end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("unknown_key"), "error should mention 'unknown_key'")
  end)

  -- 8.6: invalid max_lines raises error
  it("8.6 setup({ max_lines = 0 }) raises error", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    local ok, err = pcall(function() view.setup({ max_lines = 0 }) end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("max_lines"), "error should mention 'max_lines'")
  end)

  it("8.6 setup({ debounce_ms = -1 }) raises error", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    local ok, err = pcall(function() view.setup({ debounce_ms = -1 }) end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("debounce_ms"), "error should mention 'debounce_ms'")
  end)

  -- 8.5: unknown show_categories sub-key raises error
  it("8.5 setup with unknown show_categories sub-key raises error naming the key", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    local ok, err = pcall(function() view.setup({ show_categories = { sdtout = true } }) end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("sdtout"), "error should mention the unknown key 'sdtout'")
  end)

  -- 8.7: setup({}) twice does NOT register a second view
  it("8.7 setup({}) twice is idempotent: panel contains 'output' exactly once", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    view.setup({})  -- second call should be a no-op for registration
    local ids = panel.list_views()
    local n = 0
    for _, id in ipairs(ids) do if id == "output" then n = n + 1 end end
    assert.equals(1, n)
  end)

  -- config() returns deep copy
  it("config() returns a deep copy: mutations do not affect internal config", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    local cfg = view.config()
    cfg.max_lines = 999999
    assert.equals(1000, view.config().max_lines)
  end)
end)
