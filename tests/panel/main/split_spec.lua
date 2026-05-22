-- Tests for split-layout (two-pane) behavior of nvim-dapper.panel.main.
-- Run with:
--   nvim --headless -u tests/minimal_init.lua \
--     -c "lua require('plenary.test_harness').test_directory('tests/panel/main/', { sequential = true })" \
--     -c "qa!"

local H = require("tests.session.mock_adapter")

local function reload_panel()
  package.loaded["nvim-dapper.panel.main"] = nil
  package.loaded["nvim-dapper.panel.main.placement"] = nil
  package.loaded["nvim-dapper.panel.main.split_layout"] = nil
  return require("nvim-dapper.panel.main")
end

local panel

---@return table  spec
local function make_spec(id, pane, hooks)
  hooks = hooks or {}
  return {
    id     = id,
    name   = hooks.name or id,
    pane   = pane,
    render = hooks.render or function() end,
    on_mount   = hooks.on_mount,
    on_unmount = hooks.on_unmount,
    on_focus   = hooks.on_focus,
    on_blur    = hooks.on_blur,
    on_session_event = hooks.on_session_event,
  }
end

describe("panel.main split layout", function()
  before_each(function()
    H.reset()
    H.setup()
    panel = reload_panel()
  end)

  after_each(function()
    pcall(function() panel._reset() end)
    H.teardown()
  end)

  -- ── 1. Config & validation ──────────────────────────────────────────────

  it("1.3a accepts layout = 'split' and rejects unknown layout", function()
    assert.has_no.errors(function() panel.setup({ layout = "split" }) end)
    panel._reset()
    assert.has_error(function() panel.setup({ layout = "triple" }) end)
  end)

  it("1.3b two-entry panes requires layout = split", function()
    assert.has_error(function()
      panel.setup({ panes = { { "variables" }, { "console" } } })
    end)
  end)

  it("1.3c single-entry panes rejected under layout = split", function()
    assert.has_error(function()
      panel.setup({ layout = "split", panes = { { "variables" } } })
    end)
  end)

  it("1.3d two-entry panes accepted under layout = split", function()
    assert.has_no.errors(function()
      panel.setup({ layout = "split", panes = { { "a" }, { "b" } } })
    end)
  end)

  it("1.3e three or more panes are rejected", function()
    assert.has_error(function()
      panel.setup({ panes = { { "a" }, { "b" }, { "c" } } })
    end)
  end)

  it("1.3f multiple ids in one pane entry are rejected", function()
    assert.has_error(function()
      panel.setup({ panes = { { "a", "b" } } })
    end)
  end)

  -- ── 2. Pane-aware view registration ─────────────────────────────────────

  it("2.4a register_view records pane in insertion order", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("console",   "right"))
    panel.register_view(make_spec("stack",     "left"))
    panel.register_view(make_spec("breakpoints", "left"))
    assert.are.same({ "variables", "stack", "breakpoints" }, panel.list_views("left"))
    assert.are.same({ "console" }, panel.list_views("right"))
    assert.are.same({ "variables", "console", "stack", "breakpoints" }, panel.list_views())
  end)

  it("2.4b register_view rejects invalid pane value", function()
    panel.setup({})
    assert.has_error(function()
      panel.register_view(make_spec("a", "middle"))
    end)
  end)

  it("2.4c split layout requires pane on register_view", function()
    panel.setup({ layout = "split" })
    assert.has_error(function()
      panel.register_view(make_spec("a", nil))
    end)
  end)

  it("2.4d single layout records pane but does not require it", function()
    panel.setup({})
    assert.has_no.errors(function() panel.register_view(make_spec("a", nil)) end)
    assert.has_no.errors(function() panel.register_view(make_spec("b", "left")) end)
    -- All views participate in one switcher under single layout.
    assert.are.same({ "a", "b" }, panel.list_views())
  end)

  it("2.4e list_views with unknown pane name raises", function()
    panel.setup({ layout = "split" })
    assert.has_error(function() panel.list_views("middle") end)
  end)

  -- ── 3. Split-layout placement ──────────────────────────────────────────

  it("3.4a open in split layout creates two 50/50 panes with no flash", function()
    panel.setup({ layout = "split", placement = "bottom", height = 12 })
    local left_mount_buf, right_mount_buf
    panel.register_view(make_spec("L", "left",  { on_mount = function(buf) left_mount_buf  = buf end }))
    panel.register_view(make_spec("R", "right", { on_mount = function(buf) right_mount_buf = buf end }))
    panel.open()
    local lw = panel.pane_win("left")
    local rw = panel.pane_win("right")
    assert.is_truthy(lw)
    assert.is_truthy(rw)
    assert.are_not.equal(lw, rw)
    -- The buffer attached to each pane window MUST be that pane's view buffer.
    assert.equals(left_mount_buf,  vim.api.nvim_win_get_buf(lw))
    assert.equals(right_mount_buf, vim.api.nvim_win_get_buf(rw))
    -- 50/50 within ±1 col.
    local diff = math.abs(vim.api.nvim_win_get_width(lw) - vim.api.nvim_win_get_width(rw))
    assert.is_true(diff <= 1, "expected 50/50 split, got widths " ..
      vim.api.nvim_win_get_width(lw) .. " vs " .. vim.api.nvim_win_get_width(rw))
  end)

  it("3.4b common window options applied to both panes", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("L", "left"))
    panel.register_view(make_spec("R", "right"))
    panel.open()
    for _, w in ipairs({ panel.pane_win("left"), panel.pane_win("right") }) do
      assert.equals("no", vim.wo[w].signcolumn)
      assert.is_false(vim.wo[w].number)
      assert.is_false(vim.wo[w].relativenumber)
      assert.is_true(vim.wo[w].cursorline)
    end
  end)

  -- ── 4. State accessors ────────────────────────────────────────────────

  it("4.8a pane_win/pane_view return nil when closed", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("L", "left"))
    panel.register_view(make_spec("R", "right"))
    assert.is_nil(panel.pane_win("left"))
    assert.is_nil(panel.pane_win("right"))
    assert.is_nil(panel.pane_view("left"))
    assert.is_nil(panel.pane_view("right"))
  end)

  it("4.8b pane_view returns nil for unused pane in single layout", function()
    panel.setup({})
    panel.register_view(make_spec("a", nil))
    panel.open()
    assert.equals("a", panel.pane_view("left"))
    assert.is_nil(panel.pane_view("right"))
  end)

  it("4.8c pane_view exposes per-pane active view in split", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("console",   "right"))
    panel.open()
    assert.equals("variables", panel.pane_view("left"))
    assert.equals("console",   panel.pane_view("right"))
  end)

  it("4.8d current_view returns the focused pane's view in split", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("L", "left"))
    panel.register_view(make_spec("R", "right"))
    panel.open()
    vim.api.nvim_set_current_win(panel.pane_win("right"))
    assert.equals("R", panel.current_view())
    vim.api.nvim_set_current_win(panel.pane_win("left"))
    assert.equals("L", panel.current_view())
  end)

  it("4.8e current_view falls back to left when focus outside both panes", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("L", "left"))
    panel.register_view(make_spec("R", "right"))
    panel.open()
    -- Create and focus an unrelated window.
    vim.cmd("topleft new")
    assert.equals("L", panel.current_view())
  end)

  it("4.8f get_win returns focused pane's window in split", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("L", "left"))
    panel.register_view(make_spec("R", "right"))
    panel.open()
    vim.api.nvim_set_current_win(panel.pane_win("right"))
    assert.equals(panel.pane_win("right"), panel.get_win())
  end)

  it("4.8g list_views with pane arg is pane-scoped", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("stack", "left"))
    panel.register_view(make_spec("console", "right"))
    assert.are.same({ "variables", "stack" }, panel.list_views("left"))
    assert.are.same({ "console" }, panel.list_views("right"))
  end)

  it("4.8h list_views returns fresh copies", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("L", "left"))
    panel.register_view(make_spec("R", "right"))
    local a = panel.list_views("left")
    local b = panel.list_views("left")
    assert.are_not.equal(a, b)
    table.insert(a, "X")
    assert.are.same({ "L" }, panel.list_views("left"))
  end)

  -- ── 5. Open/close lifecycle ────────────────────────────────────────────

  it("5.7a empty pane raises clear error at open", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("L", "left"))
    -- No right-pane view registered.
    local ok, err = pcall(panel.open)
    assert.is_false(ok)
    assert.is_truthy(err:match("pane %\"right%\" has zero registered"))
  end)

  it("5.7b close-as-unit closes both pane windows", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("L", "left"))
    panel.register_view(make_spec("R", "right"))
    panel.open()
    panel.close()
    assert.is_nil(panel.pane_win("left"))
    assert.is_nil(panel.pane_win("right"))
    assert.is_false(panel.is_open())
  end)

  it("5.7c half-close via :q closes the surviving pane", function()
    panel.setup({ layout = "split" })
    local blurred = {}
    panel.register_view(make_spec("L", "left",  { on_blur = function() blurred[#blurred+1] = "L" end }))
    panel.register_view(make_spec("R", "right", { on_blur = function() blurred[#blurred+1] = "R" end }))
    panel.open()
    -- Close the left pane window via direct API (simulates :q).
    local lw = panel.pane_win("left")
    vim.api.nvim_win_close(lw, true)
    -- WinClosed autocmd should fire synchronously inside the close.
    vim.wait(50)
    assert.is_false(panel.is_open())
    assert.is_nil(panel.pane_win("left"))
    assert.is_nil(panel.pane_win("right"))
    -- Both panes' on_blur invoked.
    table.sort(blurred)
    assert.are.same({ "L", "R" }, blurred)
  end)

  it("5.7d reopen restores last-active per pane", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("stack",     "left"))
    panel.register_view(make_spec("console",   "right"))
    panel.open()
    panel.show_view("stack")  -- left pane now on stack
    panel.close()
    panel.open()
    assert.equals("stack",   panel.pane_view("left"))
    assert.equals("console", panel.pane_view("right"))
  end)

  it("5.7e initial-view config via panes seeds both panes", function()
    panel.setup({ layout = "split", panes = { { "stack" }, { "console" } } })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("stack",     "left"))
    panel.register_view(make_spec("console",   "right"))
    panel.open()
    assert.equals("stack",   panel.pane_view("left"))
    assert.equals("console", panel.pane_view("right"))
  end)

  it("5.7f panes pane-mismatch raises at open", function()
    panel.setup({ layout = "split", panes = { { "console" }, { "variables" } } })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("console",   "right"))
    assert.has_error(function() panel.open() end)
  end)

  -- ── 6. Pane-scoped switching ───────────────────────────────────────────

  it("6.5a show_view in split focuses the owning pane", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("console",   "right"))
    panel.open()
    vim.api.nvim_set_current_win(panel.pane_win("left"))
    panel.show_view("console")
    assert.equals(panel.pane_win("right"), vim.api.nvim_get_current_win())
    assert.equals("console", panel.pane_view("right"))
    assert.equals("variables", panel.pane_view("left"))
  end)

  it("6.5b cycle_view only affects focused pane", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("stack",     "left"))
    panel.register_view(make_spec("console",   "right"))
    panel.open()
    vim.api.nvim_set_current_win(panel.pane_win("left"))
    panel.cycle_view("next")
    assert.equals("stack",   panel.pane_view("left"))
    assert.equals("console", panel.pane_view("right"))
  end)

  it("6.5c cycle_view from outside panes is a no-op", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("stack",     "left"))
    panel.register_view(make_spec("console",   "right"))
    panel.open()
    vim.cmd("topleft new")  -- focus an unrelated window
    panel.cycle_view("next")
    assert.equals("variables", panel.pane_view("left"))
    assert.equals("console",   panel.pane_view("right"))
  end)

  it("6.5d cycle_view wraps per pane", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("a", "left"))
    panel.register_view(make_spec("b", "left"))
    panel.register_view(make_spec("c", "right"))
    panel.open()
    vim.api.nvim_set_current_win(panel.pane_win("left"))
    panel.cycle_view("next")        -- a -> b
    panel.cycle_view("next")        -- b -> a (wrap)
    assert.equals("a", panel.pane_view("left"))
  end)

  it("6.5e show_view opens both panes when panel closed", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left"))
    panel.register_view(make_spec("console",   "right"))
    panel.show_view("console")
    assert.is_true(panel.is_open())
    assert.equals("console",   panel.pane_view("right"))
    assert.equals("variables", panel.pane_view("left"))
  end)

  -- ── 7. Session re-dispatch fans out ────────────────────────────────────

  it("7.3a both panes' mounted views receive events in registration order", function()
    panel.setup({ layout = "split" })
    local order_log = {}
    local non_bp = require("tests.helpers.non_bp_event_recorder")
    panel.register_view(make_spec("variables", "left",  {
      on_session_event = non_bp.skip_bp(function() order_log[#order_log+1] = "variables" end),
    }))
    panel.register_view(make_spec("console", "right", {
      on_session_event = non_bp.skip_bp(function() order_log[#order_log+1] = "console" end),
    }))
    panel.open()
    H.start_session("s1")
    H.init_session("s1")  -- fires session_started
    assert.are.same({ "variables", "console" }, order_log)
  end)

  it("7.3b unmounted views in either pane do not receive events", function()
    panel.setup({ layout = "split" })
    local mounted_log = {}
    local non_bp = require("tests.helpers.non_bp_event_recorder")
    panel.register_view(make_spec("variables", "left",  {
      on_session_event = non_bp.skip_bp(function() mounted_log[#mounted_log+1] = "variables" end),
    }))
    panel.register_view(make_spec("stack",     "left",  {
      on_session_event = non_bp.skip_bp(function() mounted_log[#mounted_log+1] = "stack" end),
    }))
    panel.register_view(make_spec("console",   "right", {
      on_session_event = non_bp.skip_bp(function() mounted_log[#mounted_log+1] = "console" end),
    }))
    panel.open()
    -- `stack` was registered but never activated, so should NOT be mounted.
    H.start_session("s1")
    H.init_session("s1")
    table.sort(mounted_log)
    assert.are.same({ "console", "variables" }, mounted_log)
  end)

  -- ── 9. Winbar (per-pane) ───────────────────────────────────────────────

  it("9.3a split-layout winbar is scoped per pane", function()
    panel.setup({ layout = "split" })
    panel.register_view(make_spec("variables", "left",  { name = "Variables" }))
    panel.register_view(make_spec("stack",     "left",  { name = "Stack" }))
    panel.register_view(make_spec("console",   "right", { name = "Console" }))
    panel.open()
    local lwb = vim.wo[panel.pane_win("left")].winbar
    local rwb = vim.wo[panel.pane_win("right")].winbar
    assert.is_truthy(lwb:find("Variables", 1, true))
    assert.is_truthy(lwb:find("Stack",     1, true))
    assert.is_falsy(lwb:find("Console", 1, true))
    assert.is_truthy(rwb:find("Console", 1, true))
    assert.is_falsy(rwb:find("Variables", 1, true))
  end)

  it("9.3b single layout winbar unchanged (all views in one switcher)", function()
    panel.setup({})
    panel.register_view(make_spec("variables", "left",  { name = "Variables" }))
    panel.register_view(make_spec("console",   "right", { name = "Console" }))
    panel.open()
    local wb = vim.wo[panel.pane_win("left")].winbar
    assert.is_truthy(wb:find("Variables", 1, true))
    assert.is_truthy(wb:find("Console",   1, true))
  end)
end)
