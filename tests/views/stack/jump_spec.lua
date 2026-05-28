-- §10 jump-to-source / jump-to-frame tests for the stack view.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_stack = require("tests.helpers.reload_stack")
local source_session = require("tests.helpers.source_session")

local function fresh()
  H.reset()
  H.setup()
  reload_stack.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

local function flush_schedule()
  vim.wait(20, function() return false end)
end

local function scratch_console_window()
  vim.cmd("new")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].filetype = "dapper-console"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "[con] ready" })
  return win, buf
end

local function mount_paused_with_frames(panel)
  H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 10, 101)
  local view = require("nvim-dapper.views.stack")
  view.setup({})
  panel.open("stack")
  flush_schedule()
  dap_stub.respond_pending("stackTrace", {
    stackFrames = {
      { id = 101, name = "main", source = { path = "/tmp/a.lua" }, line = 5 },
      { id = 102, name = "inner", source = { path = "/tmp/b.lua" }, line = 12 },
    }, totalFrames = 2,
  })
  flush_schedule()
  -- Mirror to the manager's listener so focus_frame validation passes.
  H.fire_stack_trace_response("s1",
    { threadId = 10, startFrame = 0, levels = 20 },
    { stackFrames = { { id = 101 }, { id = 102 } } }
  )
  return view
end

