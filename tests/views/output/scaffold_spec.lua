-- Section 1 & 2.3 tests: scaffolding for nvim-dapper.views.output.

local reload_output = require("tests.helpers.reload_output")

describe("output-view scaffolding", function()
  before_each(function()
    reload_output.reload()
  end)

  it("1.1 the three module files exist and load without error", function()
    local ok_init,  init  = pcall(require, "nvim-dapper.views.output")
    local ok_fetch, fetch = pcall(require, "nvim-dapper.views.output.fetch")
    local ok_tree,  tree  = pcall(require, "nvim-dapper.views.output.tree")
    assert.is_true(ok_init,  "init.lua failed: "  .. tostring(init))
    assert.is_true(ok_fetch, "fetch.lua failed: " .. tostring(fetch))
    assert.is_true(ok_tree,  "tree.lua failed: "  .. tostring(tree))
    assert.is_function(init.setup)
    assert.is_function(fetch.append)
    assert.is_function(tree.render)
  end)

  it("1.1 requires nvim-dapper.views.conventions transitively", function()
    package.loaded["nvim-dapper.views.conventions"] = nil
    local _ = require("nvim-dapper.views.output")
    assert.is_not_nil(
      package.loaded["nvim-dapper.views.conventions"],
      "output view must transitively require nvim-dapper.views.conventions"
    )
  end)

  it("2.3 setup({}) registers view without error; panel contains 'output'", function()
    reload_output.reload()
    local panel = require("nvim-dapper.panel.main")
    panel.setup({})
    local view = require("nvim-dapper.views.output")
    view.setup({})

    local ids = panel.list_views()
    local n = 0
    for _, id in ipairs(ids) do if id == "output" then n = n + 1 end end
    assert.equals(1, n, "panel should contain 'output' exactly once")

    panel._reset()
    view._reset()
  end)

  it("2.3 setup({}) creates no buffers", function()
    reload_output.reload()
    local panel = require("nvim-dapper.panel.main")
    panel.setup({})
    local before_bufs = #vim.api.nvim_list_bufs()

    local view = require("nvim-dapper.views.output")
    view.setup({})

    assert.equals(before_bufs, #vim.api.nvim_list_bufs())
    panel._reset()
    view._reset()
  end)

  it("2.3 setup({}) does not allocate a namespace", function()
    reload_output.reload()
    local pool = require("nvim-dapper.extmark_pool")
    pcall(pool._reset)
    local panel = require("nvim-dapper.panel.main")
    panel.setup({})

    local concerns = {}
    local orig = pool.concern
    pool.concern = function(name)  -- luacheck: ignore
      concerns[#concerns + 1] = name
      return orig(name)
    end

    local view = require("nvim-dapper.views.output")
    view.setup({})

    pool.concern = orig  -- luacheck: ignore
    local n = 0
    for _, name in ipairs(concerns) do
      if name == "output-view" then n = n + 1 end
    end
    assert.equals(0, n, "namespace should not be allocated at setup time")

    panel._reset()
    view._reset()
  end)
end)
