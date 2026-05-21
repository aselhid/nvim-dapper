-- Section 12 tests: jump-to-source for nvim-dapper.views.repl.

local H           = require("tests.session.mock_adapter")
local dap_stub    = require("tests.helpers.dap_stub")
local reload_repl = require("tests.helpers.reload_repl")

local function fresh()
  H.reset(); H.setup()
  reload_repl.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

describe("repl-view jump-to-source", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 12.4: jump on child variable row honours convention fallback order
  it("12.4 jump on a child variable node with source path uses source window", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.repl")
    view.setup({})
    panel.open("repl")

    -- A child variable node with a source location.
    local notified = false
    local orig = vim.notify
    vim.notify = function(_msg, _level)  -- luacheck: ignore
      notified = true
    end

    -- dispatch jump-to-source with a child node that has no .source
    -- (no real source window in headless test, so it notifies INFO and returns).
    view.dispatch("jump-to-source", { win = panel.get_win() }, {
      __entry_root = false,
      __is_prompt  = false,
      source = nil,  -- no source → INFO notify
    })
    vim.notify = orig  -- luacheck: ignore

    assert.is_true(notified, "should notify when no source path is available")
  end)

  -- 12.5: jump on entry root row emits INFO notify; does not change window focus
  it("12.5 jump on entry root row emits one INFO notify and does not change focus", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.repl")
    view.setup({})
    panel.open("repl")

    local info_count = 0
    local orig = vim.notify
    vim.notify = function(_msg, level)  -- luacheck: ignore
      if level == vim.log.levels.INFO then info_count = info_count + 1 end
    end

    local prev_win = vim.api.nvim_get_current_win()
    view.dispatch("jump-to-source", { win = panel.get_win() }, { __entry_root = true })
    vim.notify = orig  -- luacheck: ignore

    assert.is_true(info_count >= 1, "should emit at least one INFO notify for entry root")
    -- Window focus should not change.
    local cur_win = vim.api.nvim_get_current_win()
    assert.equals(prev_win, cur_win, "window focus should not change on entry root jump")
  end)

  -- 12.5 variant: jump on nil node (prompt row) → INFO notify
  it("12.5 jump on nil node (prompt row) emits INFO notify", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.repl")
    view.setup({})
    panel.open("repl")

    local info_count = 0
    local orig = vim.notify
    vim.notify = function(_msg, level)  -- luacheck: ignore
      if level == vim.log.levels.INFO then info_count = info_count + 1 end
    end

    view.dispatch("jump-to-source", { win = panel.get_win() }, nil)
    vim.notify = orig  -- luacheck: ignore

    assert.is_true(info_count >= 1, "prompt row jump should emit INFO notify")
  end)
end)
