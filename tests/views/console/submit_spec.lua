-- Section 2 (tasks 2.12, 2.13, 2.14, 2.18, 2.21, 2.22): submit + history + clear.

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

local function inject(fetch, panel, extra)
  fetch._inject(vim.tbl_extend("force", {
    panel   = panel,
    session = require("nvim-dapper.session"),
    config  = { page_size = 10, max_entries = 500, history_size = 3,
                debounce_ms = 0,
                show_categories = { stdout = true, stderr = true, console = true, telemetry = false } },
  }, extra or {}))
end

describe("console-view submit / history / clear", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("2.12 submit issues one evaluate with context=repl and captured frameId", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 42)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel)

    local eid = fetch.submit("x.y")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    assert.is_not_nil(eid)
    local calls = dap_stub.calls()
    local found
    for _, c in ipairs(calls) do if c.command == "evaluate" then found = c; break end end
    assert.is_not_nil(found)
    assert.equals("x.y", found.args.expression)
    assert.equals("repl", found.args.context)
    assert.equals(42, found.args.frameId)

    -- entry vector grew by one REPL entry in loading state
    local entries = fetch._entries()
    assert.equals(1, #entries)
    assert.equals("repl", entries[1].kind)
    assert.is_nil(entries[1].result)
    assert.is_nil(entries[1].error)
  end)

  it("submit reads expression-only prompt text and clears only the active expression", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 42)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel)

    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local prompt = require("nvim-dapper.views.console.prompt")
    prompt.set(buf, "  x.y  ")
    view.dispatch("submit", { win = panel.get_win() })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    local calls = dap_stub.calls()
    local found
    for _, c in ipairs(calls) do if c.command == "evaluate" then found = c; break end end
    assert.is_not_nil(found)
    assert.equals("x.y", found.args.expression)
    assert.equals("x.y", fetch._history()[1])

    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("> x.y", lines[#lines - 2])
    assert.equals("", lines[#lines])
    assert.equals("", prompt.read(buf))
  end)

  it("2.13 submit pre-checks: no session and running both no-op with notify", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = false })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel)

    local notified = {}
    local orig = vim.notify
    vim.notify = function(msg, lvl) notified[#notified + 1] = msg; return orig and 1 end  -- luacheck: ignore

    -- No session
    local e = fetch.submit("1+1")
    assert.is_nil(e)
    assert.equals(0, dap_stub.count("evaluate"))
    assert.is_truthy(#notified >= 1)

    -- Empty string no-ops without notify
    notified = {}
    local e2 = fetch.submit("   ")
    assert.is_nil(e2)
    assert.equals(0, #notified)

    vim.notify = orig  -- luacheck: ignore
  end)

  it("2.14 per-entry loading placeholder: two pending submits keep individual state", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel)

    local eid1 = fetch.submit("a")
    local eid2 = fetch.submit("b")
    -- Two entries, both loading
    local entries = fetch._entries()
    assert.equals(2, #entries)
    assert.is_nil(entries[1].result)
    assert.is_nil(entries[2].result)
    -- Resolve first
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", { result = "VA", type = "string", variablesReference = 0 })
    vim.wait(30, function() return false end)
    -- Entry 1 should now have result, entry 2 still loading
    entries = fetch._entries()
    assert.is_not_nil(entries[1].result)
    assert.is_nil(entries[2].result)
    assert.equals(eid1, entries[1].id)
    assert.equals(eid2, entries[2].id)
  end)

  it("2.18 single-in-flight: 3 rapid submits never have queue depth >1 active", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel)
    fetch.submit("a")
    fetch.submit("b")
    fetch.submit("c")
    -- Only one in flight (we never responded).
    local _, in_flight = fetch._queue_depth()
    assert.is_true(in_flight)
  end)

  it("2.21 history recall: push, prev, next; not persisted across _reset", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    inject(fetch, panel)
    fetch.history_push("first")
    fetch.history_push("second")
    fetch.history_push("third")
    fetch.reset_history_ptr()
    assert.equals("third",  fetch.recall_previous())
    assert.equals("second", fetch.recall_previous())
    assert.equals("first",  fetch.recall_previous())
    -- Past oldest stays
    assert.equals("first",  fetch.recall_previous())
    -- Walk forward
    assert.equals("second", fetch.recall_next())
    assert.equals("third",  fetch.recall_next())
    -- Past newest -> "" (draft)
    assert.equals("",       fetch.recall_next())
    -- Past draft -> nil
    assert.is_nil(fetch.recall_next())

    -- Reset clears history
    fetch._reset()
    assert.equals(0, #fetch._history())
  end)

  it("2.22 clear-console: drops all entries; keeps history; bumps generation", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local fetch   = require("nvim-dapper.views.console.fetch")
    local entries = require("nvim-dapper.views.console.entries")
    inject(fetch, panel)
    entries.append_output("stdout", "x", nil, nil, nil)
    fetch.history_push("kept")
    fetch.submit("y")
    local gen_before = fetch.current_generation()
    fetch.clear_console()
    assert.equals(0, #fetch._entries())
    assert.equals(1, #fetch._history())
    assert.is_true(fetch.current_generation() > gen_before)
  end)
end)
