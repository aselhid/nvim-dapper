-- Section 7 & 8 tests: result rendering, per-entry loading, atomic transitions.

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

local function setup_paused(panel)
  H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
  local view = require("nvim-dapper.views.repl")
  view.setup({})
  dap_stub.install({ active = true })
  panel.open("repl")
  local fetch = require("nvim-dapper.views.repl.fetch")
  fetch._inject({
    panel   = require("nvim-dapper.panel.main"),
    session = require("nvim-dapper.session"),
    config  = { page_size = 100, max_transcript_entries = 500,
                history_size = 100, debounce_ms = 0 },
  })
  return view, fetch
end

describe("repl-view result rendering & tree", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 7.6: scalar string type uses DapperVariablesString
  it("7.6 scalar result type='string' value='hello' renders with DapperVariablesString", function()
    local tree = require("nvim-dapper.views.repl.tree")
    local _, marks = tree.render_value({ type = "string", result = "hello" })
    assert.is_true(#marks >= 1)
    local found = false
    for _, m in ipairs(marks) do
      if m.hl_group == "DapperVariablesString" then found = true; break end
    end
    assert.is_true(found, "should use DapperVariablesString for type='string'")
  end)

  -- 7.6 variant: number type
  it("7.6 scalar result type='number' uses DapperVariablesNumber", function()
    local tree = require("nvim-dapper.views.repl.tree")
    local _, marks = tree.render_value({ type = "number", result = "42" })
    local found = false
    for _, m in ipairs(marks) do
      if m.hl_group == "DapperVariablesNumber" then found = true; break end
    end
    assert.is_true(found, "should use DapperVariablesNumber for type='number'")
  end)

  -- 7.7: variablesReference > 0 → collapsed, zero variables requests
  it("7.7 evaluate response with variablesReference=5 renders collapsed, no variables request", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.submit("obj")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    -- Respond with variablesReference = 5.
    dap_stub.respond_pending("evaluate", {
      result = "MyObj", type = "object", variablesReference = 5
    })
    vim.wait(30, function() return false end)

    -- Zero variables requests — lazy fetch enforced (§3.4).
    assert.equals(0, dap_stub.count("variables"), "should not auto-fetch variables")

    -- Entry should be in expanded=false state.
    local entries = fetch._entries()
    assert.equals(1, #entries)
    local e = entries[1]
    assert.is_nil(e.expanded[5] or nil)
  end)

  -- 7.8: expand on collapsed entry → exactly one variables request
  it("7.8 expand on collapsed entry issues exactly one variables request with correct params", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.submit("obj")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", {
      result = "MyObj", type = "object", variablesReference = 5
    })
    vim.wait(30, function() return false end)

    assert.equals(0, dap_stub.count("variables"))

    -- Expand: entry_id is 1 (first entry).
    local entries = fetch._entries()
    local entry_id = entries[1].id
    fetch.expand_node(entry_id, 5, nil)
    vim.wait(50, function() return dap_stub.count("variables") >= 1 end)

    assert.equals(1, dap_stub.count("variables"))
    local cs = dap_stub.calls()
    local vr
    for _, c in ipairs(cs) do if c.command == "variables" then vr = c; break end end
    assert.equals(5, vr.args.variablesReference)
    assert.equals(0, vr.args.start)
    assert.equals(100, vr.args.count)
  end)

  -- 7.9: echoed expression renders > in DapperVariablesMeta, expr in DapperVariablesName
  it("7.9 echoed expression foo.bar: '> ' in DapperVariablesMeta, expr in DapperVariablesName", function()
    local tree = require("nvim-dapper.views.repl.tree")
    local line, marks = tree.echoed_line("foo.bar")
    assert.equals("> foo.bar", line)
    local meta_found, name_found = false, false
    for _, m in ipairs(marks) do
      if m.hl_group == "DapperVariablesMeta" then meta_found = true end
      if m.hl_group == "DapperVariablesName"  then name_found = true end
    end
    assert.is_true(meta_found, "should use DapperVariablesMeta for '> '")
    assert.is_true(name_found, "should use DapperVariablesName for expression")
  end)

  -- 7.10: no DapperRepl* highlight group defined in tree.lua
  it("7.10 tree module defines no DapperRepl* highlight group (CI lint also covers this)", function()
    -- Just verify render_value / echoed_line / render_error all return only
    -- DapperVariables* groups — not DapperRepl*.
    local tree = require("nvim-dapper.views.repl.tree")
    local function check_marks(marks)
      for _, m in ipairs(marks) do
        assert.is_false(
          tostring(m.hl_group):find("DapperRepl", 1, true) ~= nil,
          "unexpected DapperRepl* group: " .. tostring(m.hl_group)
        )
      end
    end
    local _, m1 = tree.render_value({ type = "string", result = "x" })
    check_marks(m1)
    local _, m2 = tree.echoed_line("expr")
    check_marks(m2)
    local _, m3 = tree.render_error("boom")
    check_marks(m3)
    local _, m4 = tree.render_subtree_root({ result = "obj", variablesReference = 1 }, false)
    check_marks(m4)
    local _, m5 = tree.loading_line("expr")
    check_marks(m5)
  end)

  -- 8.3: two pending submissions, first completes → first renders value, second still loading
  it("8.3 first of two pending submits completes; second still shows loading", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.submit("a")
    fetch.submit("b")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    -- Only one in-flight at a time (§3.4).
    assert.equals(1, dap_stub.count("evaluate"))

    -- Respond to first.
    dap_stub.respond_pending("evaluate", { result = "1", type = "number", variablesReference = 0 })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 2 end)

    local entries = fetch._entries()
    assert.equals(2, #entries)
    -- First entry has result.
    assert.is_not_nil(entries[1].result)
    -- Second entry is still loading (nil result, no error).
    assert.is_nil(entries[2].result)
    assert.is_nil(entries[2].error)
  end)

  -- 8.4: no intermediate frames (no partial value+placeholder combo visible)
  it("8.4 buffer has no intermediate state with both placeholder and value for same entry", function()
    panel = fresh()
    view, fetch = setup_paused(panel)
    local buf = vim.api.nvim_win_get_buf(panel.get_win())

    fetch.submit("x")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    -- Before response: only loading line in transcript.
    local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local loading_found = false
    for _, l in ipairs(before) do
      if l:find("loading", 1, true) then loading_found = true end
    end
    assert.is_true(loading_found, "should see loading placeholder before response")

    -- After response: loading gone, value present.
    dap_stub.respond_pending("evaluate", { result = "42", type = "number", variablesReference = 0 })
    vim.wait(30, function() return false end)

    local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local loading_after = false
    local value_found   = false
    for _, l in ipairs(after) do
      if l:find("loading", 1, true) then loading_after = true end
      if l == "42"                  then value_found = true end
    end
    assert.is_false(loading_after, "loading placeholder should be gone after response")
    assert.is_true(value_found,    "value '42' should be visible")
  end)

  -- 8.5: evaluate failure renders error row; retry available
  it("8.5 evaluate failure renders error row in DapperVariablesError; retry is accessible", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.submit("bad")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    dap_stub.respond_pending("evaluate", nil, "adapter error: boom")
    vim.wait(30, function() return false end)

    local entries = fetch._entries()
    assert.equals(1, #entries)
    assert.is_not_nil(entries[1].error, "entry should have error after evaluate failure")
    assert.is_nil(entries[1].result)

    -- Check render_error returns DapperVariablesError.
    local tree = require("nvim-dapper.views.repl.tree")
    local _, marks = tree.render_error(entries[1].error)
    local found = false
    for _, m in ipairs(marks) do
      if m.hl_group == "DapperVariablesError" then found = true; break end
    end
    assert.is_true(found, "error row should use DapperVariablesError")

    -- Retry re-issues the evaluate.
    local entry_id = entries[1].id
    fetch.retry(entry_id, nil)
    vim.wait(50, function() return dap_stub.count("evaluate") >= 2 end)
    assert.equals(2, dap_stub.count("evaluate"))
  end)
end)
