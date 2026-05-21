-- Section 1 tests: scaffolding & lint surface for nvim-dapper.views.repl.

local reload_repl = require("tests.helpers.reload_repl")

describe("repl-view scaffolding", function()
  before_each(function()
    reload_repl.reload()
  end)

  it("1.1 the four module files exist and load without error", function()
    local ok_init,   init   = pcall(require, "nvim-dapper.views.repl")
    local ok_fetch,  fetch  = pcall(require, "nvim-dapper.views.repl.fetch")
    local ok_tree,   tree   = pcall(require, "nvim-dapper.views.repl.tree")
    local ok_prompt, prompt = pcall(require, "nvim-dapper.views.repl.prompt")
    assert.is_true(ok_init,   "init.lua failed: " .. tostring(init))
    assert.is_true(ok_fetch,  "fetch.lua failed: " .. tostring(fetch))
    assert.is_true(ok_tree,   "tree.lua failed: "  .. tostring(tree))
    assert.is_true(ok_prompt, "prompt.lua failed: " .. tostring(prompt))
    assert.is_function(init.setup)
    assert.is_function(fetch.submit)
    assert.is_function(tree.render)
    assert.is_function(prompt.read)
  end)

  it("1.1 no persist.lua exists (v1 writes no on-disk state)", function()
    local ok = pcall(require, "nvim-dapper.views.repl.persist")
    assert.is_false(ok, "persist.lua must not exist for the REPL view")
  end)

  it("1.1 requires nvim-dapper.views.conventions transitively", function()
    package.loaded["nvim-dapper.views.conventions"] = nil
    local _ = require("nvim-dapper.views.repl")
    assert.is_not_nil(
      package.loaded["nvim-dapper.views.conventions"],
      "repl view must transitively require nvim-dapper.views.conventions"
    )
  end)
end)
