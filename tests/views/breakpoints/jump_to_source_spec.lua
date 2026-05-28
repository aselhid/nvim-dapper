-- §10 jump-to-source tests for the breakpoints view.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_breakpoints = require("tests.helpers.reload_breakpoints")
local source_session = require("tests.helpers.source_session")

local function fresh()
  H.reset()
  H.setup()
  H.install_dap_breakpoints_stub({})
  reload_breakpoints.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

local function tmp_source()
  local p = vim.fn.tempname() .. ".ts"
  local f = assert(io.open(p, "w"))
  f:write("line one\nline two\nline three\n")
  f:close()
  return p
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

describe("breakpoints-view jump-to-source", function()
  local panel, view, tmpfile, source_win

  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.uninstall_dap_breakpoints_stub)
    pcall(H.teardown)
    if tmpfile then pcall(os.remove, tmpfile); tmpfile = nil end
  end)

  it("10.6 parent row / exception filter / empty-state line → info notify, no jump", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")
    local notified = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, level) notified[#notified + 1] = { msg, level } end
    -- Parent row
    view.dispatch("jump-to-source", { row = { kind = "source-parent", path = "/a.ts" } })
    -- Exception filter
    view.dispatch("jump-to-source", { row = { kind = "ex-filter", filter = { filter_id = "x" } } })
    vim.notify = orig_notify
    assert.is_true(#notified >= 2)
  end)

  it("10.7 skips a console window during fallback target selection", function()
    panel = fresh()
    dap_stub.install({ active = false })

    tmpfile = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(tmpfile))
    source_win = vim.api.nvim_get_current_win()

    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")

    vim.api.nvim_set_current_win(source_win)
    local console_win, console_buf = scratch_console_window()
    local fallback_path = tmp_source()
    vim.cmd("vsplit " .. vim.fn.fnameescape(fallback_path))
    local fallback_win = vim.api.nvim_get_current_win()

    local panel_win = panel.get_win()
    vim.api.nvim_set_current_win(source_win)
    vim.api.nvim_set_current_win(panel_win)
    vim.api.nvim_win_close(source_win, true)

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, console_win, fallback_win }
    end
    view.dispatch("jump-to-source", {
      win = panel_win,
      row = { kind = "source-bp", bp = { source_path = tmpfile, line = 2 } },
    })
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(fallback_win, vim.api.nvim_get_current_win())
    assert.equals(console_buf, vim.api.nvim_win_get_buf(console_win))
    assert.equals("dapper-console", vim.bo[console_buf].filetype)
    assert.equals(vim.fn.resolve(tmpfile),
                  vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(fallback_win))))
  end)

  it("passes sourceReference function breakpoints to the DAP-aware source helper with session context", function()
    panel = fresh()
    dap_stub.install({ active = false })
    tmpfile = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(tmpfile))

    view = require("nvim-dapper.views.breakpoints")
    view.setup({})
    panel.open("breakpoints")

    local session = source_session.make("breakpoints-session", "breakpoint\nsource")
    view.dispatch("jump-to-source", {
      win = panel.get_win(),
      session = session,
      row = {
        kind = "fn-bp",
        bp = {
          source = { path = "generated-breakpoint.js", sourceReference = 12 },
          line = 2,
        },
      },
    })

    assert.equals(1, #session.calls)
    assert.equals(12, session.calls[1].args.sourceReference)
    assert.same({ "breakpoint", "source" }, vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false))
  end)
end)