describe("stack-view jump-to-source / jump-to-frame", function()
  local panel, view, tmp1, tmp2

  before_each(function()
    tmp1 = vim.fn.tempname() .. ".lua"
    tmp2 = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "-- a", "-- b", "-- c", "-- d", "-- e", "-- f" }, tmp1)
    vim.fn.writefile({ "-- aa", "-- bb", "-- cc", "-- dd" }, tmp2)
  end)

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
    pcall(vim.fn.delete, tmp1)
    pcall(vim.fn.delete, tmp2)
  end)

  it("10.7 jump-to-source on a row with no source location notifies and no-ops", function()
    panel = fresh()
    dap_stub.install({ active = true })
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 10, 101)
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    flush_schedule()
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 101, name = "noloc" } }, totalFrames = 1,
    })
    flush_schedule()

    local notified
    local orig = vim.notify
    vim.notify = function(msg, lvl) notified = { msg = msg, lvl = lvl } end  -- luacheck: ignore
    local before_win = vim.api.nvim_get_current_win()
    view.dispatch("jump-to-source", {
      win = panel.get_win(),
      row = { kind = "frame", thread_id = 10, frame = { id = 101, name = "noloc" } },
    })
    vim.notify = orig  -- luacheck: ignore
    assert.is_not_nil(notified)
    assert.equals(vim.log.levels.INFO, notified.lvl)
    assert.equals(before_win, vim.api.nvim_get_current_win())
  end)

  it("10.8 jump-to-frame on a frame row calls focus_frame and opens source", function()
    panel = fresh()
    dap_stub.install({ active = true })
    -- Switch to use real tempfiles in the frame source paths.
    view = nil
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 10, 101)
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    flush_schedule()
    dap_stub.respond_pending("stackTrace", {
      stackFrames = {
        { id = 101, name = "main",  source = { path = tmp1 }, line = 2 },
        { id = 102, name = "inner", source = { path = tmp2 }, line = 3 },
      }, totalFrames = 2,
    })
    flush_schedule()
    H.fire_stack_trace_response("s1",
      { threadId = 10, startFrame = 0, levels = 20 },
      { stackFrames = { { id = 101 }, { id = 102 } } }
    )

    -- Establish a source window candidate by opening a non-panel
    -- window first.
    local panel_win = panel.get_win()
    vim.cmd("vnew")
    local src_win = vim.api.nvim_get_current_win()
    -- Move focus into the panel; on_focus stashes the previous window.
    vim.api.nvim_set_current_win(panel_win)
    -- Manually invoke the panel-side on_focus equivalent by calling
    -- the view's action; the source_win_candidate is set during the
    -- panel.open path's on_focus, which already fired.
    local session = require("nvim-dapper.session")
    assert.equals(101, session.current_frame())

    local before_frame_changed = #H.events_of_kind("frame_changed")
    view.dispatch("jump-to-frame", {
      win = panel_win,
      row = { kind = "frame", thread_id = 10, frame = { id = 102, name = "inner", source = { path = tmp2 }, line = 3 } },
    })

    local evts = H.events_of_kind("frame_changed")
    assert.equals(before_frame_changed + 1, #evts)
    assert.equals(102, evts[#evts].frame_id)
    assert.equals(102, session.current_frame())
    -- The current window is no longer the panel (we jumped to source).
    assert.is_not_equal(panel_win, vim.api.nvim_get_current_win())
    local _ = src_win
  end)

  it("passes sourceReference frame rows to the DAP-aware source helper with session context", function()
    panel = fresh()
    dap_stub.install({ active = true })
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 10, 101)
    vim.cmd("edit " .. vim.fn.fnameescape(tmp1))
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    flush_schedule()

    local session = source_session.make("stack-session", "stack\nsource")
    view.dispatch("jump-to-source", {
      win = panel.get_win(),
      session = session,
      row = {
        kind = "frame",
        thread_id = 10,
        frame = {
          id = 101,
          name = "generated",
          source = { path = "generated-stack.js", sourceReference = 77 },
          line = 2,
          column = 1,
        },
      },
    })

    assert.equals(1, #session.calls)
    assert.equals(77, session.calls[1].args.sourceReference)
    assert.same({ "stack", "source" }, vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false))
  end)

  it("10.11 jump-to-source skips a console window during fallback target selection", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = nil
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 10, 101)
    vim.cmd("edit " .. vim.fn.fnameescape(tmp1))
    local source_win = vim.api.nvim_get_current_win()
    view = require("nvim-dapper.views.stack")
    view.setup({})
    panel.open("stack")
    flush_schedule()

    local panel_win = panel.get_win()
    vim.api.nvim_set_current_win(source_win)
    local console_win, console_buf = scratch_console_window()
    local fallback_path = tmp1
    vim.cmd("vsplit " .. vim.fn.fnameescape(fallback_path))
    local fallback_win = vim.api.nvim_get_current_win()
    vim.bo[vim.api.nvim_win_get_buf(fallback_win)].buftype = ""
    vim.bo[vim.api.nvim_win_get_buf(fallback_win)].filetype = ""

    vim.api.nvim_set_current_win(source_win)
    vim.api.nvim_set_current_win(panel_win)
    vim.api.nvim_win_close(source_win, true)
    assert.is_false(vim.api.nvim_win_is_valid(source_win))
    assert.is_true(require("nvim-dapper.views.source_navigation").is_eligible_source_window(fallback_win, panel_win))

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, console_win, fallback_win }
    end
    view.dispatch("jump-to-source", {
      win = panel_win,
      row = {
        kind = "frame",
        thread_id = 10,
        frame = { id = 101, name = "main", source = { path = tmp2 }, line = 3 },
      },
    })
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(fallback_win, vim.api.nvim_get_current_win())
    assert.equals(console_buf, vim.api.nvim_win_get_buf(console_win))
    assert.equals("dapper-console", vim.bo[console_buf].filetype)
    assert.equals(vim.fn.resolve(tmp2),
                  vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(fallback_win))))
  end)

  it("10.9 jump-to-frame on a non-frame row notifies and does not call focus_frame", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused_with_frames(panel)
    local session = require("nvim-dapper.session")
    local before = session.current_frame()
    local notified
    local orig = vim.notify
    vim.notify = function(msg, lvl) notified = { msg = msg, lvl = lvl } end  -- luacheck: ignore
    local rv = view.dispatch("jump-to-frame", {
      win = panel.get_win(),
      row = { kind = "load-more", thread_id = 10 },
    })
    vim.notify = orig  -- luacheck: ignore
    assert.is_not_nil(notified)
    assert.equals(before, session.current_frame())
    -- Sentinel return enables the keymaps layer to fall through to
    -- jump-to-source on `<CR>` when the cursor row carries no frame id.
    assert.equals("not-on-frame-row", rv)
  end)

  it("10.10 jump-to-frame on a non-focused-thread frame row notifies, no focus_frame", function()
    panel = fresh()
    dap_stub.install({ active = true })
    view = mount_paused_with_frames(panel)
    local session = require("nvim-dapper.session")
    local before = session.current_frame()
    local notified
    local orig = vim.notify
    vim.notify = function(msg, lvl) notified = { msg = msg, lvl = lvl } end  -- luacheck: ignore
    view.dispatch("jump-to-frame", {
      win = panel.get_win(),
      -- thread_id 99 != focused thread (10)
      row = { kind = "frame", thread_id = 99, frame = { id = 999 } },
    })
    vim.notify = orig  -- luacheck: ignore
    assert.is_not_nil(notified)
    assert.is_truthy(tostring(notified.msg):find("non-focused", 1, true))
    assert.equals(before, session.current_frame())
  end)
end)
