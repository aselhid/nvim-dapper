-- Section 3.3-3.5, 7.3-7.5 tests: named-action surface for nvim-dapper.views.output.

local H             = require("tests.session.mock_adapter")
local reload_output = require("tests.helpers.reload_output")

local function fresh()
  H.reset(); H.setup()
  reload_output.reload()
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  return panel
end

describe("output-view named actions", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(H.teardown)
  end)

  -- 3.3: list_actions returns exactly the two expected actions
  it("3.3 list_actions returns {clear-output, jump-to-source} after setup", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    local actions = view.list_actions()
    assert.equals(2, #actions)
    assert.equals("clear-output",   actions[1])
    assert.equals("jump-to-source", actions[2])
  end)

  -- 3.4: dispatching unknown action raises clear error
  it("3.4 dispatch unknown action raises clear error", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    local ok, err = pcall(function() view.dispatch("nope", {}) end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("nope"), "error should mention the unknown action name")
  end)

  -- 3.5: view installs zero keymaps after mount and focus
  it("3.5 view installs zero keymaps after mount and focus", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})

    local keymap_calls = 0
    local orig = vim.keymap and vim.keymap.set
    if orig then
      vim.keymap.set = function(...)  -- luacheck: ignore
        keymap_calls = keymap_calls + 1
        return orig(...)
      end
    end
    local orig_buf_set = vim.api.nvim_buf_set_keymap
    vim.api.nvim_buf_set_keymap = function(...)  -- luacheck: ignore
      keymap_calls = keymap_calls + 1
      return orig_buf_set(...)
    end

    panel.open("output")

    if orig then vim.keymap.set = orig end  -- luacheck: ignore
    vim.api.nvim_buf_set_keymap = orig_buf_set  -- luacheck: ignore

    assert.equals(0, keymap_calls, "view must install zero keymaps")
  end)

  -- 7.5: clear-output empties the entry list and re-renders empty state
  it("7.5 clear-output empties entry list and re-renders buffer to empty state", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    panel.open("output")

    local fetch = require("nvim-dapper.views.output.fetch")
    fetch._inject({ panel = panel, config = { max_lines = 1000, debounce_ms = 0,
      show_categories = { stdout = true, stderr = true, console = true, telemetry = false } } })
    fetch.append("stdout", "hello", nil, nil, nil)
    assert.equals(1, #fetch._entries())

    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    -- Dispatch clear-output with a dummy ctx.
    view.dispatch("clear-output", { win = panel.get_win() }, nil)

    assert.equals(0, #fetch._entries())
    -- Buffer should now show the empty-state line.
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    assert.is_truthy(#lines[1] > 0)
  end)

  -- 7.4: jump-to-source on an entry without source notifies INFO
  it("7.4 jump-to-source on entry without source notifies INFO", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({ debounce_ms = 0 })
    panel.open("output")

    local fetch = require("nvim-dapper.views.output.fetch")
    fetch._inject({ panel = panel, config = { max_lines = 1000, debounce_ms = 0,
      show_categories = { stdout = true, stderr = true, console = true, telemetry = false } } })
    fetch.append("stdout", "hello", nil, nil, nil)

    -- Render so the buffer has one line.
    local pool = require("nvim-dapper.extmark_pool")
    local ns   = pool.concern("output-view")
    local buf  = vim.api.nvim_win_get_buf(panel.get_win())
    local tree = require("nvim-dapper.views.output.tree")
    tree.render(buf, ns, fetch.snapshot())

    -- Place cursor on line 1.
    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { 1, 0 })

    local notify_level = nil
    local orig_notify = vim.notify
    vim.notify = function(_, level)  -- luacheck: ignore
      notify_level = level
    end

    view.dispatch("jump-to-source", { win = win }, nil)

    vim.notify = orig_notify  -- luacheck: ignore
    assert.equals(vim.log.levels.INFO, notify_level)
  end)

  -- 7.3: jump-to-source on an entry with source opens correct file
  it("7.3 jump-to-source on entry with source path opens file in target window", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({ debounce_ms = 0 })
    panel.open("output")

    -- Create a target window with a temp file so jump-to-source has somewhere to go.
    local tmpfile = vim.fn.tempname() .. ".txt"
    vim.fn.writefile({ "line1", "line2", "line3" }, tmpfile)
    vim.cmd("vsplit " .. vim.fn.fnameescape(tmpfile))
    local target_win = vim.api.nvim_get_current_win()
    -- Switch back to the panel window.
    vim.api.nvim_set_current_win(panel.get_win())

    local fetch = require("nvim-dapper.views.output.fetch")
    fetch._inject({ panel = panel, config = { max_lines = 1000, debounce_ms = 0,
      show_categories = { stdout = true, stderr = true, console = true, telemetry = false } } })
    fetch.append("stdout", "hello", { path = tmpfile }, 2, 1)

    local pool = require("nvim-dapper.extmark_pool")
    local ns   = pool.concern("output-view")
    local buf  = vim.api.nvim_win_get_buf(panel.get_win())
    local tree = require("nvim-dapper.views.output.tree")
    tree.render(buf, ns, fetch.snapshot())

    local win = panel.get_win()
    vim.api.nvim_win_set_cursor(win, { 1, 0 })

    -- Set source_win_candidate by simulating on_focus.
    -- We trigger it directly by calling the view's dispatch with the target win as candidate.
    -- The simplest approach: just check that the jump navigates to the file.
    local notify_level = nil
    local orig_notify = vim.notify
    vim.notify = function(msg, level)  -- luacheck: ignore
      notify_level = level
    end

    view.dispatch("jump-to-source", { win = win }, nil)

    vim.notify = orig_notify  -- luacheck: ignore

    -- No notification: the jump found a target window and opened the file.
    assert.is_nil(notify_level, "jump-to-source with source should not notify; got level " .. tostring(notify_level))

    -- Current window changed away from the panel.
    local jumped_win = vim.api.nvim_get_current_win()
    assert.not_equals(win, jumped_win, "focus should have moved from the panel window")

    -- The jumped-to window now has the correct file open at the correct line.
    local jumped_buf  = vim.api.nvim_win_get_buf(jumped_win)
    local jumped_name = vim.api.nvim_buf_get_name(jumped_buf)
    assert.is_truthy(jumped_name:find(vim.fn.fnamemodify(tmpfile, ":t"), 1, true),
      "jumped window should have tmpfile open; got: " .. jumped_name)
    local cursor = vim.api.nvim_win_get_cursor(jumped_win)
    assert.equals(2, cursor[1], "cursor should be on line 2 (entry.line)")

    -- Clean up the temp file.
    vim.fn.delete(tmpfile)
  end)
end)
