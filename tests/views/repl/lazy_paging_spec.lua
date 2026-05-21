-- Section 9 tests: paged child fetching for nvim-dapper.views.repl.

local H           = require("tests.session.mock_adapter")
local dap_stub    = require("tests.helpers.dap_stub")
local reload_repl = require("tests.helpers.reload_repl")

local function fresh()
  H.reset(); H.setup()
  reload_repl.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

local function setup_paused(panel, page_size)
  H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
  local view = require("nvim-dapper.views.repl")
  view.setup({})
  dap_stub.install({ active = true })
  panel.open("repl")
  local fetch = require("nvim-dapper.views.repl.fetch")
  fetch._inject({
    panel   = require("nvim-dapper.panel.main"),
    session = require("nvim-dapper.session"),
    config  = { page_size = page_size or 100, max_transcript_entries = 500,
                history_size = 100, debounce_ms = 0 },
  })
  return view, fetch
end

local function make_variables(count, base_name)
  local vars = {}
  for i = 1, count do
    vars[i] = { name = (base_name or "v") .. i, value = tostring(i), variablesReference = 0 }
  end
  return vars
end

describe("repl-view paged child fetching", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 9.3: expanded entry with 100 of 1000 fetched → load-more row at tail
  it("9.3 expanded entry: 100 of 1000 fetched renders a load-more row in DapperVariablesMeta", function()
    panel = fresh()
    view, fetch = setup_paused(panel, 100)

    fetch.submit("big_obj")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", {
      result = "BigObj", type = "object", variablesReference = 10,
      indexedVariables = 1000,
    })
    vim.wait(30, function() return false end)

    -- Expand.
    local entries = fetch._entries()
    local entry_id = entries[1].id
    fetch.expand_node(entry_id, 10, 1000)
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)

    -- Respond with 100 children; 900 remain.
    dap_stub.respond_pending("variables", { variables = make_variables(100) })
    vim.wait(30, function() return false end)

    -- Verify the entry state has has_more = true.
    local e = fetch._entries()[1]
    local meta = e.children_meta[10]
    assert.is_not_nil(meta, "children_meta for ref 10 should exist")
    assert.is_true(meta.has_more, "should have more children")
    assert.equals(100, meta.next_offset)

    -- Check rendered buffer for "Load more" text.
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local found = false
    for _, l in ipairs(lines) do
      if l:find("Load more", 1, true) then found = true; break end
    end
    assert.is_true(found, "load-more row should appear in the buffer")
  end)

  -- 9.4: load-more issues exactly one variables request with next page params
  it("9.4 load-more issues exactly one variables request with start=100, count=page_size", function()
    panel = fresh()
    view, fetch = setup_paused(panel, 100)

    fetch.submit("big_obj")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", {
      result = "BigObj", type = "object", variablesReference = 10,
      indexedVariables = 1000,
    })
    vim.wait(30, function() return false end)

    local entries = fetch._entries()
    local entry_id = entries[1].id
    fetch.expand_node(entry_id, 10, 1000)
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    dap_stub.respond_pending("variables", { variables = make_variables(100) })
    vim.wait(30, function() return false end)

    -- Now issue load-more.
    fetch.load_more(entry_id, 10)
    vim.wait(50, function() return dap_stub.count("variables") >= 2 end)
    assert.equals(2, dap_stub.count("variables"))

    -- Verify second variables request has start=100, count=100.
    local cs = dap_stub.calls()
    local v_calls = {}
    for _, c in ipairs(cs) do
      if c.command == "variables" then v_calls[#v_calls + 1] = c end
    end
    assert.equals(2, #v_calls)
    local page2 = v_calls[2]
    assert.equals(100, page2.args.start)
    assert.equals(100, page2.args.count)
  end)
end)
