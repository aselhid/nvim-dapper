-- Section 13 end-to-end / §3.4 enforcement integration test for the
-- variables view. Drives a full lifecycle through the mock adapter and
-- the dap_stub and asserts the request count at every milestone.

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

local function buf_lines(panel)
  local buf = vim.api.nvim_win_get_buf(panel.get_win())
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

describe("variables-view end-to-end & §3.4 enforcement (§13)", function()
  local panel, view
  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("13.1 full lifecycle issues only the requests §3.4 permits", function()
    panel = fresh()
    H.start_session("s1")
    H.init_session("s1")
    H.stop_at("s1", 1, 42)
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.variables")
    view.setup({ eager_window = 100, page_size = 100 })
    panel.open("variables")
    vim.wait(50, function() return dap_stub.count("scopes") > 0 end)

    -- ── stopped: 2 normal scopes + 1 expensive ─────────────────────────
    -- §6.4: expensive scope must not auto-fetch its variables.
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals",  variablesReference = 100, expensive = false },
      { name = "Args",    variablesReference = 200, expensive = false },
      { name = "Globals", variablesReference = 300, expensive = true,
        indexedVariables = 1000 },
    } })
    -- Two non-expensive scopes → two queued variables requests (serial).
    assert.equals(1, dap_stub.count("variables"))
    -- Locals: leaf + object (with children) + lazy.
    dap_stub.respond_pending("variables", { variables = {
      { name = "x", value = "1", type = "number", variablesReference = 0 },
      { name = "obj", value = "table", type = "object", variablesReference = 500 },
      { name = "deferred", presentationHint = { lazy = true },
        variablesReference = 600 },
    } })
    -- Args drains next:
    assert.equals(2, dap_stub.count("variables"))
    dap_stub.respond_pending("variables", { variables = {
      { name = "argv", value = "table", type = "object", variablesReference = 0 },
    } })
    -- No further auto-fetch (lazy & expensive scope stay collapsed).
    assert.equals(2, dap_stub.count("variables"))

    -- ── expand the object → one variables request, paged 500 items ────
    view.dispatch("expand", { win = panel.get_win() },
      { variablesReference = 500, indexedVariables = 500 })
    assert.equals(3, dap_stub.count("variables"))
    local first_page = {}
    for i = 1, 100 do
      first_page[i] = { name = "[" .. (i - 1) .. "]", value = tostring(i - 1),
        type = "number", variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = first_page })
    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("Load more %(400 remaining%)"))

    -- ── page through the array (load-more once) ────────────────────────
    view.dispatch("load-more", {}, { variablesReference = 500, total = 500 })
    assert.equals(4, dap_stub.count("variables"))
    local second_page = {}
    for i = 1, 100 do
      second_page[i] = { name = "[" .. (99 + i) .. "]", value = tostring(99 + i),
        type = "number", variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = second_page })
    joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("Load more %(300 remaining%)"))

    -- ── frame_changed → fresh scopes, discard tree ─────────────────────
    H.move_frame("s1", 99)
    vim.wait(50, function() return dap_stub.count("scopes") > 1 end)
    assert.equals(2, dap_stub.count("scopes"))
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 110, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "y", value = "2", type = "number", variablesReference = 0 },
    } })

    -- ── continued → no requests, tree greyed ───────────────────────────
    local before_total = dap_stub.count("scopes") + dap_stub.count("variables")
    H.continue("s1", 1)
    assert.equals(before_total, dap_stub.count("scopes") + dap_stub.count("variables"))

    -- ── terminated → no-session render ─────────────────────────────────
    H.terminate("s1")
    H.exit("s1", 0)
    H.disconnect("s1")
    H.flush_timers()
    local conventions = require("nvim-dapper.views.variables.conventions")
    local lines = buf_lines(panel)
    assert.equals(conventions.empty_states["no-session"], lines[1])
  end)
end)
