-- §1 scaffolding & lint surface tests for the stack view.

local reload_stack = require("tests.helpers.reload_stack")

describe("stack-view scaffolding", function()
  before_each(function()
    reload_stack.reload()
  end)

  it("1.1 the four module files exist and load without error", function()
    local ok_init,    init    = pcall(require, "nvim-dapper.views.stack")
    local ok_actions, actions = pcall(require, "nvim-dapper.views.stack.actions")
    local ok_fetch,   fetch   = pcall(require, "nvim-dapper.views.stack.fetch")
    local ok_tree,    tree    = pcall(require, "nvim-dapper.views.stack.tree")
    assert.is_true(ok_init,    "init.lua failed to load: " .. tostring(init))
    assert.is_true(ok_actions, "actions.lua failed to load: " .. tostring(actions))
    assert.is_true(ok_fetch,   "fetch.lua failed to load: " .. tostring(fetch))
    assert.is_true(ok_tree,    "tree.lua failed to load: " .. tostring(tree))
    assert.is_function(init.setup)
    assert.is_function(actions.action)
    assert.is_function(fetch.snapshot)
    assert.is_function(tree.render_tree)
  end)

  it("1.1 requires nvim-dapper.views.conventions (not a local conventions)", function()
    package.loaded["nvim-dapper.views.conventions"] = nil
    local _ = require("nvim-dapper.views.stack")
    assert.is_not_nil(package.loaded["nvim-dapper.views.conventions"],
      "stack view must transitively require nvim-dapper.views.conventions")
  end)

  it("1.3 lint rules are wired and the tokenizer is exported", function()
    local lint = require("scripts.lint")
    assert.is_function(lint._test_hooks.tokenize)
  end)
end)
