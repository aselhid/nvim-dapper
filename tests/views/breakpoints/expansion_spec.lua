-- §8 expansion-state preservation tests.

local reload_breakpoints = require("tests.helpers.reload_breakpoints")

describe("breakpoints-view expansion preservation", function()
  before_each(function() reload_breakpoints.reload() end)

  it("8.3 collapsed source-file parent stays collapsed on new bp added to same file", function()
    local tree = require("nvim-dapper.views.breakpoints.tree")
    local exp = { paths = { ["/a.ts"] = false }, fn = nil, ex = nil }
    local rows1 = tree.build_rows({
      source_bps = { { id = 1, source_path = "/a.ts", line = 1, enabled = true } },
      fn_bps = {}, ex_filters = {}, expansion = exp, show_disabled = true,
    })
    -- Count source-bp children — should be 0 because parent is collapsed.
    local children = 0
    for _, r in ipairs(rows1) do
      if r.kind == "source-bp" then children = children + 1 end
    end
    assert.equals(0, children)

    -- After adding another bp to the same file, parent stays collapsed.
    local rows2 = tree.build_rows({
      source_bps = {
        { id = 1, source_path = "/a.ts", line = 1, enabled = true },
        { id = 2, source_path = "/a.ts", line = 9, enabled = true },
      },
      fn_bps = {}, ex_filters = {}, expansion = exp, show_disabled = true,
    })
    children = 0
    for _, r in ipairs(rows2) do
      if r.kind == "source-bp" then children = children + 1 end
    end
    assert.equals(0, children)
  end)

  it("8.4 previously expanded source path with no remaining bps is silently dropped", function()
    local tree = require("nvim-dapper.views.breakpoints.tree")
    local exp = { paths = { ["/a.ts"] = true }, fn = nil, ex = nil }
    local rows = tree.build_rows({
      source_bps = {},
      fn_bps = {}, ex_filters = {}, expansion = exp, show_disabled = true,
    })
    local has_a_ts_parent = false
    for _, r in ipairs(rows) do
      if r.kind == "source-parent" and r.path == "/a.ts" then has_a_ts_parent = true end
    end
    assert.is_false(has_a_ts_parent)
  end)
end)
