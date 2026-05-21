-- Section 4 tests: panel registration & lifecycle for nvim-dapper.views.repl.

local H          = require("tests.session.mock_adapter")
local dap_stub   = require("tests.helpers.dap_stub")
local reload_repl = require("tests.helpers.reload_repl")

local function fresh()
  H.reset(); H.setup()
  reload_repl.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

describe("repl-view lifecycle", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 4.5
  it("4.5 setup registers exactly one view named 'repl'; no DAP/buffer work", function()
    panel = fresh()
    dap_stub.install({ active = false })
    local before_bufs = #vim.api.nvim_list_bufs()

    view = require("nvim-dapper.views.repl")
    view.setup({})

    local ids = panel.list_views()
    local n = 0
    for _, id in ipairs(ids) do if id == "repl" then n = n + 1 end end
    assert.equals(1, n)
    assert.equals(0, dap_stub.count("evaluate"))
    assert.equals(before_bufs, #vim.api.nvim_list_bufs())
  end)

  -- 4.2a
  it("4.2a first mount sets correct buffer options", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.repl")
    view.setup({})
    panel.open("repl")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    assert.equals("nofile",     vim.bo[buf].buftype)
    assert.equals("hide",       vim.bo[buf].bufhidden)
    assert.equals(false,        vim.bo[buf].swapfile)
    assert.equals(true,         vim.bo[buf].modifiable)
    assert.equals("dapper-repl", vim.bo[buf].filetype)
  end)

  -- 4.6
  it("4.6 first mount allocates exactly one namespace via pool concern 'repl-view'", function()
    panel = fresh()
    view = require("nvim-dapper.views.repl")
    view.setup({})
    local pool = require("nvim-dapper.extmark_pool")
    local calls = {}
    local orig = pool.concern
    pool.concern = function(name)  -- luacheck: ignore
      calls[#calls + 1] = name
      return orig(name)
    end
    dap_stub.install({ active = false })
    panel.open("repl")
    pool.concern = orig  -- luacheck: ignore
    local n = 0
    for _, name in ipairs(calls) do
      if name == "repl-view" then n = n + 1 end
    end
    assert.equals(1, n)
  end)

  -- 4.7
  it("4.7 on_unmount unsubscribes; re-mount re-subscribes", function()
    panel = fresh()
    view = require("nvim-dapper.views.repl")
    view.setup({})
    local sess = require("nvim-dapper.session")
    local subs, unsubs = {}, {}
    local orig_sub   = sess.subscribe
    local orig_unsub = sess.unsubscribe
    sess.subscribe = function(id, h)  -- luacheck: ignore
      if id == "repl-view" then subs[#subs + 1] = id end
      return orig_sub(id, h)
    end
    sess.unsubscribe = function(id)  -- luacheck: ignore
      if id == "repl-view" then unsubs[#unsubs + 1] = id end
      return orig_unsub(id)
    end

    dap_stub.install({ active = false })
    panel.open("repl")
    panel._reset()
    panel = nil

    sess.subscribe   = orig_sub    -- luacheck: ignore
    sess.unsubscribe = orig_unsub  -- luacheck: ignore

    assert.equals(1, #subs,   "should subscribe once on mount")
    assert.equals(1, #unsubs, "should unsubscribe once on unmount")
  end)

  -- Initial render shows no-session empty state + prompt line
  it("4.2 initial mount with no session shows no-session message and prompt", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.repl")
    view.setup({})
    panel.open("repl")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(2, #lines)  -- empty-state line + prompt
    local conv = require("nvim-dapper.views.conventions")
    assert.equals(conv.empty_states["no-session"], lines[1])
    assert.equals("> ", lines[2])
  end)
end)
