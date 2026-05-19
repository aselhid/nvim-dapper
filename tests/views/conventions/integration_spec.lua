-- §6 end-to-end integration tests for view-conventions.
--
-- 6.1: mount each Phase 1 view in isolation and assert the type-aware
--      DapperVariables* family is fully linked. Only variables-view
--      exists in this repo today (stack/watches/breakpoints are still
--      proposals); the test is structured so additional views slot
--      into the list with no harness changes.
--
-- 6.2: re-mount cycle (mount → unmount → re-mount) of variables-view
--      does not raise on `hi default link` re-execution. The contract
--      is "install is idempotent across mount cycles"; the test trips
--      a CI failure if `_install_highlights()` ever throws on the
--      second pass (e.g. via a regressed flag).

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_variables = require("tests.helpers.reload_variables")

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

local function clear_family()
  for g in pairs(FAMILY) do
    pcall(function() vim.cmd("hi clear " .. g) end)
  end
end

local function assert_family_linked()
  for group, link in pairs(FAMILY) do
    local hl = vim.api.nvim_get_hl(0, { name = group, link = true })
    assert.equals(link, hl.link, group .. " not linked to " .. link)
  end
end

describe("view-conventions §6 integration", function()
  after_each(function()
    pcall(function() require("nvim-dapper.views.variables")._reset() end)
    pcall(function() require("nvim-dapper.panel.main")._reset() end)
    pcall(function() dap_stub.uninstall() end)
    H.teardown()
  end)

  it("6.1 variables-view mounted in isolation has every DapperVariables* group linked", function()
    clear_family()
    H.reset()
    H.setup()
    reload_variables.reload()
    dap_stub.install({ active = false })
    local panel = require("nvim-dapper.panel.main")
    panel.setup({})
    local view = require("nvim-dapper.views.variables")
    view.setup({})
    panel.open("variables")
    assert_family_linked()
  end)

  -- The remaining three Phase 1 views (stack, watches, breakpoints) are
  -- not yet implemented in this repo; once their `add-*` proposals
  -- archive, this block extends naturally. The harness above (clear →
  -- mount → assert) is reusable per view.

  it("6.2 mount → unmount → re-mount of variables-view raises no install errors", function()
    clear_family()
    H.reset()
    H.setup()
    reload_variables.reload()
    dap_stub.install({ active = false })
    local panel = require("nvim-dapper.panel.main")
    panel.setup({})
    local view = require("nvim-dapper.views.variables")
    view.setup({})

    -- Mount
    assert.has_no.errors(function() panel.open("variables") end)
    assert_family_linked()

    -- Unmount (panel.close() blurs the window but views stay mounted —
    -- the meaningful unmount path here is the view-level reset cycle
    -- followed by a fresh setup + open).
    panel.close()
    assert_family_linked()

    -- Re-mount after a reset cycle is exactly the path that surfaces
    -- regressions in the conventions-module install flag.
    pcall(function() view._reset() end)
    pcall(function() panel._reset() end)
    panel.setup({})
    view.setup({})
    assert.has_no.errors(function() panel.open("variables") end)
    assert_family_linked()
  end)
end)
