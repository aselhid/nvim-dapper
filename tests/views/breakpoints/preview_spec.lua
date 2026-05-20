-- §6 lazy source-line preview tests for the breakpoints view.

local reload_breakpoints = require("tests.helpers.reload_breakpoints")

describe("breakpoints-view preview cache", function()
  before_each(function() reload_breakpoints.reload() end)

  it("6.5/6.8 unreadable file is rendered as em-dash without raising", function()
    local preview = require("nvim-dapper.views.breakpoints.preview")
    preview._seed("/nonexistent-path", false)
    local got, status = preview.get_line("/nonexistent-path", 1)
    assert.is_nil(got)
    assert.equals("unreadable", status)
  end)

  it("6.7 cache survives lookup; ready lines are returned verbatim", function()
    local preview = require("nvim-dapper.views.breakpoints.preview")
    preview._seed("/tmp/x.txt", { "alpha", "beta", "gamma" }, 12345)
    local got, status = preview.get_line("/tmp/x.txt", 2)
    assert.equals("ready", status)
    assert.equals("beta", got)
    assert.equals(1, preview._cache_size())
  end)
end)
