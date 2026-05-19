-- Section 9 (tree rendering details) tests for nvim-dapper.views.variables.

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

local function mount_paused_at(frame_id)
  local panel = fresh()
  H.start_session("s1")
  H.init_session("s1")
  H.stop_at("s1", 1, frame_id)
  dap_stub.install({ active = true })
  local view = require("nvim-dapper.views.variables")
  view.setup({})
  panel.open("variables")
  vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
  return panel, view
end

local function buf_lines(panel)
  local buf = vim.api.nvim_win_get_buf(panel.get_win())
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

-- Find the highlight group(s) attached to a column range via extmarks.
local function hl_at(panel, lnum, col)
  local buf = vim.api.nvim_win_get_buf(panel.get_win())
  local marks = vim.api.nvim_buf_get_extmarks(buf, -1, { lnum, col }, { lnum, col + 1 },
    { details = true, overlap = true })
  local groups = {}
  for _, m in ipairs(marks) do
    if m[4] and m[4].hl_group then groups[#groups + 1] = m[4].hl_group end
  end
  return groups
end

local function contains(list, want)
  for _, v in ipairs(list) do if v == want then return true end end
  return false
end

describe("variables-view rendering details (§9)", function()
  local panel, view
  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("9.6 scope and variable rows use the documented indent step and markers", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "x", value = "1", variablesReference = 0 },
    } })
    local lines = buf_lines(panel)
    -- Indent step = 2; scope at depth 1 → 2 spaces; variable at depth 2 → 4 spaces.
    -- Source the markers from `conventions` so a glyph change there doesn't
    -- silently make this test irrelevant (the assertion stays load-bearing).
    local conventions = require("nvim-dapper.views.variables.conventions")
    local mk_expanded = conventions.tree.marker_expanded
    assert.is_truthy(lines[1]:match("^  " .. vim.pesc(mk_expanded) .. " Locals$"))
    assert.is_truthy(lines[2]:match("^    x = 1$"))
  end)

  it("9.7 typed boolean uses the boolean highlight; untyped 'false' falls back to boolean", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "typed",   value = "true",  type = "boolean", variablesReference = 0 },
      { name = "untyped", value = "false",                   variablesReference = 0 },
    } })
    local lines = buf_lines(panel)
    -- typed = true → DapperVariablesBoolean for the value
    local typed_idx = nil
    local untyped_idx = nil
    for i, l in ipairs(lines) do
      if l:find("typed = true")   then typed_idx   = i - 1 end
      if l:find("untyped = false") then untyped_idx = i - 1 end
    end
    assert.is_not_nil(typed_idx)
    assert.is_not_nil(untyped_idx)
    -- Compute the column of "true" / "false" then check the hl.
    local typed_line = lines[typed_idx + 1]
    local true_col = typed_line:find("true") - 1
    assert.is_true(contains(hl_at(panel, typed_idx, true_col), "DapperVariablesBoolean"))
    local untyped_line = lines[untyped_idx + 1]
    local false_col = untyped_line:find("false") - 1
    assert.is_true(contains(hl_at(panel, untyped_idx, false_col), "DapperVariablesBoolean"))
  end)

  it("9.8 each empty-state line uses the documented wording and DapperVariablesMeta", function()
    -- no-session case:
    local panel2 = fresh()
    dap_stub.install({ active = false })
    local view2 = require("nvim-dapper.views.variables")
    view2.setup({})
    panel2.open("variables")
    local lines = buf_lines(panel2)
    local conventions = require("nvim-dapper.views.variables.conventions")
    assert.equals(conventions.empty_states["no-session"], lines[1])
    assert.is_true(contains(hl_at(panel2, 0, 0), "DapperVariablesMeta"))

    pcall(function() view2._reset() end)
    pcall(function() panel2._reset() end)
    dap_stub.uninstall()
  end)

  it("9.9 loading placeholder → response transition is a single buffer edit", function()
    -- §9.4 / conventions: "The placeholder MUST be replaced atomically on
    -- response — no flicker between placeholder and final rows." Asserted
    -- via nvim_buf_attach byte-change counting: between the placeholder
    -- being visible and the post-response render, the buffer must receive
    -- exactly one on_lines event (i.e. one nvim_buf_set_lines call).
    panel, view = mount_paused_at(42)
    -- At this point the loading placeholder is rendered; confirm it.
    local placeholder_lines = buf_lines(panel)
    assert.equals(1, #placeholder_lines)
    local conventions = require("nvim-dapper.views.variables.conventions")
    assert.equals(string.format(conventions.loading.format, "scopes"), placeholder_lines[1])

    -- Attach to the panel buffer and count on_lines events for the
    -- placeholder→tree transition only.
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local edits = 0
    vim.api.nvim_buf_attach(buf, false, {
      on_lines = function() edits = edits + 1 end,
    })
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    -- The scopes response triggers exactly one render: a single
    -- nvim_buf_set_lines replaces the placeholder with the tree. The
    -- subsequent variables request fires (eager fetch for Locals) but its
    -- response has not yet arrived, so no second render has happened.
    assert.equals(1, edits)
  end)

  it("9.10 failed scopes request renders an error row; retry re-issues scopes", function()
    panel, view = mount_paused_at(42)
    -- Respond to the initial scopes with an error.
    dap_stub.respond_pending("scopes", nil, "boom")
    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("scopes error"))
    assert.is_truthy(joined:find("boom"))

    -- Retry → another scopes request lands on the wire.
    local before = dap_stub.count("scopes")
    view.dispatch("retry", {}, nil)
    vim.wait(50, function() return dap_stub.count("scopes") > before end)
    assert.is_true(dap_stub.count("scopes") > before)
  end)
end)
