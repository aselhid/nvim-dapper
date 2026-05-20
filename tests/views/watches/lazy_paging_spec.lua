-- Section 7 tests for nvim-dapper.views.watches paging + lazy-presentation.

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

---Drive: setup, mount, stopped, respond to evaluate(s) with the given bodies.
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

describe("watches-view paging + lazy", function()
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

  it("7.3 first page of 100 of 500 children renders 100 rows + Load more row", function()
    persist_path = tmp_path()
    panel, view = setup_paused(persist_path, { "arr" }, {
      { result = "Array(500)", type = "array", variablesReference = 5, indexedVariables = 500 },
    })
    -- Expand the watch row.
    view.dispatch("expand", {}, { variablesReference = 5, indexedVariables = 500 })
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    local children = {}
    for i = 1, 100 do
      children[#children + 1] = { name = "[" .. (i - 1) .. "]", value = tostring(i), type = "number", variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = children })
    -- After the response, the buffer should have the watch row, 100 child
    -- rows, and a "Load more (400 remaining)" row.
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(102, #lines)  -- 1 watch + 100 children + 1 load-more
    assert.is_truthy(lines[102]:find("Load more (400 remaining)", 1, true))
    -- No additional variables request was issued.
    assert.equals(1, dap_stub.count("variables"))
  end)

  it("7.4 load-more issues exactly one paged variables request", function()
    persist_path = tmp_path()
    panel, view = setup_paused(persist_path, { "arr" }, {
      { result = "Array(500)", type = "array", variablesReference = 5, indexedVariables = 500 },
    })
    view.dispatch("expand", {}, { variablesReference = 5, indexedVariables = 500 })
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    local first_page = {}
    for i = 1, 100 do
      first_page[#first_page + 1] = { name = "[" .. (i - 1) .. "]", value = tostring(i), type = "number", variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = first_page })

    -- load-more on the row.
    view.dispatch("load-more", {}, { variablesReference = 5 })
    vim.wait(50, function() return dap_stub.count("variables") >= 2 end)
    assert.equals(2, dap_stub.count("variables"))
    local calls = dap_stub.calls()
    local last = calls[#calls]
    assert.equals(5, last.args.variablesReference)
    assert.equals(100, last.args.start)
    assert.equals(100, last.args.count)
  end)

  it("7.5 final page removes the load-more row", function()
    persist_path = tmp_path()
    panel, view = setup_paused(persist_path, { "arr" }, {
      { result = "Array(150)", type = "array", variablesReference = 5, indexedVariables = 150 },
    })
    view.dispatch("expand", {}, { variablesReference = 5, indexedVariables = 150 })
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    local first_page = {}
    for i = 1, 100 do
      first_page[#first_page + 1] = { name = "[" .. (i - 1) .. "]", value = tostring(i), type = "number", variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = first_page })
    view.dispatch("load-more", {}, { variablesReference = 5 })
    vim.wait(50, function() return dap_stub.count("variables") >= 2 end)
    local last_page = {}
    for i = 1, 50 do
      last_page[#last_page + 1] = { name = "[" .. (99 + i) .. "]", value = tostring(100 + i), type = "number", variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = last_page })

    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    -- 1 watch + 150 children. No load-more row.
    assert.equals(151, #lines)
    for _, line in ipairs(lines) do
      assert.is_nil(line:find("Load more", 1, true))
    end
  end)

  it("7.6 lazy child variable not evaluated until expand", function()
    persist_path = tmp_path()
    panel, view = setup_paused(persist_path, { "obj" }, {
      { result = "{...}", type = "object", variablesReference = 5 },
    })
    view.dispatch("expand", {}, { variablesReference = 5 })
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    dap_stub.respond_pending("variables", { variables = {
      { name = "lazy_field", value = "", type = "object", variablesReference = 9,
        presentationHint = { lazy = true } },
      { name = "regular", value = "1", type = "number", variablesReference = 0 },
    } })

    -- After expansion, exactly one variables request was issued (for ref 5).
    -- The lazy child (ref 9) was NOT auto-fetched.
    assert.equals(1, dap_stub.count("variables"))
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local has_lazy_affordance = false
    for _, line in ipairs(lines) do
      if line:find("(lazy — expand to evaluate)", 1, true) then has_lazy_affordance = true end
    end
    assert.is_true(has_lazy_affordance, "lazy affordance row should be rendered")

    -- Expanding the lazy row issues exactly one variables request for ref 9.
    view.dispatch("expand", {}, { variablesReference = 9, presentationHint = { lazy = true } })
    vim.wait(50, function() return dap_stub.count("variables") >= 2 end)
    assert.equals(2, dap_stub.count("variables"))
    local var_calls = {}
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then var_calls[#var_calls + 1] = c end
    end
    assert.equals(9, var_calls[2].args.variablesReference)
  end)
end)
