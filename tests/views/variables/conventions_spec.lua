-- Section 2 tests for nvim-dapper.views.variables.conventions.

describe("variables-view conventions", function()
  local conventions

  before_each(function()
    package.loaded["nvim-dapper.views.variables.conventions"] = nil
    conventions = require("nvim-dapper.views.variables.conventions")
  end)

  it("2.3 exports the six named tables", function()
    for _, k in ipairs({ "tree", "actions", "empty_states", "loading", "jump_to_source", "retry" }) do
      assert.is_not_nil(conventions[k], "missing field: " .. k)
    end
  end)

  it("2.3 conventions.actions contains exactly the six convention names with load-more absent", function()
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
    for _, name in ipairs(got) do
      assert.is_not.equal("load-more", name)
    end
  end)

  it("2.3 conventions table is frozen against mutation", function()
    assert.has_error(function() conventions.tree = "boom" end)
    -- Children are returned as deep copies, so mutating the *copy* is fine
    -- and must not leak back into the shared surface.
    local copy = conventions.empty_states
    copy["no-session"] = "boom"
    assert.is_not.equal("boom", conventions.empty_states["no-session"])
  end)

  it("2.1 tree exposes the documented marker glyphs and indent step", function()
    assert.equals(2, conventions.tree.indent_step)
    assert.equals("▸", conventions.tree.marker_collapsed)
    assert.equals("▾", conventions.tree.marker_expanded)
  end)

  it("2.1 empty_states exposes the three named wordings", function()
    for _, k in ipairs({ "no-session", "session-pending", "no-data" }) do
      local v = conventions.empty_states[k]
      assert.is_string(v)
      assert.is_true(#v > 0)
    end
    assert.equals("DapperVariablesMeta", conventions.empty_states.highlight_group)
  end)

  it("2.1 retry surface names DapperVariablesError as the highlight group", function()
    assert.equals("DapperVariablesError", conventions.retry.highlight_group)
    assert.equals("retry", conventions.retry.action_name)
  end)

  it("2.4 highlight groups are hi-default-link-ed at first mount and re-mount preserves user overrides", function()
    -- This test exercises the mounting path, so it needs a panel, session
    -- harness, and dap stub. Done inline rather than in lifecycle_spec
    -- because the assertion target is conventions/highlight installation.
    local H = require("tests.session.mock_adapter")
    local dap_stub = require("tests.helpers.dap_stub")
    local reload_variables = require("tests.helpers.reload_variables")

    H.reset()
    H.setup()
    reload_variables.reload()
    dap_stub.install({ active = false })
    local panel = require("nvim-dapper.panel.main")
    panel.setup({})

    -- Pre-define one group with a concrete (non-default) value. `hi default
    -- link` must NOT override a concrete definition, so this value must
    -- survive both first mount and re-mount.
    vim.api.nvim_set_hl(0, "DapperVariablesString", { fg = "#ff0000", default = false })

    local view = require("nvim-dapper.views.variables")
    view.setup({})

    -- First mount.
    panel.open("variables")

    -- All groups must now exist (the un-overridden ones via `hi default link`).
    for _, entry in ipairs({
      "DapperVariablesString", "DapperVariablesNumber", "DapperVariablesBoolean",
      "DapperVariablesFunction", "DapperVariablesNullish", "DapperVariablesObject",
      "DapperVariablesError", "DapperVariablesName", "DapperVariablesMeta",
    }) do
      local hl = vim.api.nvim_get_hl(0, { name = entry, link = false })
      assert.is_table(hl)
    end

    -- Pre-defined group survived: fg is still red.
    local s = vim.api.nvim_get_hl(0, { name = "DapperVariablesString", link = false })
    assert.equals(0xff0000, s.fg)

    -- Re-mount: close, then re-open. User override must still survive.
    panel.close()
    panel.open("variables")
    s = vim.api.nvim_get_hl(0, { name = "DapperVariablesString", link = false })
    assert.equals(0xff0000, s.fg)

    pcall(function() view._reset() end)
    pcall(function() panel._reset() end)
    dap_stub.uninstall()
    H.teardown()
    -- Clean up the test-installed highlight.
    pcall(function() vim.api.nvim_set_hl(0, "DapperVariablesString", {}) end)
  end)
end)
