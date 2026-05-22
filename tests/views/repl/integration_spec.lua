-- Section 14 tests: end-to-end & §3.4 enforcement for nvim-dapper.views.repl.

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

local function inject_fetch(fetch, panel, extra)
  fetch._inject(vim.tbl_extend("force", {
    panel   = panel,
    session = require("nvim-dapper.session"),
    config  = { page_size = 10, max_transcript_entries = 500,
                history_size = 100, debounce_ms = 0 },
  }, extra or {}))
end

describe("repl-view end-to-end & §3.4 enforcement", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 14.1: full mount → submit → evaluate response → render; then expandable entry
  it("14.1 end-to-end: mount, stopped, submit 1+1, response=2; submit obj, expand, variables", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)

    -- Submit "1+1".
    fetch.submit("1+1")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    assert.equals(1, dap_stub.count("evaluate"))

    -- Respond.
    dap_stub.respond_pending("evaluate", { result = "2", type = "number", variablesReference = 0 })
    vim.wait(30, function() return false end)

    local entries = fetch._entries()
    assert.equals(1, #entries)
    assert.is_not_nil(entries[1].result)
    assert.equals("2", entries[1].result.result)

    -- Submit "obj" returning variablesReference = 5.
    fetch.submit("obj")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 2 end)
    dap_stub.respond_pending("evaluate", {
      result = "MyObj", type = "object", variablesReference = 5
    })
    vim.wait(30, function() return false end)

    -- Zero variables requests until explicit expand.
    assert.equals(0, dap_stub.count("variables"), "lazy fetch: no variables until expand")

    -- Expand.
    local e2 = fetch._entries()[2]
    fetch.expand_node(e2.id, 5, nil)
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)
    assert.equals(1, dap_stub.count("variables"))

    dap_stub.respond_pending("variables", {
      variables = {
        { name = "x", value = "1", variablesReference = 0 },
      }
    })
    vim.wait(30, function() return false end)

    -- Children populated.
    assert.equals(1, #fetch._entries()[2].variables_by_ref[5])
  end)

  -- 14.2: §3.4 compliance — lazy fetch: variablesReference > 0 issues zero variables before expand
  it("14.2 §3.4 lazy fetch: variablesReference>0 response issues zero variables requests", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)

    fetch.submit("obj")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", {
      result = "Obj", type = "object", variablesReference = 99
    })
    vim.wait(30, function() return false end)

    assert.equals(0, dap_stub.count("variables"),
      "no variables request before explicit expand (§3.4 lazy fetch)")
  end)

  -- 14.3: §3.4 serial drain — under load, in-flight count is at most 1
  it("14.3 §3.4 serial drain: 5 rapid submits; in-flight count never exceeds 1", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)

    -- Submit 5 expressions rapidly.
    for i = 1, 5 do fetch.submit("expr" .. i) end

    -- Only 1 evaluate should be in-flight.
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    assert.equals(1, dap_stub.count("evaluate"))

    local q, has_inflight = fetch._queue_depth()
    assert.equals(4, q)
    assert.is_true(has_inflight)

    -- Drain all.
    for _ = 1, 5 do
      dap_stub.respond_pending("evaluate", { result = "v", variablesReference = 0 })
      vim.wait(30, function() return false end)
    end
    assert.equals(5, dap_stub.count("evaluate"))
  end)

  -- 14.4: §3.4 paged fetch: load-more row + exactly one variables request
  it("14.4 §3.4 paged fetch: expanded entry > page_size → load-more row; load-more issues one request", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)  -- page_size = 10

    fetch.submit("arr")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", {
      result = "Arr", type = "object", variablesReference = 20, indexedVariables = 25,
    })
    vim.wait(30, function() return false end)

    local e = fetch._entries()[1]
    fetch.expand_node(e.id, 20, 25)
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)

    -- Respond with 10 children (page_size=10, 25 total → has_more=true).
    local vars = {}
    for i = 1, 10 do vars[i] = { name = "v" .. i, value = tostring(i), variablesReference = 0 } end
    dap_stub.respond_pending("variables", { variables = vars })
    vim.wait(30, function() return false end)

    local meta = fetch._entries()[1].children_meta[20]
    assert.is_true(meta.has_more, "should have more children")

    -- load-more.
    fetch.load_more(e.id, 20)
    vim.wait(50, function() return dap_stub.count("variables") >= 2 end)
    assert.equals(2, dap_stub.count("variables"))

    local cs = dap_stub.calls()
    local v_calls = {}
    for _, c in ipairs(cs) do
      if c.command == "variables" then v_calls[#v_calls + 1] = c end
    end
    assert.equals(10, v_calls[2].args.start)
    assert.equals(10, v_calls[2].args.count)
  end)

  -- 14.5: stale-response on stop: evaluate response arriving after stopped is dropped
  it("14.5 stale on stop: stopped after submit → evaluate response is dropped", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)

    fetch.submit("x")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    -- Simulate stopped event (bumps generation).
    fetch.on_session_event({ kind = "stopped" })

    -- Respond to the old evaluate — generation mismatch → dropped.
    dap_stub.respond_pending("evaluate", { result = "42", variablesReference = 0 })
    vim.wait(30, function() return false end)

    local entries = fetch._entries()
    -- The entry exists but result should be nil (dropped).
    if #entries > 0 then
      assert.is_nil(entries[1].result, "stale evaluate response should be dropped")
    end
  end)

  -- 14.6: stale on session switch: session A response dropped after session B starts
  it("14.6 stale on session switch: session A response dropped after session B", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)

    fetch.submit("y")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    -- Terminate A → start B.
    fetch.on_session_event({ kind = "session_terminated" })
    fetch.on_session_event({ kind = "session_started" })

    -- Respond to A's evaluate → dropped (generation mismatch).
    dap_stub.respond_pending("evaluate", { result = "bad", variablesReference = 0 })
    vim.wait(30, function() return false end)

    -- Transcript was cleared on session_started.
    assert.equals(0, #fetch._entries(),
      "transcript should be empty after session_started clears it")
  end)

  -- 14.7: no-persistence: no repl* files after full lifecycle
  it("14.7 no-persistence: no repl* files under stdpath data after full lifecycle", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)

    fetch.submit("a"); fetch.submit("b")
    fetch.history_push("a"); fetch.history_push("b")
    fetch.clear_transcript()
    H.terminate("s1")
    fetch.on_session_event({ kind = "session_terminated" })
    vim.wait(30, function() return false end)

    local data_dir = vim.fn.stdpath("data") .. "/nvim-dapper"
    local repl_files = vim.fn.glob(data_dir .. "/repl*", false, true)
    assert.equals(0, #repl_files,
      "no repl* files should exist on disk after full session lifecycle")
  end)

  -- 14.9: prompt placeholder must not persist into the next session.
  -- Regression for "(no active session)" sticking around after a new session
  -- starts. Root cause: when state transitions from "no-session" back to
  -- "active", render() reads the buffer's last line to preserve user typing,
  -- but the buffer still holds the placeholder line "> (no active session)" —
  -- which prompt_mod.read returns as the new prompt content. The buffer
  -- then stays at "> (no active session)" even though state is "active".
  it("14.9 prompt placeholder cleared on session_terminated → session_started", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)

    local buf = vim.api.nvim_win_get_buf(panel.get_win())

    -- Step 1: session terminates → prompt shows the disabled placeholder.
    fetch.on_session_event({ kind = "session_terminated", session_id = "s1" })
    vim.wait(20, function() return false end)

    local n     = vim.api.nvim_buf_line_count(buf)
    local last  = vim.api.nvim_buf_get_lines(buf, n - 1, n, false)[1] or ""
    assert.equals("> (no active session)", last,
      "after session_terminated the prompt line should show the no-session placeholder")

    -- Step 2: new session starts. State transitions to "active".
    fetch.on_session_event({ kind = "session_started", session_id = "s2" })
    vim.wait(20, function() return false end)

    n    = vim.api.nvim_buf_line_count(buf)
    last = vim.api.nvim_buf_get_lines(buf, n - 1, n, false)[1] or ""
    assert.equals("> ", last,
      "after session_started the prompt line must reset to empty — the previous"
      .. " placeholder text must not be preserved as user input")
  end)

  -- 14.10: same regression but for the "running" → "active" transition.
  it("14.10 prompt placeholder cleared on continued → stopped", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.repl")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    inject_fetch(fetch, panel)

    local buf = vim.api.nvim_win_get_buf(panel.get_win())

    -- continued → prompt becomes "(session running)".
    fetch.on_session_event({ kind = "continued" })
    vim.wait(20, function() return false end)

    local n    = vim.api.nvim_buf_line_count(buf)
    local last = vim.api.nvim_buf_get_lines(buf, n - 1, n, false)[1] or ""
    assert.equals("> (session running)", last)

    -- stopped → prompt must reset to empty, NOT preserve "(session running)".
    fetch.on_session_event({ kind = "stopped" })
    vim.wait(20, function() return false end)

    n    = vim.api.nvim_buf_line_count(buf)
    last = vim.api.nvim_buf_get_lines(buf, n - 1, n, false)[1] or ""
    assert.equals("> ", last,
      "after stopped the prompt line must reset to empty — the previous"
      .. " (session running) placeholder must not be preserved as user input")
  end)

  -- 14.8: CI lint smoke — lint rejects synthetic patch adding writefile / fs_open
  it("14.8 lint smoke: rule_repl_no_fs_api rejects vim.fn.writefile and vim.uv.fs_open", function()
    local lint = require("scripts.lint")
    local rule     = lint._test_hooks.rule_repl_no_fs_api
    local tokenize = lint._test_hooks.tokenize
    assert.is_function(rule,     "_test_hooks.rule_repl_no_fs_api should be exposed")
    assert.is_function(tokenize, "_test_hooks.tokenize should be exposed")

    -- Test writefile.
    local src_w = "local ok = vim.fn.writefile({'x'}, '/tmp/x.txt')"
    local violations_w = rule(tokenize(src_w), true)
    assert.is_true(#violations_w >= 1, "should flag vim.fn.writefile in repl module")

    -- Test fs_open.
    local src_f = "local fd = vim.uv.fs_open('/tmp/x', 'r', 0)"
    local violations_f = rule(tokenize(src_f), true)
    assert.is_true(#violations_f >= 1, "should flag vim.uv.fs_open in repl module")
  end)
end)
