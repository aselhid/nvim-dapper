-- Tests for the two view-conventions CI lint rules added by
-- extract-view-conventions-module §5:
--
--   * conventions-shadow: rejects re-derivation of the published
--     conventions table from any file under lua/nvim-dapper/ outside
--     the canonical conventions module file.
--
--   * old-conventions-path: rejects calls to
--     require("nvim-dapper.views.variables.conventions") anywhere in
--     the codebase (the legacy path is dead).
--
-- The lint module exports `lint_file`-style helpers indirectly; to test
-- it without spawning a subprocess we drive its internal rule functions
-- via a small reload helper. The lint script is plain Lua, so a stock
-- Neovim Lua context can `dofile` it.

local lint_path = (vim.fn.getcwd() or ".") .. "/scripts/lint.lua"

-- `scripts/lint.lua` is plain Lua and exposes its rule functions on
-- `M._test_hooks` for exactly this purpose. dofile is the simplest path
-- in to a non-package-rooted script (it lives under scripts/, not lua/).
local function load_lint()
  local M = dofile(lint_path)
  return M._test_hooks
end

describe("view-conventions CI lint rules", function()
  local lint
  before_each(function() lint = load_lint() end)

  it("5.2 require('nvim-dapper.views.variables.conventions') is rejected", function()
    local src = [[local c = require("nvim-dapper.views.variables.conventions")]]
    local violations = lint.rule_old_conventions_path(src)
    assert.equals(1, #violations)
    assert.equals("old-conventions-path", violations[1].rule)
  end)

  it("5.2 require('nvim-dapper.views.conventions') is accepted", function()
    local src = [[local c = require("nvim-dapper.views.conventions")]]
    local violations = lint.rule_old_conventions_path(src)
    assert.equals(0, #violations)
  end)

  it("5.1 a re-derived conventions table is rejected outside the conventions module", function()
    local src = [[
local M = {
  tree           = { indent_step = 2 },
  actions        = { "expand" },
  empty_states   = { ["no-session"] = "x" },
  loading        = { format = "..." },
  jump_to_source = { name = "jump-to-source" },
  retry          = { name = "retry" },
}
return M
]]
    local tokens = lint.tokenize(src)
    local v = lint.rule_conventions_shadow(tokens,
      "/Users/x/proj/lua/nvim-dapper/views/variables/init.lua")
    assert.equals(1, #v)
    assert.equals("conventions-shadow", v[1].rule)
  end)

  it("5.1 the canonical conventions module file is exempt", function()
    local src = [[
local M_data = {
  tree           = {},
  actions        = {},
  empty_states   = {},
  loading        = {},
  jump_to_source = {},
  retry          = {},
}
return M_data
]]
    local tokens = lint.tokenize(src)
    local v = lint.rule_conventions_shadow(tokens,
      "/Users/x/proj/lua/nvim-dapper/views/conventions.lua")
    assert.equals(0, #v)
  end)

  it("5.1 reading the conventions surface via dot-access does NOT trip the rule", function()
    -- Consumer pattern: `conventions.tree`, `conventions.actions`, etc.
    -- These are dot-accesses, not key definitions; the rule must not fire.
    local src = [[
local conventions = require("nvim-dapper.views.conventions")
local function f()
  print(conventions.tree)
  print(conventions.actions)
  print(conventions.empty_states)
  print(conventions.loading)
  print(conventions.jump_to_source)
  print(conventions.retry)
end
]]
    local tokens = lint.tokenize(src)
    local v = lint.rule_conventions_shadow(tokens,
      "/Users/x/proj/lua/nvim-dapper/views/variables/init.lua")
    assert.equals(0, #v)
  end)

  it("5.3 no source file under lua/ references the dead path", function()
    -- Live-codebase check: lint.lua's own source intentionally NAMES the
    -- dead path (in the violation message + comment). Outside scripts/
    -- and docs/, no file may reference it. Walk lua/ and confirm.
    local handle = io.popen("grep -rln 'nvim-dapper\\.views\\.variables\\.conventions' lua 2>/dev/null")
    if not handle then return end -- grep unavailable in this sandbox
    local result = handle:read("*a") or ""
    handle:close()
    assert.equals("", result, "found old-path references under lua/:\n" .. result)
  end)
end)
