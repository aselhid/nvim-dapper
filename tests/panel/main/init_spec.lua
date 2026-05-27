-- Unit tests for nvim-dapper.panel.main.
-- Run with:
--   nvim --headless -u tests/minimal_init.lua \
--     -c "lua require('plenary.test_harness').test_directory('tests/panel/main/', { sequential = true })" \
--     -c "qa!"

local H = require("tests.session.mock_adapter")
local non_bp = require("tests.helpers.non_bp_event_recorder")

local function reload_panel()
  package.loaded["nvim-dapper.panel.main"] = nil
  package.loaded["nvim-dapper.panel.main.placement"] = nil
  return require("nvim-dapper.panel.main")
end

local panel

---@return table  spec
local function make_spec(id, name, hooks)
  hooks = hooks or {}
  return {
    id     = id,
    name   = name or id,
    render = hooks.render or function() end,
    on_mount   = hooks.on_mount,
    on_unmount = hooks.on_unmount,
    on_focus   = hooks.on_focus,
    on_blur    = hooks.on_blur,
    on_session_event = hooks.on_session_event,
  }
end

describe("panel.main", function()
  before_each(function()
    H.reset()
    H.setup()
    panel = reload_panel()
    panel.setup({})
  end)

  after_each(function()
    pcall(function() panel._reset() end)
    H.teardown()
  end)

  -- ── 12.2 Window / placement ─────────────────────────────────────────────

  it("12.2.1 open creates one window; close clears get_win()", function()
    panel.register_view(make_spec("a"))
    panel.open()
    assert.is_true(panel.is_open())
    assert.is_truthy(panel.get_win())
    assert.is_true(vim.api.nvim_win_is_valid(panel.get_win()))
    panel.close()
    assert.is_nil(panel.get_win())
    assert.is_false(panel.is_open())
  end)

  it("12.2.2 placement applies winfix* / border", function()
    panel._reset(); panel.setup({ placement = "right", width = 30 })
    panel.register_view(make_spec("a"))
    panel.open()
    assert.is_true(vim.wo[panel.get_win()].winfixwidth)
    panel.close()

    panel._reset(); panel.setup({ placement = "bottom", height = 8 })
    panel.register_view(make_spec("a"))
    panel.open()
    assert.is_true(vim.wo[panel.get_win()].winfixheight)
    panel.close()

    panel._reset(); panel.setup({ placement = "float" })
    panel.register_view(make_spec("a"))
    panel.open()
    local cfg = vim.api.nvim_win_get_config(panel.get_win())
    assert.equals("editor", cfg.relative)
    -- border can come back as string or table; both are acceptable.
    assert.is_truthy(cfg.border)
    panel.close()
  end)

  it("12.2.3 unknown placement raises at setup", function()
    panel._reset()
    assert.has_error(function() panel.setup({ placement = "left" }) end)
  end)

  it("12.2.4 window options applied uniformly", function()
    panel.register_view(make_spec("a"))
    panel.open()
    local w = panel.get_win()
    assert.equals("no", vim.wo[w].signcolumn)
    assert.is_false(vim.wo[w].number)
    assert.is_false(vim.wo[w].relativenumber)
    assert.is_true(vim.wo[w].cursorline)
  end)

  it("12.2.5 open with zero views raises and creates no window", function()
    assert.has_error(function() panel.open() end)
    assert.is_nil(panel.get_win())
  end)

  it("12.2.6 first-open buffer attachment shows rendered content", function()
    local rendered_at_mount = false
    panel.register_view(make_spec("a", "A", {
      on_mount = function(buf)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "MOUNTED" })
      end,
      render = function(buf)
        rendered_at_mount = true
        local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        if lines[1] == "MOUNTED" then
          vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "RENDERED" })
        end
      end,
    }))
    panel.open()
    assert.is_true(rendered_at_mount)
    local w = panel.get_win()
    local buf = vim.api.nvim_win_get_buf(w)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("RENDERED", lines[1])
  end)

  it("12.2.7 non-positive geometry raises", function()
    panel._reset()
    assert.has_error(function() panel.setup({ height = 0 }) end)
    panel._reset()
    assert.has_error(function() panel.setup({ width = -1 }) end)
  end)

  -- ── 12.3 Registration ──────────────────────────────────────────────────

  it("12.3.1 insertion order is preserved", function()
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    assert.are.same({ "a", "b" }, panel.list_views())
  end)

  it("12.3.2 duplicate id raises", function()
    panel.register_view(make_spec("a"))
    assert.has_error(function() panel.register_view(make_spec("a")) end)
  end)

  it("12.3.3 missing required field raises", function()
    assert.has_error(function() panel.register_view({ name = "X", render = function() end }) end)
    assert.has_error(function() panel.register_view({ id = "x", render = function() end }) end)
    assert.has_error(function() panel.register_view({ id = "x", name = "X" }) end)
  end)

  it("12.3.4 only-required-fields registration activates fine", function()
    panel.register_view(make_spec("a"))
    panel.open()
    assert.equals("a", panel.current_view())
  end)

  -- ── 12.4 Mount-on-first-focus ──────────────────────────────────────────

  it("12.4.1 registration alone does not mount", function()
    local mount_count = 0
    panel.register_view(make_spec("a", "A", {
      on_mount = function() mount_count = mount_count + 1 end,
    }))
    assert.equals(0, mount_count)
  end)

  it("12.4.2 first activation runs callbacks in order", function()
    local order = {}
    panel.register_view(make_spec("a", "A", {
      on_mount = function() order[#order + 1] = "mount" end,
      render   = function() order[#order + 1] = "render" end,
      on_focus = function() order[#order + 1] = "focus" end,
    }))
    panel.open()
    assert.are.same({ "mount", "render", "focus" }, order)
  end)

  it("12.4.3 second activation does not re-mount", function()
    local mounts = 0
    local first_buf
    panel.register_view(make_spec("a", "A", {
      on_mount = function(buf) mounts = mounts + 1; first_buf = buf end,
    }))
    panel.register_view(make_spec("b"))
    panel.open()
    panel.show_view("b")
    panel.show_view("a")
    assert.equals(1, mounts)
    -- Buffer identity preserved.
    assert.equals(first_buf, vim.api.nvim_win_get_buf(panel.get_win()))
  end)

  -- ── 12.5 View switching ────────────────────────────────────────────────

  it("12.5.1 buffer contents persist across A→B→A", function()
    panel.register_view(make_spec("a", "A", {
      render = function(buf)
        if vim.api.nvim_buf_line_count(buf) <= 1
           and (vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] or "") == "" then
          vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "AAA" })
        end
      end,
    }))
    panel.register_view(make_spec("b"))
    panel.open()
    local a_buf = vim.api.nvim_win_get_buf(panel.get_win())
    panel.show_view("b")
    panel.show_view("a")
    assert.equals(a_buf, vim.api.nvim_win_get_buf(panel.get_win()))
    assert.equals("AAA", vim.api.nvim_buf_get_lines(a_buf, 0, -1, false)[1])
  end)

  it("12.5.2 show_view of active view is a no-op", function()
    local blurs, focuses = 0, 0
    panel.register_view(make_spec("a", "A", {
      on_blur  = function() blurs = blurs + 1 end,
      on_focus = function() focuses = focuses + 1 end,
    }))
    panel.open()
    focuses = 0; blurs = 0
    panel.show_view("a")
    assert.equals(0, blurs)
    assert.equals(0, focuses)
  end)

  it("12.5.3 show_view of unknown raises", function()
    panel.register_view(make_spec("a"))
    panel.open()
    assert.has_error(function() panel.show_view("nope") end)
    assert.equals("a", panel.current_view())
  end)

  it("12.5.4 cycle_view wraps", function()
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    panel.register_view(make_spec("c"))
    panel.open()
    panel.show_view("c")
    panel.cycle_view("next")
    assert.equals("a", panel.current_view())
    panel.cycle_view("prev")
    assert.equals("c", panel.current_view())
  end)

  it("12.5.5 cycle with zero views is a no-op", function()
    assert.has_no.errors(function() panel.cycle_view("next") end)
  end)

  it("12.5.6 cycle with one view is a no-op (no blur/focus)", function()
    local blurs, focuses = 0, 0
    panel.register_view(make_spec("a", "A", {
      on_blur  = function() blurs = blurs + 1 end,
      on_focus = function() focuses = focuses + 1 end,
    }))
    panel.open()
    focuses = 0; blurs = 0
    panel.cycle_view("next")
    assert.equals(0, blurs)
    assert.equals(0, focuses)
  end)

  it("12.5.7 show_view on a closed panel opens it", function()
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    panel.show_view("b")
    assert.is_true(panel.is_open())
    assert.equals("b", panel.current_view())
  end)

  it("12.5.8 invalid cycle direction raises", function()
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    assert.has_error(function() panel.cycle_view("forward") end)
    assert.has_error(function() panel.cycle_view(nil) end)
    assert.has_error(function() panel.cycle_view(42) end)
  end)

  it("12.5.9 ctx.win is nil after on_blur returns and before next view's mount/focus", function()
    local observed_a_win_in_b_mount
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b", "B", {
      on_mount = function()
        observed_a_win_in_b_mount = panel._ctxs()["a"].win
      end,
    }))
    panel.open()  -- activates a
    panel.show_view("b")
    assert.is_nil(observed_a_win_in_b_mount)
  end)

  -- ── 12.6 Commands ──────────────────────────────────────────────────────

  it("12.6.1 :DebugPanel opens; second invocation focuses", function()
    panel.register_view(make_spec("a"))
    vim.cmd("DebugPanel")
    local w = panel.get_win()
    assert.is_truthy(w)
    -- Move to another window then re-invoke.
    vim.cmd("new")
    local other = vim.api.nvim_get_current_win()
    assert.are_not.equal(other, w)
    vim.cmd("DebugPanel")
    assert.equals(w, vim.api.nvim_get_current_win())
  end)

  it("12.6.2 :DebugPanelToggle alternates", function()
    panel.register_view(make_spec("a"))
    vim.cmd("DebugPanelToggle")
    assert.is_true(panel.is_open())
    vim.cmd("DebugPanelToggle")
    assert.is_false(panel.is_open())
  end)

  it("12.6.3 :DebugPanelClose is a no-op when closed", function()
    panel.register_view(make_spec("a"))
    assert.has_no.errors(function() vim.cmd("DebugPanelClose") end)
  end)

  it("12.6.4 :DebugView completion enumerates ids", function()
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    local comp = vim.fn.getcompletion("DebugView ", "cmdline")
    table.sort(comp)
    assert.are.same({ "a", "b" }, comp)
  end)

  it("12.6.5 :DebugView with unknown id prints error and keeps current view", function()
    panel.register_view(make_spec("a"))
    panel.open()
    local notified = nil
    local orig = vim.notify
    vim.notify = function(msg, level) notified = { msg = msg, level = level } end
    vim.cmd("DebugView nonexistent")
    vim.notify = orig
    assert.is_truthy(notified)
    assert.equals("a", panel.current_view())
  end)

  -- ── 12.7 Winbar ────────────────────────────────────────────────────────

  it("12.7.1 winbar contains all view names with active group", function()
    panel.register_view(make_spec("a", "Alpha"))
    panel.register_view(make_spec("b", "Beta"))
    panel.register_view(make_spec("c", "Gamma"))
    panel.open()
    panel.show_view("b")
    local wb = vim.wo[panel.get_win()].winbar
    assert.is_truthy(wb:find("Alpha", 1, true))
    assert.is_truthy(wb:find("Beta", 1, true))
    assert.is_truthy(wb:find("Gamma", 1, true))
    -- Active highlight immediately precedes the active name.
    assert.is_truthy(wb:find("%%#DapperPanelActiveView# Beta "))
    assert.is_truthy(wb:find("%%#DapperPanelInactiveView# Alpha "))
    assert.is_truthy(wb:find("%%#DapperPanelInactiveView# Gamma "))
  end)

  it("12.7.2 winbar is updated by the time on_focus returns", function()
    local wb_at_focus
    panel.register_view(make_spec("a", "A"))
    panel.register_view(make_spec("b", "B", {
      on_focus = function() wb_at_focus = vim.wo[panel.get_win()].winbar end,
    }))
    panel.open()
    panel.show_view("b")
    assert.is_truthy(wb_at_focus)
    assert.is_truthy(wb_at_focus:find("%%#DapperPanelActiveView# B "))
  end)

  it("12.7.3 default highlight links installed", function()
    local active = vim.api.nvim_get_hl(0, { name = "DapperPanelActiveView", link = true })
    assert.equals("Title", active.link)
    local inactive = vim.api.nvim_get_hl(0, { name = "DapperPanelInactiveView", link = true })
    assert.equals("Comment", inactive.link)
  end)

  it("12.7.4 winbar embeds per-view click handlers with 1-based minwid", function()
    panel.register_view(make_spec("a", "Alpha"))
    panel.register_view(make_spec("b", "Beta"))
    panel.register_view(make_spec("c", "Gamma"))
    panel.open()
    local wb = vim.wo[panel.get_win()].winbar
    -- plain=true searches for literal substrings; %1@ is the raw winbar format token.
    assert.is_truthy(wb:find("%1@", 1, true), "view 1 should have minwid 1")
    assert.is_truthy(wb:find("%2@", 1, true), "view 2 should have minwid 2")
    assert.is_truthy(wb:find("%3@", 1, true), "view 3 should have minwid 3")
    assert.is_truthy(wb:find("_winbar_click", 1, true), "click handler name should appear")
    assert.is_truthy(wb:find("%X", 1, true), "click regions should be closed with %X")
  end)

  it("12.7.5 _winbar_click switches to the view at the given 1-based index", function()
    panel.register_view(make_spec("a", "Alpha"))
    panel.register_view(make_spec("b", "Beta"))
    panel.register_view(make_spec("c", "Gamma"))
    panel.open()
    assert.equal("a", panel.current_view())
    panel._winbar_click(2, 1, "l", "")
    assert.equal("b", panel.current_view())
    panel._winbar_click(3, 1, "l", "")
    assert.equal("c", panel.current_view())
    panel._winbar_click(1, 1, "l", "")
    assert.equal("a", panel.current_view())
  end)

  -- ── 12.8 Session-event re-dispatch ─────────────────────────────────────

  it("12.8.1 mounted views receive events in registration order", function()
    local seen = {}
    local function record(_, ev, view_id)
      seen[#seen + 1] = view_id .. ":" .. ev.kind
    end
    panel.register_view(make_spec("a", "A", {
      on_session_event = non_bp.skip_bp(function(buf, ev) record(buf, ev, "a") end),
    }))
    panel.register_view(make_spec("b", "B", {
      on_session_event = non_bp.skip_bp(function(buf, ev) record(buf, ev, "b") end),
    }))
    panel.open()             -- mounts a
    panel.show_view("b")     -- mounts b
    H.start_session("s1")
    H.init_session("s1")     -- fires session_started
    assert.are.same({ "a:session_started", "b:session_started" }, seen)
  end)

  it("12.8.2 unmounted view does not receive events", function()
    local seen_b = false
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b", "B", {
      on_session_event = function() seen_b = true end,
    }))
    panel.open()  -- mounts only a
    H.start_session("s1"); H.init_session("s1")
    assert.is_false(seen_b)
  end)

  it("12.8.3 view panic does not block peers", function()
    local b_called = false
    local notified
    panel.register_view(make_spec("a", "A", {
      on_session_event = function() error("kaboom") end,
    }))
    panel.register_view(make_spec("b", "B", {
      on_session_event = function() b_called = true end,
    }))
    panel.open(); panel.show_view("b")
    local orig = vim.notify
    vim.notify = function(msg, _) notified = msg end
    H.start_session("s1"); H.init_session("s1")
    vim.notify = orig
    assert.is_true(b_called)
    assert.is_truthy(notified and notified:find("\"a\""))
  end)

  it("12.8.4 repeated setup does not stack subscriptions", function()
    local n = 0
    panel.register_view(make_spec("a", "A", {
      on_session_event = non_bp.skip_bp(function(_, _ev)
        n = n + 1
      end),
    }))
    panel.open()
    panel.setup({}); panel.setup({})  -- repeated, should remain one sub
    H.start_session("s1"); H.init_session("s1")
    assert.equals(1, n)
  end)

  it("12.8.5 session_terminated does not mutate view buffers", function()
    panel.register_view(make_spec("a", "A", {
      render = function(buf)
        if (vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1] or "") == "" then
          vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "CONTENT" })
        end
      end,
    }))
    panel.open()
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    H.start_session("s1"); H.init_session("s1")
    H.terminate("s1"); H.flush_timers()
    assert.equals("CONTENT", vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1])
  end)

  it("12.8.6 snapshot iteration: mid-dispatch register_view does not crash", function()
    local a_calls = 0
    panel.register_view(make_spec("a", "A", {
      on_session_event = non_bp.skip_bp(function(_, _ev)
        a_calls = a_calls + 1
        if a_calls == 1 then
          panel.register_view(make_spec("z"))
        end
      end),
    }))
    panel.open()
    assert.has_no.errors(function()
      H.start_session("s1"); H.init_session("s1")
    end)
    assert.equals(1, a_calls)
  end)

  -- ── 12.9 Auto-open ─────────────────────────────────────────────────────

  it("12.9.1 default does not auto-open", function()
    panel.register_view(make_spec("a"))
    H.start_session("s1"); H.init_session("s1")
    assert.is_false(panel.is_open())
  end)

  it("12.9.2 auto_open opens to first view", function()
    panel._reset(); panel.setup({ auto_open = true })
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    H.start_session("s1"); H.init_session("s1")
    assert.is_true(panel.is_open())
    assert.equals("a", panel.current_view())
  end)

  it("12.9.3 auto_open with prior active view opens to last-active", function()
    panel._reset(); panel.setup({ auto_open = true })
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    panel.open(); panel.show_view("b"); panel.close()
    H.start_session("s1"); H.init_session("s1")
    assert.equals("b", panel.current_view())
  end)

  it("12.9.4 auto_open while open does not re-mount", function()
    local mounts = 0
    panel._reset(); panel.setup({ auto_open = true })
    panel.register_view(make_spec("a", "A", { on_mount = function() mounts = mounts + 1 end }))
    panel.open()
    assert.equals(1, mounts)
    local w = panel.get_win()
    H.start_session("s1"); H.init_session("s1")
    assert.equals(w, panel.get_win())
    assert.equals(1, mounts)
  end)

  it("12.9.5 auto_open with zero views does not raise", function()
    panel._reset(); panel.setup({ auto_open = true })
    assert.has_no.errors(function()
      H.start_session("s1"); H.init_session("s1")
    end)
    assert.is_false(panel.is_open())
  end)

  it("12.9.6 last_active_id survives session_terminated", function()
    panel._reset(); panel.setup({ auto_open = true })
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    panel.open(); panel.show_view("b")
    H.start_session("s1"); H.init_session("s1")
    H.terminate("s1"); H.flush_timers()
    panel.close()
    H.start_session("s2"); H.init_session("s2")
    assert.equals("b", panel.current_view())
  end)

  it("12.9.7 auto-open honours configured split view", function()
    panel._reset(); panel.setup({ splits = { { view = "X" } }, auto_open = true })
    panel.register_view(make_spec("X", "Xname"))
    H.start_session("s1"); H.init_session("s1")
    assert.is_true(panel.is_open())
    assert.equals("X", panel.current_view())
  end)

  -- ── 12.10 Split config validation ──────────────────────────────────────

  it("12.10.1 splits = nil succeeds", function()
    panel._reset()
    assert.has_no.errors(function() panel.setup({ splits = nil }) end)
  end)

  it("12.10.2 view shorthand resolves at first open without warning", function()
    panel._reset(); panel.setup({ splits = { { view = "v" } } })
    panel.register_view(make_spec("v"))
    local notified
    local orig = vim.notify
    vim.notify = function(msg) notified = msg end
    panel.open()
    vim.notify = orig
    assert.equals("v", panel.current_view())
    assert.is_nil(notified)
  end)

  it("12.10.3 legacy panes are rejected", function()
    panel._reset()
    assert.has_error(function() panel.setup({ panes = { { "a" }, { "b" } } }) end)
  end)

  it("12.10.4 legacy layout is rejected", function()
    panel._reset()
    assert.has_error(function() panel.setup({ layout = "split" }) end)
  end)

  it("12.10.5 unresolved split view raises at open without fallback", function()
    panel._reset(); panel.setup({ splits = { { view = "missing" } } })
    panel.register_view(make_spec("a"))
    assert.has_error(function() panel.open() end)
    assert.is_false(panel.is_open())
  end)

  it("12.10.6 split config survives a failed zero-views open", function()
    panel._reset(); panel.setup({ splits = { { view = "v" } } })
    assert.has_error(function() panel.open() end)
    panel.register_view(make_spec("v"))
    local notified
    local orig = vim.notify
    vim.notify = function(msg) notified = msg end
    panel.open()
    vim.notify = orig
    assert.equals("v", panel.current_view())
    assert.is_nil(notified)
  end)

  -- ── 12.11 Context ──────────────────────────────────────────────────────

  it("12.11.1 ctx is the same table across callbacks", function()
    local seen = {}
    panel.register_view(make_spec("a", "A", {
      on_mount = function(_, ctx) seen.mount = ctx end,
      on_focus = function(_, ctx) seen[#seen + 1] = ctx end,
      on_blur  = function(_, ctx) seen.blur = ctx end,
    }))
    panel.register_view(make_spec("b"))
    panel.open()             -- mount + focus a
    panel.show_view("b")     -- blur a
    panel.show_view("a")     -- focus a again
    assert.is_truthy(seen.mount)
    assert.equals(seen.mount, seen.blur)
    assert.equals(seen.mount, seen[1])
    assert.equals(seen.mount, seen[2])
  end)

  it("12.11.2 ctx.win is set during focus and nil after blur", function()
    local ctx_a
    panel.register_view(make_spec("a", "A", {
      on_focus = function(_, ctx) ctx_a = ctx end,
    }))
    panel.register_view(make_spec("b"))
    panel.open()
    assert.equals(panel.get_win(), ctx_a.win)
    panel.show_view("b")
    assert.is_nil(ctx_a.win)
  end)

  it("12.11.3 ctx.session is the session module", function()
    panel.register_view(make_spec("a"))
    local sess = panel._ctxs()["a"].session
    assert.equals(require("nvim-dapper.session"), sess)
  end)

  -- ── 12.12 Redraw request ───────────────────────────────────────────────

  it("12.12.1 request_redraw on active view is synchronous", function()
    local renders = 0
    panel.register_view(make_spec("a", "A", { render = function() renders = renders + 1 end }))
    panel.open()
    renders = 0
    panel.request_redraw("a")
    assert.equals(1, renders)
  end)

  it("12.12.2 request_redraw on inactive mounted defers to next activation", function()
    local a_renders = 0
    panel.register_view(make_spec("a", "A", { render = function() a_renders = a_renders + 1 end }))
    panel.register_view(make_spec("b"))
    panel.open(); panel.show_view("b")
    a_renders = 0
    panel.request_redraw("a")
    assert.equals(0, a_renders)
    panel.show_view("a")
    assert.equals(1, a_renders)
  end)

  it("12.12.3 request_redraw on unmounted is a no-op", function()
    local renders = 0
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b", "B", { render = function() renders = renders + 1 end }))
    panel.open()  -- only a mounts
    panel.request_redraw("b")
    assert.equals(0, renders)
    -- buffer not created (panel._bufs is internal; check that mounted is false
    -- by switching and counting renders).
    panel.show_view("b")
    assert.equals(1, renders)
  end)

  it("12.12.4 request_redraw on unknown raises", function()
    assert.has_error(function() panel.request_redraw("nope") end)
  end)

  -- ── 12.13 WinClosed detection ──────────────────────────────────────────

  it("12.13.1 user-closing panel window fires on_blur and clears state", function()
    local blurs = 0
    panel.register_view(make_spec("a", "A", { on_blur = function() blurs = blurs + 1 end }))
    panel.open()
    local w = panel.get_win()
    vim.api.nvim_win_close(w, true)
    assert.is_false(panel.is_open())
    assert.equals(1, blurs)
  end)

  it("12.13.2 WinClosed handler reads ev.match, not current window", function()
    panel.register_view(make_spec("a"))
    panel.open()
    local panel_w = panel.get_win()
    vim.cmd("new")  -- now a different window is current
    -- Close the panel window while a *different* window is current.
    vim.api.nvim_win_close(panel_w, true)
    assert.is_false(panel.is_open())
  end)

  it("12.13.3 WinClosed augroup is deduplicated across repeated setup", function()
    local blurs = 0
    panel.register_view(make_spec("a", "A", { on_blur = function() blurs = blurs + 1 end }))
    panel.setup({}); panel.setup({})  -- duplicate
    panel.open()
    vim.api.nvim_win_close(panel.get_win(), true)
    assert.equals(1, blurs)
  end)

  -- ── 12.14 _reset ────────────────────────────────────────────────────────

  it("12.14.1 _reset invokes on_unmount on mounted views", function()
    local unmounts = 0
    panel.register_view(make_spec("a", "A", { on_unmount = function() unmounts = unmounts + 1 end }))
    panel.register_view(make_spec("b", "B", { on_unmount = function() unmounts = unmounts + 1 end }))
    panel.open(); panel.show_view("b")
    panel._reset()
    assert.equals(2, unmounts)
  end)

  it("12.14.2 _reset wipes view buffers", function()
    panel.register_view(make_spec("a"))
    panel.open()
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    panel._reset()
    assert.is_false(vim.api.nvim_buf_is_valid(buf))
  end)

  it("12.14.3 post-reset+setup, list_views is empty and panel closed", function()
    panel.register_view(make_spec("a"))
    panel.open()
    panel._reset(); panel.setup({})
    assert.are.same({}, panel.list_views())
    assert.is_false(panel.is_open())
  end)

  it("12.14.4 _reset removes session subscription", function()
    local seen = 0
    panel.register_view(make_spec("a", "A", { on_session_event = function() seen = seen + 1 end }))
    panel.open()
    panel._reset()
    H.start_session("s1"); H.init_session("s1")
    assert.equals(0, seen)
  end)

  it("12.14.5 user commands remain defined after _reset", function()
    panel._reset()
    assert.equals(2, vim.fn.exists(":DebugPanel"))
    assert.equals(2, vim.fn.exists(":DebugPanelToggle"))
    assert.equals(2, vim.fn.exists(":DebugPanelClose"))
    assert.equals(2, vim.fn.exists(":DebugView"))
  end)

  it("12.14.6 _reset does not emit warnings", function()
    panel.register_view(make_spec("a"))
    panel.open()
    local emitted
    local orig = vim.notify
    vim.notify = function(msg, lvl)
      if lvl and lvl >= vim.log.levels.WARN then emitted = msg end
    end
    panel._reset()
    vim.notify = orig
    assert.is_nil(emitted)
  end)

  it("12.14.7 _reset is not a setup substitute", function()
    panel._reset()
    assert.is_false(panel.is_open())
    assert.is_nil(panel.current_view())
    assert.has_error(function() panel.open() end)
  end)

  -- ── 12.15 State-read accessors ─────────────────────────────────────────

  it("12.15.1 current_view nil when closed", function()
    assert.is_nil(panel.current_view())
  end)

  it("12.15.2 current_view returns active id while open", function()
    panel.register_view(make_spec("a"))
    panel.open()
    assert.equals("a", panel.current_view())
  end)

  it("12.15.3 list_views returns a fresh copy", function()
    panel.register_view(make_spec("a"))
    panel.register_view(make_spec("b"))
    local one = panel.list_views()
    local two = panel.list_views()
    assert.are_not.equal(one, two)
    one[1] = "MUTATED"
    assert.equals("a", panel.list_views()[1])
  end)

  -- ── 12.16 Singleton identity ───────────────────────────────────────────

  it("12.16.1 require returns the same module table", function()
    local a = require("nvim-dapper.panel.main")
    local b = require("nvim-dapper.panel.main")
    assert.equals(a, b)
  end)

  -- ── 12.17 Debug statusline ─────────────────────────────────────────────

  it("12.17.1 single-split panel replaces scratch statusline with idle status", function()
    panel.register_view(make_spec("a"))
    panel.open()

    local statusline = vim.wo[panel.get_win()].statusline
    assert.is_truthy(statusline:find("%%#DapperPanelActiveView#IDLE%%*", 1, false))
    assert.is_truthy(statusline:find("IDLE", 1, true))
    assert.is_nil(statusline:find("[Scratch]", 1, true))
  end)

  it("12.17.2 wide layout renders status only on leftmost split", function()
    panel._reset()
    panel.setup({ placement = "bottom", height = 10, splits = {
      { view = "variables" },
      { view = "console" },
    } })
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("console"))
    panel.open()

    H.start_session("s1", true, {
      name = "Remote-Docker",
      host = "192.168.1.50",
    })
    H.init_session("s1")

    assert.is_truthy(vim.wo[panel.split_win(1)].statusline:find(
      "● RUNNING | Profile: Remote-Docker (✈ 192.168.1.50)",
      1,
      true
    ))
    assert.equals(" ", vim.wo[panel.split_win(2)].statusline)
    assert.is_nil(vim.wo[panel.split_win(1)].statusline:find("[Scratch]", 1, true))
    assert.is_nil(vim.wo[panel.split_win(2)].statusline:find("[Scratch]", 1, true))
  end)

  it("12.17.3 tall layout renders status only on bottom-most split", function()
    panel._reset()
    panel.setup({ placement = "right", width = 30, splits = {
      { view = "variables" },
      { view = "console" },
    } })
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("console"))
    panel.open()

    H.start_session("s1", false, { name = "Remote-Docker" })
    H.init_session("s1")

    assert.equals(" ", vim.wo[panel.split_win(1)].statusline)
    assert.is_truthy(vim.wo[panel.split_win(2)].statusline:find("● RUNNING", 1, true))
    assert.is_truthy(vim.wo[panel.split_win(2)].statusline:find("Profile: Remote-Docker", 1, true))
  end)

  it("12.17.4 paused status renders source location", function()
    panel.register_view(make_spec("a"))
    panel.open()

    H.start_session("s1", true, { name = "Remote-Docker" })
    H.init_session("s1")
    H.stop_at("s1", 1, 10, "breakpoint", {
      source = { path = "/repo/src/auth.js" },
      line = 18,
    })

    assert.is_truthy(vim.wo[panel.get_win()].statusline:find(
      "⏸ PAUSED @ auth.js:18 | Profile: Remote-Docker",
      1,
      true
    ))
  end)

  it("12.17.5 pid is preferred over connection detail", function()
    panel.register_view(make_spec("a"))
    panel.open()

    H.start_session("s1", true, {
      name = "Node API",
      host = "localhost",
      port = 9229,
      processId = 12345,
    })
    H.init_session("s1")

    local statusline = vim.wo[panel.get_win()].statusline
    assert.is_truthy(statusline:find("● RUNNING | Profile: Node API (PID: 12345)", 1, true))
    assert.is_nil(statusline:find("localhost:9229", 1, true))
  end)

  it("12.17.6 stopped status retains last profile", function()
    panel.register_view(make_spec("a"))
    panel.open()

    H.start_session("s1", true, { name = "Remote-Docker" })
    H.init_session("s1")
    H.terminate("s1")
    H.flush_timers()

    assert.is_truthy(vim.wo[panel.get_win()].statusline:find(
      "✕ STOPPED | Profile: Remote-Docker",
      1,
      true
    ))
  end)

  it("12.17.6a terminate request response refreshes statusline to stopped", function()
    panel.register_view(make_spec("a"))
    panel.open()

    H.start_session("s1", false, { name = "Debug API" })
    H.init_session("s1")
    assert.is_truthy(vim.wo[panel.get_win()].statusline:find("● RUNNING", 1, true))

    H.terminate_request("s1")

    assert.is_truthy(vim.wo[panel.get_win()].statusline:find(
      "✕ STOPPED | Profile: Debug API",
      1,
      true
    ))
  end)

  it("12.17.6a2 raw session close refreshes stale disconnect timeout statusline", function()
    panel.register_view(make_spec("a"))
    panel.open()

    H.start_session("s1", false, { name = "Debug API" })
    H.init_session("s1")
    assert.is_truthy(vim.wo[panel.get_win()].statusline:find("● RUNNING", 1, true))

    H.close_session("s1")
    H.flush_timers()

    assert.is_truthy(vim.wo[panel.get_win()].statusline:find(
      "✕ STOPPED | Profile: Debug API",
      1,
      true
    ))
  end)

  it("12.17.6b root termination refreshes child-target status to stopped root profile", function()
    panel.register_view(make_spec("a"))
    panel.open()

    H.start_session("root", false, {
      name = "Chrome Debug",
      request = "launch",
      url = "http://localhost:3000",
    })
    H.init_session("root")
    H.start_child_session("root", "target", nil, {
      name = "about:blank",
      request = "launch",
      url = "about:blank",
    })
    H.stop_at("target", 1, 10)
    H.continue("target", 1)

    H.terminate("root")
    H.flush_timers()

    assert.is_truthy(vim.wo[panel.get_win()].statusline:find(
      "✕ STOPPED | Profile: Chrome Debug",
      1,
      true
    ))
  end)

  it("12.17.7 session event refreshes carrier and keeps non-carriers blank synchronously", function()
    panel._reset()
    panel.setup({ splits = {
      { view = "variables" },
      { view = "console" },
    } })
    panel.register_view(make_spec("variables"))
    panel.register_view(make_spec("console"))
    panel.open()

    H.start_session("s1", false, { name = "Debug API" })
    H.init_session("s1")
    assert.is_truthy(vim.wo[panel.split_win(1)].statusline:find("● RUNNING", 1, true))

    H.stop_at("s1", 1, 10, "breakpoint", {
      source = { path = "/repo/src/auth.js" },
      line = 18,
    })

    assert.is_truthy(vim.wo[panel.split_win(1)].statusline:find("⏸ PAUSED @ auth.js:18", 1, true))
    assert.equals(" ", vim.wo[panel.split_win(2)].statusline)
  end)

  it("12.17.8 debug statusline preserves winbar switcher", function()
    panel.register_view(make_spec("a", "Alpha"))
    panel.register_view(make_spec("b", "Beta"))
    panel.open()
    panel.show_view("b")

    H.start_session("s1", false, { name = "Debug API" })
    H.init_session("s1")

    local win = panel.get_win()
    local wb = vim.wo[win].winbar
    assert.is_truthy(vim.wo[win].statusline:find("%%#DapperPanelActiveView#● RUNNING", 1, false))
    assert.is_truthy(wb:find("Alpha", 1, true))
    assert.is_truthy(wb:find("Beta", 1, true))
    assert.is_truthy(wb:find("%%#DapperPanelActiveView# Beta "))
    assert.is_truthy(wb:find("_winbar_click", 1, true))
  end)
end)
