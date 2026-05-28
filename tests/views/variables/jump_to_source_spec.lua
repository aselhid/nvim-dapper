-- Section 11 tests for nvim-dapper.views.variables jump-to-source.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_variables = require("tests.helpers.reload_variables")
local source_session = require("tests.helpers.source_session")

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

-- Write a temp file so :edit has somewhere to land.
local function tmpfile()
  local p = vim.fn.tempname() .. ".lua"
  local fh = io.open(p, "w")
  fh:write("line one\nline two\nline three\n")
  fh:close()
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

describe("variables-view jump-to-source (§11)", function()
  local panel, view, source_win, source_path

  before_each(function()
    panel = fresh()
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = false })

    -- Create a second "source" window before opening the panel so the
    -- view's on_focus records it as the previously-focused window.
    source_path = tmpfile()
    vim.cmd("edit " .. vim.fn.fnameescape(source_path))
    source_win = vim.api.nvim_get_current_win()

    view = require("nvim-dapper.views.variables")
    view.setup({})
    panel.open("variables")
  end)

  after_each(function()
    pcall(function() view._reset() end)
    pcall(function() panel._reset() end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("11.5 jumps to the previously focused source window with the source.path payload", function()
    local target = source_path
    -- Re-focus the panel to ensure source_win_candidate is set.
    if vim.api.nvim_get_current_win() ~= panel.get_win() then
      vim.api.nvim_set_current_win(panel.get_win())
    end
    view.dispatch("jump-to-source", { win = panel.get_win() }, {
      source = { path = target }, line = 2, column = 1,
    })
    -- Current window must be the source window now.
    local cur = vim.api.nvim_get_current_win()
    assert.equals(source_win, cur)
    local cursor = vim.api.nvim_win_get_cursor(cur)
    assert.equals(2, cursor[1])
    -- The buffer in that window now points at the target file.
    -- Use vim.fn.resolve to canonicalise around /var → /private/var on macOS.
    assert.equals(vim.fn.resolve(target),
                  vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(cur))))
  end)

  it("passes sourceReference variables to the DAP-aware source helper with session context", function()
    local session = source_session.make("vars-session", "generated\nvalue")

    view.dispatch("jump-to-source", { win = panel.get_win(), session = session }, {
      source = { path = "generated-vars.js", sourceReference = 42 },
      line = 2,
      column = 1,
    })

    assert.equals(1, #session.calls)
    assert.equals("source", session.calls[1].command)
    assert.equals(42, session.calls[1].args.sourceReference)
    local buf = vim.api.nvim_get_current_buf()
    assert.same({ "generated", "value" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("11.6 stored source window closed → falls back to first non-panel window", function()
    -- §11.3 fallback: when the candidate window stored at on_focus is no
    -- longer valid (user closed it), jump-to-source must target the first
    -- non-panel window in the tabpage rather than failing.
    local target = source_path
    -- Re-focus the panel so source_win_candidate captures source_win.
    if vim.api.nvim_get_current_win() ~= panel.get_win() then
      vim.api.nvim_set_current_win(panel.get_win())
    end
    -- Open a second non-panel window that will serve as the fallback.
    -- Use the panel's "open in new window" path indirectly: create a split
    -- in the current tabpage from the source window, then close the
    -- originally-stored candidate window so the candidate becomes invalid.
    vim.api.nvim_set_current_win(source_win)
    local fallback_path = tmpfile()
    vim.cmd("vsplit " .. vim.fn.fnameescape(fallback_path))
    local fallback_win = vim.api.nvim_get_current_win()
    assert.are_not.equals(source_win, fallback_win)
    -- Re-focus the panel and re-trigger the on_focus capture so the stored
    -- candidate is `source_win` (the most-recently-focused non-panel
    -- alternate). winnr('#') resolves to the last-focused non-current
    -- window — switch through source_win → panel to make sure of it.
    vim.api.nvim_set_current_win(source_win)
    vim.api.nvim_set_current_win(panel.get_win())
    -- Close the stored candidate to force the fallback path.
    vim.api.nvim_win_close(source_win, true)
    assert.is_false(vim.api.nvim_win_is_valid(source_win))
    -- fallback_win is still in the tabpage; jump-to-source must land there.
    view.dispatch("jump-to-source", { win = panel.get_win() }, {
      source = { path = target }, line = 2, column = 1,
    })
    local cur = vim.api.nvim_get_current_win()
    assert.equals(fallback_win, cur)
    assert.equals(vim.fn.resolve(target),
                  vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(cur))))
  end)

  it("11.8 skips a console window during fallback target selection", function()
    local target = source_path
    local panel_win = panel.get_win()

    vim.api.nvim_set_current_win(source_win)
    local console_win, console_buf = scratch_console_window()
    local fallback_path = tmpfile()
    vim.cmd("vsplit " .. vim.fn.fnameescape(fallback_path))
    local fallback_win = vim.api.nvim_get_current_win()

    vim.api.nvim_set_current_win(source_win)
    vim.api.nvim_set_current_win(panel_win)
    vim.api.nvim_win_close(source_win, true)

    local orig_list_wins = vim.api.nvim_tabpage_list_wins
    vim.api.nvim_tabpage_list_wins = function(_)
      return { panel_win, console_win, fallback_win }
    end
    view.dispatch("jump-to-source", { win = panel_win }, {
      source = { path = target }, line = 2, column = 1,
    })
    vim.api.nvim_tabpage_list_wins = orig_list_wins

    assert.equals(fallback_win, vim.api.nvim_get_current_win())
    assert.equals(console_buf, vim.api.nvim_win_get_buf(console_win))
    assert.equals("dapper-console", vim.bo[console_buf].filetype)
    assert.equals(vim.fn.resolve(target),
                  vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(fallback_win))))
  end)

  it("11.7 no source location → vim.notify at info, focus unchanged", function()
    local before_win = vim.api.nvim_get_current_win()
    local notified = nil
    local orig_notify = vim.notify
    vim.notify = function(msg, level)  -- luacheck: ignore
      notified = { msg = msg, level = level }
    end
    view.dispatch("jump-to-source", { win = panel.get_win() }, {
      -- Node without a source field.
      name = "x", value = "1", variablesReference = 0,
    })
    vim.notify = orig_notify  -- luacheck: ignore
    assert.is_not_nil(notified)
    assert.equals(vim.log.levels.INFO, notified.level)
    assert.is_truthy(tostring(notified.msg):find("no source"))
    -- Focus did not move.
    assert.equals(before_win, vim.api.nvim_get_current_win())
  end)
end)
