-- Tests for shared source-navigation target-window selection.

local H = require("tests.session.mock_adapter")

local function reload_panel()
  package.loaded["nvim-dapper.panel.main"] = nil
  package.loaded["nvim-dapper.panel.main.placement"] = nil
  package.loaded["nvim-dapper.panel.main.split_layout"] = nil
  return require("nvim-dapper.panel.main")
end

local function reload_navigation()
  package.loaded["nvim-dapper.views.source_navigation"] = nil
  return require("nvim-dapper.views.source_navigation")
end

local function make_spec(id)
  return {
    id = id,
    name = id,
    render = function() end,
  }
end

local function make_source_window()
  local p = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "one", "two", "three" }, p)
  vim.cmd("botright vnew " .. vim.fn.fnameescape(p))
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = ""
  vim.bo[buf].filetype = ""
  return win
end

local function make_special_window(opts)
  opts = opts or {}
  vim.cmd("botright vnew")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  if opts.name then
    pcall(vim.api.nvim_buf_set_name, buf, opts.name)
  end
  if opts.buftype then
    pcall(function() vim.bo[buf].buftype = opts.buftype end)
  end
  if opts.filetype then
    vim.bo[buf].filetype = opts.filetype
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { opts.label or "helper" })
  return win, buf
end

local function make_source_session(id, content)
  local calls = {}
  return {
    id = id,
    calls = calls,
    request = function(_self, command, args, cb)
      calls[#calls + 1] = { command = command, args = args }
      cb(nil, { content = content or "alpha\nbeta" })
    end,
  }
end

describe("views.source_navigation", function()
  local panel

  before_each(function()
    vim.o.winminwidth = 1
    vim.o.winwidth = 1
    vim.cmd("silent! tabonly")
    vim.cmd("silent! only")
    vim.cmd("enew")
    H.reset()
    H.setup()
    panel = reload_panel()
    panel.setup({ splits = {
      { view = "variables" },
      { view = "stack" },
      { view = "console" },
    } })
    for _, id in ipairs({ "variables", "stack", "console" }) do
      panel.register_view(make_spec(id))
    end
    panel.open()
  end)

  after_each(function()
    pcall(function() panel._reset() end)
    H.teardown()
  end)

  it("rejects every panel split during fallback target selection", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local hidden_panel_win = panel.split_win(2)
    local source_win = make_source_window()
    local hidden_panel_buf = vim.api.nvim_win_get_buf(hidden_panel_win)
    vim.bo[hidden_panel_buf].filetype = ""

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, hidden_panel_win, source_win }
    end
    local target = navigation.resolve_target_window(panel_win, nil)
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(source_win, target)
    assert.equals(hidden_panel_buf, vim.api.nvim_win_get_buf(hidden_panel_win))
  end)

  it("rejects a stored panel split candidate that is not panel.get_win()", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local candidate = panel.split_win(2)
    local source_win = make_source_window()
    local candidate_buf = vim.api.nvim_win_get_buf(candidate)
    vim.bo[candidate_buf].filetype = ""

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, candidate, source_win }
    end
    local target = navigation.resolve_target_window(panel_win, candidate)
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(source_win, target)
    assert.equals(candidate_buf, vim.api.nvim_win_get_buf(candidate))
  end)

  it("skips REPL, terminal, help, quickfix, nofile, and unnamed scratch windows during fallback", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local repl_win, repl_buf = make_special_window({ filetype = "dap-repl", label = "repl" })
    local terminal_win, terminal_buf = make_special_window({ buftype = "terminal", label = "term" })
    local help_win, help_buf = make_special_window({ buftype = "help", filetype = "help", label = "help" })
    local quickfix_win, quickfix_buf = make_special_window({ buftype = "quickfix", label = "qf" })
    local nofile_win, nofile_buf = make_special_window({ buftype = "nofile", label = "scratch" })
    local scratch_win, scratch_buf = make_special_window({ label = "unnamed" })
    local source_win = make_source_window()

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return {
        panel_win,
        repl_win,
        terminal_win,
        help_win,
        quickfix_win,
        nofile_win,
        scratch_win,
        source_win,
      }
    end
    local target = navigation.resolve_target_window(panel_win, nil)
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(source_win, target)
    assert.equals(repl_buf, vim.api.nvim_win_get_buf(repl_win))
    assert.equals(terminal_buf, vim.api.nvim_win_get_buf(terminal_win))
    assert.equals(help_buf, vim.api.nvim_win_get_buf(help_win))
    assert.equals(quickfix_buf, vim.api.nvim_win_get_buf(quickfix_win))
    assert.equals(nofile_buf, vim.api.nvim_win_get_buf(nofile_win))
    assert.equals(scratch_buf, vim.api.nvim_win_get_buf(scratch_win))
  end)

  it("opens a new split when only helper or unnamed scratch windows are available", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local repl_win, repl_buf = make_special_window({ filetype = "dap-repl", label = "repl" })
    local scratch_win, scratch_buf = make_special_window({ label = "unnamed" })
    local target_path = vim.fn.tempname() .. ".lua"
    vim.fn.writefile({ "one", "two" }, target_path)
    local before_count = #vim.api.nvim_tabpage_list_wins(0)

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, repl_win, scratch_win }
    end
    local target = navigation.resolve_target_window(panel_win, nil)
    navigation.open_source(target, panel_win, target_path, 2, 1)
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    local source_win = vim.api.nvim_get_current_win()
    assert.is_nil(target)
    assert.equals(before_count + 1, #vim.api.nvim_tabpage_list_wins(0))
    assert.equals(repl_buf, vim.api.nvim_win_get_buf(repl_win))
    assert.equals(scratch_buf, vim.api.nvim_win_get_buf(scratch_win))
    assert.equals(vim.fn.resolve(target_path),
                  vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(source_win))))
  end)

  it("opens URI source paths through URI buffer handling", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local source_win = make_source_window()
    local target_path = vim.fn.tempname() .. ".ts"
    vim.fn.writefile({ "one", "two", "three" }, target_path)

    navigation.open_location(source_win, panel_win, {
      source = { path = vim.uri_from_fname(target_path) },
      line = 2,
      column = 1,
    })

    assert.equals(source_win, vim.api.nvim_get_current_win())
    assert.equals(vim.fn.resolve(target_path),
                  vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(source_win))))
    assert.equals(2, vim.api.nvim_win_get_cursor(source_win)[1])
  end)

  it("fetches sourceReference content through the owning session", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local source_win = make_source_window()
    local session = make_source_session("session-a", "alpha\nbeta")

    navigation.open_location(source_win, panel_win, {
      source = { path = "webpack://app/generated.js", sourceReference = 42 },
      session = session,
      line = 2,
      column = 1,
    })

    assert.equals(1, #session.calls)
    assert.equals("source", session.calls[1].command)
    assert.equals(42, session.calls[1].args.sourceReference)
    local buf = vim.api.nvim_win_get_buf(source_win)
    assert.is_truthy(vim.api.nvim_buf_get_name(buf):find("dap%-src://session%-a/42/", 1, false))
    assert.same({ "alpha", "beta" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("keeps the same sourceReference isolated across sessions", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local source_win = make_source_window()
    local session_a = make_source_session("session-a", "from a")
    local session_b = make_source_session("session-b", "from b")

    navigation.open_location(source_win, panel_win, {
      source = { path = "virtual.js", sourceReference = 7 },
      session = session_a,
      line = 1,
    })
    local buf_a = vim.api.nvim_win_get_buf(source_win)
    navigation.open_location(source_win, panel_win, {
      source = { path = "virtual.js", sourceReference = 7 },
      session = session_b,
      line = 1,
    })
    local buf_b = vim.api.nvim_win_get_buf(source_win)

    assert.are_not.equals(buf_a, buf_b)
    assert.same({ "from a" }, vim.api.nvim_buf_get_lines(buf_a, 0, -1, false))
    assert.same({ "from b" }, vim.api.nvim_buf_get_lines(buf_b, 0, -1, false))
  end)

  it("no-ops with an info notification for sourceReference without session context", function()
    local navigation = reload_navigation()
    local panel_win = panel.split_win(1)
    local source_win = make_source_window()
    local before_buf = vim.api.nvim_win_get_buf(source_win)
    local notified = nil
    local orig_notify = vim.notify
    vim.notify = function(msg, level)
      notified = { msg = msg, level = level }
    end

    navigation.open_location(source_win, panel_win, {
      source = { path = "not-local.js", sourceReference = 9 },
      line = 1,
    })
    vim.notify = orig_notify

    assert.is_not_nil(notified)
    assert.equals(vim.log.levels.INFO, notified.level)
    assert.equals(before_buf, vim.api.nvim_win_get_buf(source_win))
  end)
end)
