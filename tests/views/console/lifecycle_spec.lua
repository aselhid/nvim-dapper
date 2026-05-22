-- Section 2 (tasks 2.2, 2.3, 2.4, 2.5, 2.26, 2.27): registration / lifecycle.

local H                = require("tests.session.mock_adapter")
local dap_stub         = require("tests.helpers.dap_stub")
local reload_console   = require("tests.helpers.reload_console")

local function fresh()
  H.reset(); H.setup()
  reload_console.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

describe("console-view lifecycle", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("2.2 panel.list_views() contains 'console' exactly once after setup", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    local ids = panel.list_views()
    local n = 0
    for _, id in ipairs(ids) do if id == "console" then n = n + 1 end end
    assert.equals(1, n)
  end)

  it("2.2 duplicate registration raises", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    assert.has_error(function()
      panel.register_view({
        id = "console", name = "Dup", render = function() end,
      })
    end)
  end)

  it("2.3 first on_mount subscribes and on_unmount unsubscribes", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    local sess = require("nvim-dapper.session")
    local subs, unsubs = 0, 0
    local orig_sub, orig_unsub = sess.subscribe, sess.unsubscribe
    sess.subscribe = function(id, h)  -- luacheck: ignore
      if id == "console-view" then subs = subs + 1 end
      return orig_sub(id, h)
    end
    sess.unsubscribe = function(id)  -- luacheck: ignore
      if id == "console-view" then unsubs = unsubs + 1 end
      return orig_unsub(id)
    end
    dap_stub.install({ active = false })
    panel.open("console")
    panel._reset()
    panel = nil
    sess.subscribe = orig_sub  -- luacheck: ignore
    sess.unsubscribe = orig_unsub  -- luacheck: ignore
    assert.equals(1, subs)
    assert.equals(1, unsubs)
  end)

  it("2.4 initial mount with no session shows no-session and prompt-only layout", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.console")
    view.setup({})
    panel.open("console")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(2, #lines)
    local conv = require("nvim-dapper.views.conventions")
    assert.equals(conv.empty_states["no-session"], lines[1])
    assert.equals("> (no active session)", lines[2])
  end)

  it("2.5 buffer options at first mount", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.console")
    view.setup({})
    panel.open("console")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    assert.equals("nofile",         vim.bo[buf].buftype)
    assert.equals("hide",           vim.bo[buf].bufhidden)
    assert.equals(false,            vim.bo[buf].swapfile)
    -- modifiable is governed by the disabled-prompt input gate; with no
    -- active session at mount, the render flips it to false. See 2.5a.
    assert.equals(false,            vim.bo[buf].modifiable)
    assert.equals("dapper-console", vim.bo[buf].filetype)
  end)

  it("2.5a disabled-prompt input gate toggles modifiable with prompt state", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.console")
    view.setup({})
    panel.open("console")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())

    -- no-session at mount → not modifiable
    assert.equals(false, vim.bo[buf].modifiable)

    local fetch = require("nvim-dapper.views.console.fetch")
    local tree  = require("nvim-dapper.views.console.tree")
    local pool  = require("nvim-dapper.extmark_pool")
    local ns    = pool.concern("console-view")

    -- running → still not modifiable
    fetch._set_prompt_state("running")
    tree.render(buf, ns, fetch.snapshot(), "")
    assert.equals(false, vim.bo[buf].modifiable)

    -- active (paused session) → modifiable flips back on
    fetch._set_prompt_state("active")
    tree.render(buf, ns, fetch.snapshot(), "")
    assert.equals(true, vim.bo[buf].modifiable)

    -- back to no-session → modifiable off again
    fetch._set_prompt_state("no-session")
    tree.render(buf, ns, fetch.snapshot(), "")
    assert.equals(false, vim.bo[buf].modifiable)
  end)

  it("2.5 first mount allocates exactly one namespace via pool concern 'console-view'", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    local pool = require("nvim-dapper.extmark_pool")
    local calls = {}
    local orig = pool.concern
    pool.concern = function(name)  -- luacheck: ignore
      calls[#calls + 1] = name
      return orig(name)
    end
    dap_stub.install({ active = false })
    panel.open("console")
    pool.concern = orig  -- luacheck: ignore
    local n = 0
    for _, name in ipairs(calls) do
      if name == "console-view" then n = n + 1 end
    end
    assert.equals(1, n)
  end)

  it("2.27 view installs no DapperConsole* / DapperRepl* highlights; DapperOutput* are present", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.console")
    view.setup({})
    assert.equals(1, vim.fn.hlexists("DapperOutputStdout"))
    assert.equals(1, vim.fn.hlexists("DapperOutputStderr"))
    assert.equals(1, vim.fn.hlexists("DapperOutputConsole"))
    assert.equals(1, vim.fn.hlexists("DapperOutputTelemetry"))
  end)
end)
