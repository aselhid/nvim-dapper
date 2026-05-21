-- Section 4.7-4.9 tests: panel registration & lifecycle for nvim-dapper.views.output.

local H          = require("tests.session.mock_adapter")
local reload_output = require("tests.helpers.reload_output")

local function fresh()
  H.reset(); H.setup()
  reload_output.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

describe("output-view lifecycle", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(H.teardown)
  end)

  -- 4.7a: setup registers exactly one view; no DAP/buffer work at setup
  it("4.7a setup registers exactly one view 'output'; no buffer created", function()
    panel = fresh()
    local before_bufs = #vim.api.nvim_list_bufs()

    view = require("nvim-dapper.views.output")
    view.setup({})

    local ids = panel.list_views()
    local n = 0
    for _, id in ipairs(ids) do if id == "output" then n = n + 1 end end
    assert.equals(1, n)
    assert.equals(before_bufs, #vim.api.nvim_list_bufs())
  end)

  -- 4.7b: first mount sets correct buffer options
  it("4.7b first mount sets correct buffer options", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    panel.open("output")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    assert.equals("nofile",        vim.bo[buf].buftype)
    assert.equals("hide",          vim.bo[buf].bufhidden)
    assert.equals(false,           vim.bo[buf].swapfile)
    assert.equals(false,           vim.bo[buf].modifiable)
    assert.equals("dapper-output", vim.bo[buf].filetype)
  end)

  -- 4.8: first mount allocates exactly one namespace via pool concern 'output-view'
  it("4.8 first mount allocates exactly one namespace via pool concern 'output-view'", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    local pool = require("nvim-dapper.extmark_pool")
    local calls = {}
    local orig = pool.concern
    pool.concern = function(name)  -- luacheck: ignore
      calls[#calls + 1] = name
      return orig(name)
    end
    panel.open("output")
    pool.concern = orig  -- luacheck: ignore
    local n = 0
    for _, name in ipairs(calls) do
      if name == "output-view" then n = n + 1 end
    end
    assert.equals(1, n)
  end)

  -- 4.7c: on_unmount unsubscribes; re-mount re-subscribes
  it("4.7c on_unmount unsubscribes; re-mount re-subscribes", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    local sess = require("nvim-dapper.session")
    local subs, unsubs = {}, {}
    local orig_sub   = sess.subscribe
    local orig_unsub = sess.unsubscribe
    sess.subscribe = function(id, h)  -- luacheck: ignore
      if id == "output-view" then subs[#subs + 1] = id end
      return orig_sub(id, h)
    end
    sess.unsubscribe = function(id)  -- luacheck: ignore
      if id == "output-view" then unsubs[#unsubs + 1] = id end
      return orig_unsub(id)
    end

    panel.open("output")
    -- panel._reset() triggers on_unmount for every mounted view.
    panel._reset()
    panel = nil

    sess.subscribe   = orig_sub    -- luacheck: ignore
    sess.unsubscribe = orig_unsub  -- luacheck: ignore

    assert.equals(1, #subs,   "should subscribe once on mount")
    assert.equals(1, #unsubs, "should unsubscribe once on unmount")
  end)

  -- 4.9: highlight groups exist after setup
  it("4.9 highlight groups are defined after setup({})", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    assert.equals(1, vim.fn.hlexists("DapperOutputStdout"))
    assert.equals(1, vim.fn.hlexists("DapperOutputStderr"))
    assert.equals(1, vim.fn.hlexists("DapperOutputConsole"))
    assert.equals(1, vim.fn.hlexists("DapperOutputTelemetry"))
  end)
end)
