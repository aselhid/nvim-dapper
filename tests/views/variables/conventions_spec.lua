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
end)
