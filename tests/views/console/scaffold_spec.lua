-- Section 2 scaffolding: the five console-view module files load cleanly.

local reload_console = require("tests.helpers.reload_console")

describe("console-view scaffolding", function()
  before_each(function()
    reload_console.reload()
  end)

  it("the five module files exist and load without error", function()
    local ok_init,    init    = pcall(require, "nvim-dapper.views.console")
    local ok_entries, entries = pcall(require, "nvim-dapper.views.console.entries")
    local ok_fetch,   fetch   = pcall(require, "nvim-dapper.views.console.fetch")
    local ok_tree,    tree    = pcall(require, "nvim-dapper.views.console.tree")
    local ok_prompt,  prompt  = pcall(require, "nvim-dapper.views.console.prompt")
    assert.is_true(ok_init,    "init.lua failed: "    .. tostring(init))
    assert.is_true(ok_entries, "entries.lua failed: " .. tostring(entries))
    assert.is_true(ok_fetch,   "fetch.lua failed: "   .. tostring(fetch))
    assert.is_true(ok_tree,    "tree.lua failed: "    .. tostring(tree))
    assert.is_true(ok_prompt,  "prompt.lua failed: "  .. tostring(prompt))
    assert.is_function(init.setup)
    assert.is_function(fetch.submit)
    assert.is_function(entries.append_output)
    assert.is_function(tree.render)
    assert.is_function(prompt.read)
  end)

  it("requires nvim-dapper.views.conventions transitively", function()
    package.loaded["nvim-dapper.views.conventions"] = nil
    local _ = require("nvim-dapper.views.console")
    assert.is_not_nil(package.loaded["nvim-dapper.views.conventions"])
  end)

  it("no persist.lua exists (console view writes no on-disk state)", function()
    local ok = pcall(require, "nvim-dapper.views.console.persist")
    assert.is_false(ok)
  end)
end)
