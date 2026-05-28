-- Section 11 tests for nvim-dapper.views.watches jump-to-source.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_watches = require("tests.helpers.reload_watches")
local source_session = require("tests.helpers.source_session")

local function fresh()
  H.reset(); H.setup(); reload_watches.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(function() require("nvim-dapper.extmark_pool")._reset() end)
  return panel
end

local function tmp_path() return vim.fn.tempname() .. "-watches.json" end

local function write_watches(path, list)
  local f = assert(io.open(path, "w"))
  f:write(vim.json.encode({ version = 1, watches = list }))
  f:close()
end

local function tmp_source()
  local p = vim.fn.tempname() .. ".js"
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

describe("watches-view jump-to-source", function()
  local panel, view, persist_path
  local saved_notify

  before_each(function()
    saved_notify = vim.notify
  end)

  after_each(function()
    vim.notify = saved_notify  -- luacheck: ignore
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
    if persist_path then
      pcall(os.remove, persist_path)
      pcall(os.remove, persist_path .. ".tmp")
    end
    persist_path = nil
  end)

  it("11.5 jump-to-source on a top-level watch row notifies and does not change focus", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "a" })
    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    local notified = false
    vim.notify = function(msg, level)  -- luacheck: ignore
      if (level or 0) == vim.log.levels.INFO and msg:find("watch expressions have no source", 1, true) then
        notified = true
      end
    end
    local panel_win = panel.get_win()
    local before_win = vim.api.nvim_get_current_win()
    -- Pass a node with the __watch_row marker so the handler recognises it
    -- as a top-level watch row.
    view.dispatch("jump-to-source", { win = panel_win }, { __watch_row = true })
    assert.is_true(notified)
    assert.equals(before_win, vim.api.nvim_get_current_win())
  end)

  it("11.4 jump-to-source on a child variable row targets a source window", function()
    -- Set up a source window first, then enter the panel. The view tracks
    -- the source window candidate on on_focus.
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "obj" })

    -- Write the source file to disk first so :edit can switch to it
    -- without complaining about unsaved buffers.
    local src_path = vim.fn.tempname() .. ".js"
    local sf = assert(io.open(src_path, "w"))
    sf:write("line one\nline two\nline three\n")
    sf:close()
    -- Open it in the current (only) window so the panel sees it as the
    -- "previously focused source window" candidate at mount time.
    vim.cmd("edit " .. vim.fn.fnameescape(src_path))
    local src_win = vim.api.nvim_get_current_win()

    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    -- jump-to-source on a child variable row carrying a source location.
    local node = {
      name = "field",
      variablesReference = 0,
      source = { path = src_path },
      line = 2,
      column = 1,
    }
    view.dispatch("jump-to-source", { win = panel.get_win() }, node)

    -- Focus should have moved back to the source window (or another
    -- non-panel window — fallback is acceptable).
    assert.is_not_equal(panel.get_win(), vim.api.nvim_get_current_win())
    -- The buffer in the focused window should be the source path.
    local active_buf = vim.api.nvim_get_current_buf()
    assert.is_truthy(
      vim.api.nvim_buf_get_name(active_buf):find(src_path, 1, true) ~= nil
        or vim.api.nvim_win_get_buf(src_win) == active_buf,
      "expected source buffer; got: " .. tostring(vim.api.nvim_buf_get_name(active_buf))
    )
    -- Cursor on line 2.
    local cursor = vim.api.nvim_win_get_cursor(0)
    assert.equals(2, cursor[1])
  end)

  it("passes sourceReference child rows to the DAP-aware source helper with session context", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "obj" })
    local src_path = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(src_path))

    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    local session = source_session.make("watches-session", "watch\nsource")
    view.dispatch("jump-to-source", { win = panel.get_win(), session = session }, {
      name = "field",
      variablesReference = 0,
      source = { path = "generated-watch.js", sourceReference = 24 },
      line = 2,
      column = 1,
    })

    assert.equals(1, #session.calls)
    assert.equals(24, session.calls[1].args.sourceReference)
    assert.same({ "watch", "source" }, vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), 0, -1, false))
  end)

  it("11.6 child-row fallback skips a console window", function()
    panel = fresh()
    persist_path = tmp_path()
    write_watches(persist_path, { "obj" })

    local src_path = tmp_source()
    vim.cmd("edit " .. vim.fn.fnameescape(src_path))
    local src_win = vim.api.nvim_get_current_win()

    H.start_session("s1"); H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.watches")
    view._set_persist_path(persist_path)
    view.setup({})
    panel.open("watches")

    vim.api.nvim_set_current_win(src_win)
    local console_win, console_buf = scratch_console_window()
    local fallback_path = tmp_source()
    vim.cmd("vsplit " .. vim.fn.fnameescape(fallback_path))
    local fallback_win = vim.api.nvim_get_current_win()

    local panel_win = panel.get_win()
    vim.api.nvim_set_current_win(src_win)
    vim.api.nvim_set_current_win(panel_win)
    vim.api.nvim_win_close(src_win, true)

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, console_win, fallback_win }
    end
    view.dispatch("jump-to-source", { win = panel_win }, {
      name = "field",
      variablesReference = 0,
      source = { path = src_path },
      line = 2,
      column = 1,
    })
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(fallback_win, vim.api.nvim_get_current_win())
    assert.equals(console_buf, vim.api.nvim_win_get_buf(console_win))
    assert.equals("dapper-console", vim.bo[console_buf].filetype)
    assert.equals(vim.fn.resolve(src_path),
                  vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(fallback_win))))
  end)
end)
