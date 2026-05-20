-- Section 13 end-to-end integration spec for nvim-dapper.views.watches.
--
-- Drives the full lifecycle and asserts cumulative `evaluate` / `variables`
-- request counts at every milestone — the §3.4 enforcement test for this
-- view (the watches-view analogue of variables-view's `integration_spec`).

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

local function drain_pending(command, body, baseline)
  baseline = baseline or 0
  vim.wait(120, function() return dap_stub.count(command) >= baseline + 1 end)
  return dap_stub.respond_pending(command, body)
end

describe("watches-view §3.4 integration (full lifecycle)", function()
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

  it("13.1 setup → stopped → expand → page → frame_changed → add → edit → remove → continued → terminated", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a", "b", "c" })

    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    local count = function(cmd) return dap_stub.count(cmd) end

    -- Milestone 0: no DAP requests before stopped.
    assert.equals(0, count("evaluate"))
    assert.equals(0, count("variables"))

    -- Milestone 1: stopped → 3 evaluates, drained serially.
    H.stop_at("s1", 1, 42)
    -- Respond to each evaluate as it lands.
    drain_pending("evaluate", { result = "1", type = "number", variablesReference = 0 }, 0)
    drain_pending("evaluate", { result = "Obj{}", type = "object", variablesReference = 7,
                                indexedVariables = 500 }, 1)
    drain_pending("evaluate", { result = '"hi"', type = "string", variablesReference = 0 }, 2)
    assert.equals(3, count("evaluate"))
    assert.equals(0, count("variables"))

    -- Milestone 2: expand watch "b" (ref 7) → 1 variables request, page 100 of 500.
    view.dispatch("expand", {}, { variablesReference = 7, indexedVariables = 500 })
    local first_page = {}
    for i = 1, 100 do
      first_page[#first_page + 1] = { name = "[" .. (i - 1) .. "]", value = tostring(i),
                                      type = "number", variablesReference = 0 }
    end
    drain_pending("variables", { variables = first_page }, 0)
    assert.equals(1, count("variables"))
    -- Load-more present in buffer.
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local has_load_more = false
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      if line:find("Load more", 1, true) then has_load_more = true end
    end
    assert.is_true(has_load_more)

    -- Milestone 3: load-more → 1 additional paged variables request.
    view.dispatch("load-more", {}, { variablesReference = 7 })
    local more = {}
    for i = 1, 100 do
      more[#more + 1] = { name = "[" .. (99 + i) .. "]", value = tostring(100 + i),
                          type = "number", variablesReference = 0 }
    end
    drain_pending("variables", { variables = more }, 1)
    assert.equals(2, count("variables"))

    -- Milestone 4: frame_changed → child-tree discarded, 3 fresh evaluates.
    H.move_frame("s1", 99)
    drain_pending("evaluate", { result = "10", type = "number", variablesReference = 0 }, 3)
    drain_pending("evaluate", { result = "Obj{}", type = "object", variablesReference = 11 }, 4)
    drain_pending("evaluate", { result = '"new"', type = "string", variablesReference = 0 }, 5)
    assert.equals(6, count("evaluate"))
    -- Variables count unchanged — child tree was discarded, not refetched.
    assert.equals(2, count("variables"))

    -- Milestone 5: add-watch → 1 additional evaluate for the new expression.
    vim.ui.input = function(_, cb) cb("d") end  -- luacheck: ignore
    view.dispatch("add-watch", {})
    drain_pending("evaluate", { result = "42", type = "number", variablesReference = 0 }, 6)
    assert.equals(7, count("evaluate"))
    local fetch = require("nvim-dapper.views.watches.fetch")
    assert.same({ "a", "b", "c", "d" }, fetch._watches())

    -- Milestone 6: edit-watch-expression → 1 additional evaluate (new expr).
    vim.ui.input = function(_, cb) cb("new_b") end  -- luacheck: ignore
    view.dispatch("edit-watch-expression", { index = 2 })
    drain_pending("evaluate", { result = "?", type = "string", variablesReference = 0 }, 7)
    assert.equals(8, count("evaluate"))
    assert.same({ "a", "new_b", "c", "d" }, fetch._watches())

    -- Milestone 7: remove-watch → no DAP request.
    view.dispatch("remove-watch", { index = 3 })  -- removes "c"
    vim.wait(20)
    assert.equals(8, count("evaluate"))
    assert.same({ "a", "new_b", "d" }, fetch._watches())

    -- Milestone 8: continued → no DAP request, values greyed.
    H.continue("s1", 1)
    vim.wait(20)
    assert.equals(8, count("evaluate"))
    assert.is_true(fetch.snapshot().greyed)

    -- Milestone 9: session_terminated (clear_on_terminate=false by default) →
    -- no DAP request, values remain greyed (last-known result preserved).
    H.terminate("s1")
    H.flush_timers()
    assert.equals(8, count("evaluate"))
    assert.is_true(fetch.snapshot().greyed)
  end)
end)
