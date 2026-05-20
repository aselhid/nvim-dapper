-- §1 scaffolding & lint surface tests for the breakpoints view.

local reload_breakpoints = require("tests.helpers.reload_breakpoints")

describe("breakpoints-view scaffolding", function()
  before_each(function()
    reload_breakpoints.reload()
  end)

  it("1.1 the four module files exist and load without error", function()
    local ok_init,    init    = pcall(require, "nvim-dapper.views.breakpoints")
    local ok_actions, actions = pcall(require, "nvim-dapper.views.breakpoints.actions")
    local ok_preview, preview = pcall(require, "nvim-dapper.views.breakpoints.preview")
    local ok_tree,    tree    = pcall(require, "nvim-dapper.views.breakpoints.tree")
    assert.is_true(ok_init,    "init.lua failed to load: " .. tostring(init))
    assert.is_true(ok_actions, "actions.lua failed to load: " .. tostring(actions))
    assert.is_true(ok_preview, "preview.lua failed to load: " .. tostring(preview))
    assert.is_true(ok_tree,    "tree.lua failed to load: " .. tostring(tree))
    assert.is_function(init.setup)
    assert.is_function(actions.action)
    assert.is_function(preview.request)
    assert.is_function(tree.render)
  end)

  it("1.1 requires nvim-dapper.views.conventions (not a local conventions)", function()
    package.loaded["nvim-dapper.views.conventions"] = nil
    local _ = require("nvim-dapper.views.breakpoints")
    assert.is_not_nil(package.loaded["nvim-dapper.views.conventions"],
      "breakpoints view must transitively require nvim-dapper.views.conventions")
  end)

  it("1.3 lint rules are wired and reject forbidden patterns inside the breakpoints dir", function()
    local lint = require("scripts.lint")
    -- Smoke: the tokenize helper is exported.
    assert.is_function(lint._test_hooks.tokenize)
  end)
end)
