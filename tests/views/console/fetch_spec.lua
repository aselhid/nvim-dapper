-- Section 2 (tasks 2.15, 2.16, 2.17, 2.19, 2.20): fetch / staleness / paging / eviction.

local H              = require("tests.session.mock_adapter")
local dap_stub       = require("tests.helpers.dap_stub")
local reload_console = require("tests.helpers.reload_console")

local function fresh()
  H.reset(); H.setup()
  reload_console.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

local function inject(fetch, panel, cfg)
  cfg = vim.tbl_extend("force", {
    page_size = 2, max_entries = 500, history_size = 100,
    debounce_ms = 0,
    show_categories = { stdout = true, stderr = true, console = true, telemetry = false },
  }, cfg or {})
  fetch._inject({
    panel   = panel,
    session = require("nvim-dapper.session"),
    config  = cfg,
  })
end

describe("console-view fetch", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("2.15 evaluate failure: retry re-issues with ORIGINAL frameId", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 42)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel)

    fetch.submit("x")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", nil, "boom")
    vim.wait(30, function() return false end)
    local entry = fetch._entries()[1]
    assert.is_not_nil(entry.error)

    -- Now move "current frame" by issuing another stopped at a different frame.
    H.stop_at("s1", 1, 99)
    -- Retry top-level
    fetch.retry(entry.id, nil)
    vim.wait(50, function() return dap_stub.count("evaluate") >= 2 end)
    local calls = dap_stub.calls()
    local last_eval
    for i = #calls, 1, -1 do
      if calls[i].command == "evaluate" then last_eval = calls[i]; break end
    end
    assert.equals(42, last_eval.args.frameId, "retry must reuse captured frameId")
  end)

  it("2.16 staleness: bump on session events; output does NOT bump", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = false })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel)
    local g0 = fetch.current_generation()
    fetch.on_session_event({ kind = "session_started" });    local g1 = fetch.current_generation()
    fetch.on_session_event({ kind = "stopped" });            local g2 = fetch.current_generation()
    fetch.on_session_event({ kind = "continued" });          local g3 = fetch.current_generation()
    fetch.on_session_event({ kind = "session_terminated" }); local g4 = fetch.current_generation()
    fetch.on_session_event({ kind = "output", reason = "stdout", text = "x" })
    local g5 = fetch.current_generation()
    fetch.clear_console()
    local g6 = fetch.current_generation()
    assert.is_true(g1 > g0)
    assert.is_true(g2 > g1)
    assert.is_true(g3 > g2)
    assert.is_true(g4 > g3)
    assert.equals(g4, g5, "output must not bump generation")
    assert.is_true(g6 > g5, "clear-console must bump")
  end)

  it("2.17 lazy expand: evaluate with variablesReference>0 does NOT auto-fetch", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel, { page_size = 100 })

    fetch.submit("obj")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", {
      result = "MyObj", type = "object", variablesReference = 5,
    })
    vim.wait(30, function() return false end)
    assert.equals(0, dap_stub.count("variables"))
    fetch.expand_node(fetch._entries()[1].id, 5, nil)
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    local calls = dap_stub.calls()
    local v
    for _, c in ipairs(calls) do if c.command == "variables" then v = c; break end end
    assert.equals(0, v.args.start)
    assert.equals(100, v.args.count)
  end)

  it("2.19 paged children: load-more issues next page with correct start/count", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel, { page_size = 2 })

    fetch.submit("obj")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", {
      result = "Obj", type = "object", variablesReference = 7,
    })
    vim.wait(30, function() return false end)
    fetch.expand_node(fetch._entries()[1].id, 7, 5)
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    dap_stub.respond_pending("variables", { variables = {
      { name = "a", value = "1", variablesReference = 0 },
      { name = "b", value = "2", variablesReference = 0 },
    }})
    vim.wait(30, function() return false end)
    -- Should have has_more=true
    local meta = fetch._entries()[1].children_meta[7]
    assert.is_true(meta.has_more)
    fetch.load_more(fetch._entries()[1].id, 7)
    vim.wait(50, function() return dap_stub.count("variables") >= 2 end)
    local calls = dap_stub.calls()
    local vlast
    for i = #calls, 1, -1 do
      if calls[i].command == "variables" then vlast = calls[i]; break end
    end
    assert.equals(2, vlast.args.start)
    assert.equals(2, vlast.args.count)
  end)

  it("2.20 FIFO eviction across kinds: oldest evicted regardless of kind", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = false })
    panel.open("console")
    local fetch   = require("nvim-dapper.views.console.fetch")
    local entries = require("nvim-dapper.views.console.entries")
    inject(fetch, panel, { max_entries = 3 })

    entries.append_output("stdout", "a", nil, nil, nil)  -- 1
    entries.append_output("stdout", "b", nil, nil, nil)  -- 2
    entries.append_repl("expr", nil, "s1", 0)            -- 3 (REPL)
    entries.append_output("stdout", "d", nil, nil, nil)  -- 4 → evict 1
    local list = fetch._entries()
    assert.equals(3, #list)
    assert.equals("b", list[1].text)
    assert.equals("repl", list[2].kind)
    assert.equals("d", list[3].text)
  end)
end)
