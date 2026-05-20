-- §7 render shape tests for the breakpoints view.

local reload_breakpoints = require("tests.helpers.reload_breakpoints")

describe("breakpoints-view rendering", function()
  before_each(function() reload_breakpoints.reload() end)

  it("7.8 source breakpoints group by file; counts match", function()
    local tree = require("nvim-dapper.views.breakpoints.tree")
    local rows = tree.build_rows({
      source_bps = {
        { id = 1, source_path = "/a.ts", line = 1, enabled = true, verified = true },
        { id = 2, source_path = "/a.ts", line = 5, enabled = true, verified = true },
        { id = 3, source_path = "/b.ts", line = 2, enabled = true, verified = true },
      },
      fn_bps = {},
      ex_filters = {},
      expansion = { paths = {}, fn = nil, ex = nil },
      show_disabled = true,
    })
    local parents, bps_in_a, bps_in_b = 0, 0, 0
    for _, r in ipairs(rows) do
      if r.kind == "source-parent" then parents = parents + 1
      elseif r.kind == "source-bp" then
        if r.path == "/a.ts" then bps_in_a = bps_in_a + 1
        elseif r.path == "/b.ts" then bps_in_b = bps_in_b + 1 end
      end
    end
    assert.equals(2, parents)
    assert.equals(2, bps_in_a)
    assert.equals(1, bps_in_b)
  end)

  it("7.9 function breakpoints render under exactly one parent", function()
    local tree = require("nvim-dapper.views.breakpoints.tree")
    local rows = tree.build_rows({
      source_bps = {},
      fn_bps = {
        { id = 10, name = "foo", enabled = true, verified = true },
        { id = 11, name = "bar", enabled = true, verified = true },
      },
      ex_filters = {},
      expansion = { paths = {}, fn = nil, ex = nil },
      show_disabled = true,
    })
    local fn_parents, fn_children = 0, 0
    for _, r in ipairs(rows) do
      if r.kind == "fn-parent" then fn_parents = fn_parents + 1 end
      if r.kind == "fn-bp" then fn_children = fn_children + 1 end
    end
    assert.equals(1, fn_parents)
    assert.equals(2, fn_children)
  end)

  it("7.13 show_disabled = false omits disabled rows", function()
    local tree = require("nvim-dapper.views.breakpoints.tree")
    local rows = tree.build_rows({
      source_bps = {
        { id = 1, source_path = "/a.ts", line = 1, enabled = true,  verified = true },
        { id = 2, source_path = "/a.ts", line = 5, enabled = false, verified = true },
      },
      fn_bps = {},
      ex_filters = {},
      expansion = { paths = {}, fn = nil, ex = nil },
      show_disabled = false,
    })
    local children = 0
    for _, r in ipairs(rows) do
      if r.kind == "source-bp" then children = children + 1 end
    end
    assert.equals(1, children)
  end)
end)
