-- Tests for the keymap-driven dispatch path (no explicit_node passed to
-- `view.dispatch`). Regression guard for the variables-view bug where
-- `expand`/`collapse` did nothing because the action surface had no
-- node_resolver wired up and the cursor row was never resolved to a node.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_variables = require("tests.helpers.reload_variables")

local function fresh()
  H.reset()
  H.setup()
  reload_variables.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

local function mount_paused_at(frame_id, view_opts)
  local panel = fresh()
  H.start_session("s1")
  H.init_session("s1")
  H.stop_at("s1", 1, frame_id)
  dap_stub.install({ active = true })
  local view = require("nvim-dapper.views.variables")
  view.setup(view_opts or {})
  panel.open("variables")
  vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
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

describe("variables-view cursor-driven dispatch", function()
  local panel, view
  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("dispatch('expand') with no explicit node fetches children for the cursor row", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "<object>", variablesReference = 200 },
    } })
    assert.equals(1, dap_stub.count("variables"))

    -- Cursor on the "obj" row. dispatch without an explicit node must
    -- resolve the node from the cursor and enqueue one variables request
    -- for ref 200.
    local row = find_row(panel, "obj")
    assert.is_truthy(row)
    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    view.dispatch("expand", { win = win })

    assert.equals(2, dap_stub.count("variables"))
    local last
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then last = c.args end
    end
    assert.equals(200, last.variablesReference)
  end)

  it("dispatch('collapse') on a non-expensive scope row collapses the scope", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "x", value = "1", variablesReference = 0 },
    } })

    -- Locals defaults to expanded → child "x" is visible.
    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("x = 1", 1, true))

    -- Cursor on the Locals row → collapse must hide "x".
    local row = find_row(panel, "Locals")
    assert.is_truthy(row)
    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    view.dispatch("collapse", { win = win })

    joined = table.concat(buf_lines(panel), "\n")
    assert.is_nil(joined:find("x = 1", 1, true))

    -- And re-expand brings it back.
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    view.dispatch("expand", { win = win })
    joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("x = 1", 1, true))
  end)

  it("dispatch('collapse') with no explicit node closes the cursor row", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "<object>", variablesReference = 200 },
    } })

    -- Expand first via an explicit-node dispatch so we have a known
    -- expanded state to collapse from.
    view.dispatch("expand", {}, { variablesReference = 200 })
    dap_stub.respond_pending("variables", { variables = {
      { name = "inner", value = "1", variablesReference = 0 },
    } })

    -- Cursor on the "obj" row; collapse via the cursor path must hide
    -- the inner row.
    local row = find_row(panel, "obj")
    assert.is_truthy(row)
    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    view.dispatch("collapse", { win = win })

    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_nil(joined:find("inner", 1, true))
  end)
end)
