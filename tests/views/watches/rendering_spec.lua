-- Sections 8 + 9 tests: per-row loading transitions, type-aware values,
-- error rows + retry. The full lifecycle (mount → stopped → expand etc.)
-- is covered by lazy_paging_spec + session_events_spec; this file focuses
-- on render shape and per-row state transitions.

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

describe("watches-view rendering", function()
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

  it("8.3 per-row loading: first two completed rows show values; later rows still show placeholders", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a", "b", "c", "d" })
    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    H.stop_at("s1", 1, 42)

    -- Wait for first evaluate to be in flight; respond → first completes,
    -- second drains. Then respond to the second; third drains. Stop there.
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", { result = "1", type = "number", variablesReference = 0 })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 2 end)
    dap_stub.respond_pending("evaluate", { result = "2", type = "number", variablesReference = 0 })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 3 end)
    -- Now third is in flight; fourth is queued. Inspect the buffer.
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    -- Lines 1 and 2 show numeric values; lines 3 and 4 show "loading…".
    assert.is_truthy(lines[1]:find("a = 1", 1, true), "got: " .. tostring(lines[1]))
    assert.is_truthy(lines[2]:find("b = 2", 1, true), "got: " .. tostring(lines[2]))
    assert.is_truthy(lines[3]:find("loading", 1, true), "got: " .. tostring(lines[3]))
    assert.is_truthy(lines[4]:find("loading", 1, true), "got: " .. tostring(lines[4]))
  end)

  it("9.5 typed values render with the documented DapperVariables* highlight groups", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "s", "n", "b" })
    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    H.stop_at("s1", 1, 42)

    -- Drain three evaluates with distinct types.
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", { result = '"hi"', type = "string", variablesReference = 0 })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 2 end)
    dap_stub.respond_pending("evaluate", { result = "42", type = "number", variablesReference = 0 })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 3 end)
    dap_stub.respond_pending("evaluate", { result = "true", type = "boolean", variablesReference = 0 })

    -- Inspect extmarks for the type-aware highlight group on each row.
    local pool = require("nvim-dapper.extmark_pool")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local ns = pool.concern("watches-view")
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns.id, 0, -1, { details = true })
    local hl_on_row = {}
    for _, m in ipairs(marks) do
      local row = m[2] + 1
      local hl = m[4] and m[4].hl_group
      if hl and hl:find("^DapperVariables") and hl ~= "DapperVariablesName" then
        hl_on_row[row] = hl
      end
    end
    assert.equals("DapperVariablesString",  hl_on_row[1])
    assert.equals("DapperVariablesNumber",  hl_on_row[2])
    assert.equals("DapperVariablesBoolean", hl_on_row[3])
  end)

  it("9.7 failed evaluate renders error row; retry re-issues the request", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "broken" })
    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    -- Respond with an error.
    dap_stub.respond_pending("evaluate", nil, "ReferenceError: broken is not defined")

    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.is_truthy(lines[1]:find("ReferenceError", 1, true), "expected error msg, got: " .. tostring(lines[1]))

    -- Verify the error span uses DapperVariablesError.
    local pool = require("nvim-dapper.extmark_pool")
    local ns = pool.concern("watches-view")
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns.id, 0, -1, { details = true })
    local saw_error_hl = false
    for _, m in ipairs(marks) do
      if m[4] and m[4].hl_group == "DapperVariablesError" then saw_error_hl = true end
    end
    assert.is_true(saw_error_hl, "expected a DapperVariablesError highlight on the error row")

    -- retry — re-issues the evaluate for the broken watch.
    view.dispatch("retry", {}, { __watch_index = 1 })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 2 end)
    assert.equals(2, dap_stub.count("evaluate"))
    local last = dap_stub.calls()[2]
    assert.equals("broken", last.args.expression)
    assert.equals("watch", last.args.context)
  end)

  it("9.6 no DapperWatches* group is referenced anywhere in the watches source", function()
    -- Static grep over the view source. The lint enforces this in CI;
    -- this is the spec-side scenario.
    local roots = {
      "lua/nvim-dapper/views/watches/init.lua",
      "lua/nvim-dapper/views/watches/actions.lua",
      "lua/nvim-dapper/views/watches/fetch.lua",
      "lua/nvim-dapper/views/watches/persist.lua",
      "lua/nvim-dapper/views/watches/tree.lua",
    }
    for _, path in ipairs(roots) do
      local f = assert(io.open(path, "r"))
      local src = f:read("*a")
      f:close()
      for kind in src:gmatch("DapperWatches[%w_]*") do
        -- The augroup name "DapperWatchesViewport" is allowed (it is NOT a
        -- highlight group). Any other match is a real violation.
        if kind ~= "DapperWatchesViewport" then
          error(string.format("forbidden DapperWatches* reference in %s: %s", path, kind))
        end
      end
    end
    assert.is_true(true)
  end)
end)
