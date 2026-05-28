-- Section 2 tests for nvim-dapper.views.conventions (the shared
-- view-author conventions module extracted by
-- extract-view-conventions-module).

describe("view-conventions module", function()
  local conventions

  before_each(function()
    package.loaded["nvim-dapper.views.conventions"] = nil
    conventions = require("nvim-dapper.views.conventions")
  end)

  -- 2.5 The six named tables are present on the returned table.
  it("2.5 exports the six named tables", function()
    for _, k in ipairs({ "tree", "actions", "empty_states", "loading", "jump_to_source", "retry" }) do
      assert.is_not_nil(conventions[k], "missing field: " .. k)
    end
  end)

  -- 2.6 `conventions.actions` contains exactly the six universal action
  -- names; `load-more` and view-specific actions are explicitly absent.
  it("2.6 conventions.actions contains exactly the six universal action names", function()
    local expected = {
      "expand", "collapse", "expand-all-children", "collapse-all-children",
      "jump-to-source", "retry",
    }
    local got = {}
    for _, name in ipairs(conventions.actions) do got[#got + 1] = name end
    table.sort(got)
    local want = {}
    for _, name in ipairs(expected) do want[#want + 1] = name end
    table.sort(want)
    assert.same(want, got)

    -- View-specific actions explicitly absent from the universal set.
    local FORBIDDEN = {
      "load-more", "add-watch", "remove-watch", "edit-watch-expression",
      "toggle-enabled", "remove", "edit-condition", "jump-to-frame",
    }
    local universal_set = {}
    for _, n in ipairs(got) do universal_set[n] = true end
    for _, banned in ipairs(FORBIDDEN) do
      assert.is_nil(universal_set[banned], banned .. " must not appear in conventions.actions")
    end
  end)

  -- 2.7 Attempting `conventions.tree = {}` raises (frozen table).
  it("2.7 conventions table is frozen against top-level mutation", function()
    assert.has_error(function() conventions.tree = {} end)
    assert.has_error(function() conventions.actions = {} end)
    assert.has_error(function() conventions.empty_states = "boom" end)

    -- Children are returned as deep copies, so mutating the *copy* is
    -- fine and must not leak back into the shared surface.
    local copy = conventions.empty_states
    copy["no-session"] = "boom"
    assert.is_not.equal("boom", conventions.empty_states["no-session"])
  end)

  -- 2.8 Two requires return the same module table (singleton).
  it("2.8 require returns the same module table across calls", function()
    local a = require("nvim-dapper.views.conventions")
    local b = require("nvim-dapper.views.conventions")
    assert.equals(a, b)
  end)

  -- 2.9 After require, every DapperVariables* group named in the spec
  -- exists with the documented hi default link default.
  --
  -- The before_each `package.loaded[...] = nil` ensures the new chunk
  -- runs install fresh in this spec. We do NOT pre-clear groups via
  -- `nvim_set_hl(0, X, {})` because that puts groups in a "cleared"
  -- state that silently blocks `hi default link`. That edge case is the
  -- domain of `_reset()` (exercised by 2.10), not the install path.
  it("2.9 hi default link defaults are installed at first require", function()
    -- Force a clean baseline via `hi clear` (NOT nvim_set_hl({}), which
    -- blocks subsequent `hi default link`) so the install branch we
    -- exercise is the documented one.
    local family = {
      DapperVariablesString   = "String",
      DapperVariablesNumber   = "Number",
      DapperVariablesBoolean  = "Boolean",
      DapperVariablesFunction = "Function",
      DapperVariablesNullish  = "Constant",
      DapperVariablesObject   = "Type",
      DapperVariablesError    = "DiagnosticError",
      DapperVariablesName     = "Identifier",
      DapperVariablesMeta     = "Comment",
    }
    for group in pairs(family) do
      pcall(function() vim.cmd("hi clear " .. group) end)
    end

    package.loaded["nvim-dapper.views.conventions"] = nil
    require("nvim-dapper.views.conventions")

    for group, link in pairs(family) do
      local hl = vim.api.nvim_get_hl(0, { name = group, link = true })
      assert.is_table(hl, group .. " has no highlight")
      assert.equals(link, hl.link, group .. " not linked to " .. link)
    end
  end)

  -- 2.10 `_reset()` restores defaults without raising — even when a
  -- group has been forcibly cleared via `nvim_set_hl(0, X, {})`. The
  -- `_reset` hook is documented as exactly the path that recovers from
  -- such test mucking (an `hi clear` + re-link, vs the gentle install).
  it("2.10 _reset re-installs defaults without raising", function()
    pcall(function() vim.api.nvim_set_hl(0, "DapperVariablesString", {}) end)
    assert.has_no.errors(function() conventions._reset() end)
    local hl = vim.api.nvim_get_hl(0, { name = "DapperVariablesString", link = true })
    assert.equals("String", hl.link)
  end)

  -- 3.5 Variables-view mounted alone still has every DapperVariables*
  -- group default-linked correctly. (The view requires the conventions
  -- module at module load; the install runs transitively.)
  it("3.5 variables-view module load installs the family transitively", function()
    local FAMILY = {
      DapperVariablesString   = "String",
      DapperVariablesNumber   = "Number",
      DapperVariablesBoolean  = "Boolean",
      DapperVariablesFunction = "Function",
      DapperVariablesNullish  = "Constant",
      DapperVariablesObject   = "Type",
      DapperVariablesError    = "DiagnosticError",
      DapperVariablesName     = "Identifier",
      DapperVariablesMeta     = "Comment",
    }
    for group in pairs(FAMILY) do
      pcall(function() vim.cmd("hi clear " .. group) end)
    end

    -- Drop both modules from the require cache, then require the view —
    -- that transitively requires the conventions module, which installs.
    package.loaded["nvim-dapper.views.conventions"] = nil
    package.loaded["nvim-dapper.views.variables"]   = nil
    package.loaded["nvim-dapper.views.variables.actions"]  = nil
    package.loaded["nvim-dapper.views.variables.fetch"]    = nil
    package.loaded["nvim-dapper.views.variables.tree"]     = nil
    require("nvim-dapper.views.variables")

    for group, link in pairs(FAMILY) do
      local hl = vim.api.nvim_get_hl(0, { name = group, link = true })
      assert.equals(link, hl.link, group .. " not linked to " .. link)
    end
  end)

  -- 3.6 A consumer that requires ONLY the conventions module (no
  -- variables-view), e.g. a future sibling view mounted while the user
  -- has disabled variables-view in setup, still observes the installed
  -- highlight family. The install lives on the conventions module, not
  -- on which view mounts first.
  it("3.6 conventions-only require installs the family without variables-view", function()
    local FAMILY = {
      DapperVariablesString   = "String",
      DapperVariablesMeta     = "Comment",
      DapperVariablesError    = "DiagnosticError",
    }
    for group in pairs(FAMILY) do
      pcall(function() vim.cmd("hi clear " .. group) end)
    end

    package.loaded["nvim-dapper.views.conventions"] = nil
    require("nvim-dapper.views.conventions")

    for group, link in pairs(FAMILY) do
      local hl = vim.api.nvim_get_hl(0, { name = group, link = true })
      assert.equals(link, hl.link, group .. " not linked to " .. link)
    end
  end)

  it("reruns default-link installation after ColorScheme", function()
    local orig_cmd = vim.cmd
    local commands = {}
    vim.cmd = function(cmd)
      commands[#commands + 1] = cmd
      return orig_cmd(cmd)
    end

    vim.api.nvim_exec_autocmds("ColorScheme", {})

    vim.cmd = orig_cmd
    local saw_default_link = false
    for _, cmd in ipairs(commands) do
      if cmd == "hi default link DapperVariablesString String" then
        saw_default_link = true
        break
      end
    end
    assert.is_true(saw_default_link)
  end)

  it("preserves an explicit colorscheme relink after ColorScheme", function()
    vim.cmd("hi default link MyDapperString String")
    vim.cmd("hi link DapperVariablesString MyDapperString")

    vim.api.nvim_exec_autocmds("ColorScheme", {})

    local hl = vim.api.nvim_get_hl(0, { name = "DapperVariablesString", link = true })
    assert.equals("MyDapperString", hl.link)
  end)
end)
