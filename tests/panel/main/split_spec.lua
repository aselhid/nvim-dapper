-- Tests for configurable indexed splits in nvim-dapper.panel.main.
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

---@return table spec
local function make_spec(id, hooks)
  hooks = hooks or {}
  return {
    id     = id,
    name   = hooks.name or id,
    render = hooks.render or function() end,
    on_mount   = hooks.on_mount,
    on_unmount = hooks.on_unmount,
    on_focus   = hooks.on_focus,
    on_blur    = hooks.on_blur,
    on_session_event = hooks.on_session_event,
  }
end

describe("panel.main configurable splits", function()
  before_each(function()
    H.reset()
    H.setup()
    panel = reload_panel()
  end)

  after_each(function()
    pcall(function() panel._reset() end)
    H.teardown()
  end)

  -- ── 1. Config validation ───────────────────────────────────────────────

  it("1.1 omitted splits keeps one split with all registered views", function()
    panel.setup({})
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("console"))
    panel.open()
    assert.is_truthy(panel.split_win(1))
    assert.is_nil(panel.split_win(2))
    assert.are.same({ "variables", "console" }, panel.list_views(1))
  end)

  it("1.1 view shorthand normalizes to a split view list with deferred resolution", function()
    panel.setup({ splits = { { view = "console" } } })
    assert.are.same({ "console" }, panel.list_views(1))
    panel.register_view(make_spec("console"))
    panel.open()
    assert.equals("console", panel.split_view(1))
  end)

  it("1.2 rejects invalid split definitions", function()
    assert.has_error(function() panel.setup({ splits = {} }) end)
    assert.has_error(function() panel.setup({ splits = { { views = {} } } }) end)
    assert.has_error(function() panel.setup({ splits = { { views = { "a", 42 } } } }) end)
    assert.has_error(function() panel.setup({ splits = { { view = "a" }, { views = { "a" } } } }) end)
    assert.has_error(function() panel.setup({ splits = { { view = "a", extra = true } } }) end)
    assert.has_error(function() panel.setup({ splits = { { view = "a", views = { "b" } } } }) end)
  end)

  it("1.3 rejects legacy layout and panes options with migration errors", function()
    assert.has_error(function() panel.setup({ layout = "split" }) end)
    assert.has_error(function() panel.setup({ panes = { { "variables" } } }) end)
  end)

  it("1.4 validates split size grammar", function()
    assert.has_no.errors(function() panel.setup({ splits = { { view = "a", size = 10 } } }) end)
    panel._reset()
    assert.has_no.errors(function() panel.setup({ splits = { { view = "a", size = "45%" } } }) end)
    for _, size in ipairs({ 0, -1, 0.45, 2.5, "0%", "-1%", "45", "x%", true }) do
      panel._reset()
      assert.has_error(function() panel.setup({ splits = { { view = "a", size = size } } }) end)
    end
  end)

  it("1.5 unresolved configured view raises at open and leaves panel closed", function()
    panel.setup({ splits = { { view = "missing" } } })
    assert.has_error(function() panel.open() end)
    assert.is_false(panel.is_open())
  end)

  -- ── 2. Indexed split state ─────────────────────────────────────────────

  it("2.2 register_view rejects layout ownership fields", function()
    panel.setup({})
    assert.has_error(function()
      local spec = make_spec("a")
      spec.pane = "left"
      panel.register_view(spec)
    end)
    assert.has_error(function()
      local spec = make_spec("b")
      spec.split = 1
      panel.register_view(spec)
    end)
  end)

  it("2.3 indexed accessors expose split windows and active views", function()
    panel.setup({ splits = { { view = "variables" }, { view = "console" } } })
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("console"))
    panel.open()
    assert.equals("variables", panel.split_view(1))
    assert.equals("console", panel.split_view(2))
    assert.is_truthy(panel.split_win(1))
    assert.is_truthy(panel.split_win(2))
    assert.are_not.equal(panel.split_win(1), panel.split_win(2))
  end)

  it("2.4 list_views is split-scoped with an index and validates the index", function()
    panel.setup({ splits = {
      { views = { "variables", "stack" } },
      { view = "console" },
    } })
    assert.are.same({ "variables", "stack" }, panel.list_views(1))
    assert.are.same({ "console" }, panel.list_views(2))
    assert.has_error(function() panel.list_views(0) end)
    assert.has_error(function() panel.list_views("left") end)
  end)

  it("2.4 current_view and get_win follow focused split with outside fallback", function()
    panel.setup({ splits = { { view = "variables" }, { view = "console" } } })
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("console"))
    panel.open()
    vim.api.nvim_set_current_win(panel.split_win(2))
    assert.equals("console", panel.current_view())
    assert.equals(panel.split_win(2), panel.get_win())
    vim.cmd("topleft new")
    assert.equals("variables", panel.current_view())
    assert.equals(panel.split_win(1), panel.get_win())
  end)

  it("2.5 is_panel_win recognizes open splits and rejects source and closed windows", function()
    panel.setup({ splits = {
      { view = "variables" },
      { view = "stack" },
      { view = "console" },
    } })
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("stack"))
    panel.register_view(make_spec("console"))
    panel.open()

    local split_wins = {
      panel.split_win(1),
      panel.split_win(2),
      panel.split_win(3),
    }
    vim.cmd("topleft new")
    local source_win = vim.api.nvim_get_current_win()

    for _, win in ipairs(split_wins) do
      assert.is_true(panel.is_panel_win(win))
    end
    assert.is_false(panel.is_panel_win(source_win))

    panel.close()
    for _, win in ipairs(split_wins) do
      assert.is_false(panel.is_panel_win(win))
    end
  end)

  -- ── 3. Split window layout ─────────────────────────────────────────────

  it("3.1 creates N flat sibling splits left-to-right for bottom placement", function()
    panel.setup({ placement = "bottom", height = 10, splits = {
      { view = "a" }, { view = "b" }, { view = "c" },
    } })
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    panel.register_view(make_spec("c"))
    panel.open()
    local p1 = vim.api.nvim_win_get_position(panel.split_win(1))
    local p2 = vim.api.nvim_win_get_position(panel.split_win(2))
    local p3 = vim.api.nvim_win_get_position(panel.split_win(3))
    assert.is_true(p1[2] < p2[2] and p2[2] < p3[2])
  end)

  it("3.2 creates top-to-bottom splits for right placement", function()
    panel.setup({ placement = "right", width = 30, splits = {
      { view = "a" }, { view = "b" },
    } })
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    panel.open()
    local p1 = vim.api.nvim_win_get_position(panel.split_win(1))
    local p2 = vim.api.nvim_win_get_position(panel.split_win(2))
    assert.is_true(p1[1] < p2[1])
  end)

  it("3.3 applies integer, percent, and omitted split sizes", function()
    panel.setup({ placement = "bottom", height = 10, splits = {
      { view = "a", size = 20 },
      { view = "b", size = "25%" },
      { view = "c" },
    } })
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    panel.register_view(make_spec("c"))
    panel.open()
    assert.equals(20, vim.api.nvim_win_get_width(panel.split_win(1)))
    assert.is_true(vim.api.nvim_win_get_width(panel.split_win(2)) > 0)
    assert.is_true(vim.api.nvim_win_get_width(panel.split_win(3)) > 0)
  end)

  it("3.4 oversized layout raises and leaves no panel windows open", function()
    panel.setup({ placement = "bottom", height = 10, splits = {
      { view = "a", size = 9999 },
      { view = "b" },
    } })
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    assert.has_error(function() panel.open() end)
    assert.is_false(panel.is_open())
  end)

  it("3.5 applies common window-local options to every split", function()
    panel.setup({ splits = { { view = "a" }, { view = "b" } } })
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    panel.open()
    for i = 1, 2 do
      local w = panel.split_win(i)
      assert.equals("no", vim.wo[w].signcolumn)
      assert.is_false(vim.wo[w].number)
      assert.is_false(vim.wo[w].relativenumber)
      assert.is_true(vim.wo[w].cursorline)
    end
  end)

  -- ── 4. Switching, winbar, lifecycle ────────────────────────────────────

  it("4.1 close and user-closing one split close the panel as a unit", function()
    panel.setup({ splits = { { view = "a" }, { view = "b" } } })
    local blurred = {}
    panel.register_view(make_spec("a", { on_blur = function() blurred[#blurred + 1] = "a" end }))
    panel.register_view(make_spec("b", { on_blur = function() blurred[#blurred + 1] = "b" end }))
    panel.open()
    vim.api.nvim_win_close(panel.split_win(1), true)
    vim.wait(50)
    assert.is_false(panel.is_open())
    table.sort(blurred)
    assert.are.same({ "a", "b" }, blurred)
  end)

  it("4.1b closing a non-panel window does not clear panel split ownership", function()
    panel.setup({ splits = {
      { view = "variables" },
      { view = "stack" },
      { view = "console" },
    } })
    for _, id in ipairs({ "variables", "stack", "console" }) do
      panel.register_view(make_spec(id))
    end
    panel.open()
    local initial_wins = { panel.split_win(1), panel.split_win(2), panel.split_win(3) }

    vim.cmd("topleft new")
    local source_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_close(source_win, true)
    vim.wait(50)

    assert.is_true(panel.is_open())
    assert.are.same(initial_wins, { panel.split_win(1), panel.split_win(2), panel.split_win(3) })
    for _, win in ipairs(initial_wins) do
      assert.is_true(panel.is_panel_win(win))
    end
  end)

  it("4.2 show_view focuses and switches only the owning split", function()
    panel.setup({ splits = {
      { views = { "variables", "stack" } },
      { view = "console" },
    } })
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("stack"))
    panel.register_view(make_spec("console"))
    panel.open()
    panel.show_view("stack")
    assert.equals("stack", panel.split_view(1))
    assert.equals("console", panel.split_view(2))
    panel.show_view("console")
    assert.equals(panel.split_win(2), vim.api.nvim_get_current_win())
  end)

  it("4.3 cycle_view cycles only within the focused split and no-ops outside", function()
    panel.setup({ splits = {
      { views = { "variables", "stack" } },
      { view = "console" },
    } })
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("stack"))
    panel.register_view(make_spec("console"))
    panel.open()
    vim.api.nvim_set_current_win(panel.split_win(1))
    panel.cycle_view("next")
    assert.equals("stack", panel.split_view(1))
    assert.equals("console", panel.split_view(2))
    vim.cmd("topleft new")
    panel.cycle_view("next")
    assert.equals("stack", panel.split_view(1))
  end)

  it("4.3b cycle_view works from each focused split immediately after open", function()
    panel.setup({ splits = {
      { views = { "variables", "stack" } },
      { views = { "watches", "console" } },
    } })
    for _, id in ipairs({ "variables", "stack", "watches", "console" }) do
      panel.register_view(make_spec(id))
    end
    panel.open()
    local initial_wins = { panel.split_win(1), panel.split_win(2) }

    vim.api.nvim_set_current_win(panel.split_win(1))
    panel.cycle_view("next")
    assert.equals("stack", panel.split_view(1))
    assert.equals("watches", panel.split_view(2))

    vim.api.nvim_set_current_win(panel.split_win(2))
    panel.cycle_view("next")
    assert.equals("stack", panel.split_view(1))
    assert.equals("console", panel.split_view(2))
    assert.are.same(initial_wins, { panel.split_win(1), panel.split_win(2) })
  end)

  it("4.3c initial on_focus in every split sees the original source window", function()
    local focused = {}
    panel.setup({ splits = {
      { view = "variables" },
      { view = "stack" },
      { view = "console" },
    } })
    for _, id in ipairs({ "variables", "stack", "console" }) do
      panel.register_view(make_spec(id, {
        on_focus = function(_buf, ctx)
          focused[id] = {
            prev_win = vim.fn.win_getid(vim.fn.winnr("#")),
            split_id = ctx.split_id,
            win = ctx.win,
          }
        end,
      }))
    end

    vim.cmd("topleft new")
    local source_win = vim.api.nvim_get_current_win()
    panel.open()

    for split, id in ipairs({ "variables", "stack", "console" }) do
      assert.equals(source_win, focused[id].prev_win)
      assert.equals(split, focused[id].split_id)
      assert.equals(panel.split_win(split), focused[id].win)
    end
  end)

  it("4.3d reopening/focusing from any split does not create another panel region", function()
    panel.setup({ splits = {
      { view = "variables" },
      { view = "stack" },
      { view = "console" },
    } })
    for _, id in ipairs({ "variables", "stack", "console" }) do
      panel.register_view(make_spec(id))
    end
    panel.open()
    local initial_wins = { panel.split_win(1), panel.split_win(2), panel.split_win(3) }

    for split = 1, 3 do
      vim.api.nvim_set_current_win(initial_wins[split])
      panel.open()
      assert.equals(initial_wins[split], vim.api.nvim_get_current_win())
      assert.are.same(initial_wins, { panel.split_win(1), panel.split_win(2), panel.split_win(3) })
    end
  end)

  it("4.3e mouse-like focus into an active split refreshes focus context", function()
    local focused = {}
    panel.setup({ splits = {
      { view = "variables" },
      { view = "stack" },
      { view = "console" },
    } })
    for _, id in ipairs({ "variables", "stack", "console" }) do
      panel.register_view(make_spec(id, {
        on_focus = function(_buf, ctx)
          focused[#focused + 1] = {
            id = id,
            prev_win = vim.fn.win_getid(vim.fn.winnr("#")),
            split_id = ctx.split_id,
            win = ctx.win,
          }
        end,
      }))
    end
    panel.open()
    focused = {}

    vim.cmd("topleft new")
    local source_win = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(panel.split_win(2))

    assert.equals(1, #focused)
    assert.equals("stack", focused[1].id)
    assert.equals(source_win, focused[1].prev_win)
    assert.equals(2, focused[1].split_id)
    assert.equals(panel.split_win(2), focused[1].win)
  end)

  it("4.4 reopens with each split's last-active view", function()
    panel.setup({ splits = {
      { views = { "variables", "stack" } },
      { views = { "watches", "console" } },
    } })
    for _, id in ipairs({ "variables", "stack", "watches", "console" }) do
      panel.register_view(make_spec(id))
    end
    panel.open()
    panel.show_view("stack")
    panel.show_view("console")
    panel.close()
    panel.open()
    assert.equals("stack", panel.split_view(1))
    assert.equals("console", panel.split_view(2))
  end)

  it("4.5 winbar is scoped per split and click switches only that split", function()
    panel.setup({ splits = {
      { views = { "a", "b", "c" } },
      { view = "x" },
    } })
    for _, id in ipairs({ "a", "b", "c", "x" }) do
      panel.register_view(make_spec(id, { name = id:upper() }))
    end
    panel.open()
    local wb1 = vim.wo[panel.split_win(1)].winbar
    local wb2 = vim.wo[panel.split_win(2)].winbar
    assert.is_truthy(wb1:find("A", 1, true))
    assert.is_truthy(wb1:find("B", 1, true))
    assert.is_falsy(wb1:find(" X ", 1, true))
    assert.is_truthy(wb2:find(" X ", 1, true))
    panel._winbar_click(2, 1, "l", "")
    assert.equals("b", panel.split_view(1))
    assert.equals("x", panel.split_view(2))
  end)

  it("4.6 lifecycle context exposes split_id and active split window", function()
    panel.setup({ splits = { { view = "a" }, { view = "b" } } })
    local seen
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b", {
      on_focus = function(_, ctx) seen = { win = ctx.win, split_id = ctx.split_id } end,
    }))
    panel.open()
    assert.equals(panel.split_win(2), seen.win)
    assert.equals(2, seen.split_id)
  end)
end)
