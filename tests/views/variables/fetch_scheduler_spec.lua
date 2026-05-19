-- Section 6 tests for nvim-dapper.views.variables fetch scheduler &
-- lazy policy. (§6.2/§6.3/§6.8 — window-of-interest + post-render
-- recompute + lookahead-aware fetch — are deferred until section 9 wires
-- the row-to-node mapping; the property §6.8 asserts (no fetch from a
-- collapsed node's children) is covered indirectly by §6.6 and §6.7.)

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
  -- Drain the initial scopes scheduled by on_mount.
  vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
  return panel, view
end

describe("variables-view fetch scheduler & lazy policy", function()
  local panel, view

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("6.1 serial queue: with two non-expensive scopes, at most one variables request is in flight", function()
    panel, view = mount_paused_at(42)
    -- Initial scopes was issued by on_mount. Respond with two non-expensive
    -- scopes; only ONE variables request should issue (the second is queued).
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
      { name = "Args",   variablesReference = 200, expensive = false },
    } })
    assert.equals(1, dap_stub.count("variables"))

    -- Release the first; the second drains.
    dap_stub.respond_pending("variables", { variables = {} })
    assert.equals(2, dap_stub.count("variables"))
  end)

  it("6.4 expensive scopes are not auto-fetched on stopped", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Globals", variablesReference = 300, expensive = true },
      { name = "Locals",  variablesReference = 100, expensive = false },
    } })
    -- Only the non-expensive scope's variables fired.
    assert.equals(1, dap_stub.count("variables"))
    local args = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then args = c.args end
    end
    assert.equals(100, args.variablesReference)
  end)

  it("6.5 expand on an expensive scope issues exactly one variables request", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Globals", variablesReference = 300, expensive = true },
    } })
    assert.equals(0, dap_stub.count("variables"))

    -- The expand action delegates to fetch.expand_node(node). Bypass the
    -- cursor-based resolver by passing the node explicitly.
    view.dispatch("expand", {}, { variablesReference = 300, expensive = true })
    assert.equals(1, dap_stub.count("variables"))
    local args = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then args = c.args end
    end
    assert.equals(300, args.variablesReference)
    assert.equals(0,   args.start)
    assert.equals(32,  args.count)
  end)

  it("6.6 children of variablesReference > 0 are not fetched on initial scope render", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    -- Variables for Locals fires (one).
    assert.equals(1, dap_stub.count("variables"))

    -- Respond with two variables that themselves have children
    -- (variablesReference > 0). The fan-out must NOT recurse into them.
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj",     value = "table",  variablesReference = 500 },
      { name = "nested",  value = "table",  variablesReference = 600 },
    } })
    assert.equals(1, dap_stub.count("variables"))
  end)

  it("6.7 expand on a collapsed variablesReference>0 node issues exactly one variables request", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "table", variablesReference = 500 },
    } })
    assert.equals(1, dap_stub.count("variables"))

    -- Expand the child object.
    view.dispatch("expand", {}, { variablesReference = 500 })
    assert.equals(2, dap_stub.count("variables"))
    local last = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then last = c.args end
    end
    assert.equals(500, last.variablesReference)

    -- Re-expanding (after the response) is idempotent: no extra request.
    dap_stub.respond_pending("variables", { variables = {} })
    view.dispatch("expand", {}, { variablesReference = 500 })
    assert.equals(2, dap_stub.count("variables"))
  end)

  it("6.8 viewport lookahead does not recurse into unexpanded children", function()
    -- Spec §D4: lookahead ONLY pre-pages already-expanded paged refs; it
    -- must NOT fetch children of a collapsed variablesReference > 0 row
    -- that scrolls into the window of interest. This is the load-bearing
    -- §3.4 invariant for sibling Group A views.
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    -- Locals contains one collapsed object — children must not auto-fetch.
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "table", variablesReference = 500 },
    } })
    assert.equals(1, dap_stub.count("variables"))

    -- Drive a recompute as if the cursor moved over the `obj` row.
    local fetch = require("nvim-dapper.views.variables.fetch")
    vim.api.nvim_win_set_cursor(panel.get_win(), { 2, 0 })
    fetch.recompute_window_of_interest({ win = panel.get_win() })

    -- No extra fetch fired: collapsed refs aren't paging affordances.
    assert.equals(1, dap_stub.count("variables"))
  end)

  it("6.9 serial queue holds the second variables request until the first completes", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
      { name = "Args",   variablesReference = 200, expensive = false },
    } })
    -- After scopes responds, exactly one variables request is in flight;
    -- the second is queued and has NOT issued.
    assert.equals(1, dap_stub.count("variables"))
    local depth, in_flight = require("nvim-dapper.views.variables.fetch")._queue_depth()
    assert.equals(1, depth)
    assert.is_true(in_flight)

    -- Release the first variables: the second drains.
    dap_stub.respond_pending("variables", { variables = {} })
    assert.equals(2, dap_stub.count("variables"))
    depth, in_flight = require("nvim-dapper.views.variables.fetch")._queue_depth()
    assert.equals(0, depth)
    assert.is_true(in_flight)

    -- Release the second: queue empty, nothing in flight.
    dap_stub.respond_pending("variables", { variables = {} })
    depth, in_flight = require("nvim-dapper.views.variables.fetch")._queue_depth()
    assert.equals(0, depth)
    assert.is_false(in_flight)
  end)
end)
