-- Section 2.4 tests: fetch state module for nvim-dapper.views.output.

local reload_output = require("tests.helpers.reload_output")

describe("output-view fetch state module", function()
  local fetch

  before_each(function()
    reload_output.reload()
    fetch = require("nvim-dapper.views.output.fetch")
    fetch._reset()
    fetch._inject({ panel = nil, config = { max_lines = 1000, debounce_ms = 0 } })
  end)

  after_each(function()
    fetch._reset()
  end)

  it("2.4 append adds one entry for a plain text string", function()
    fetch.append("stdout", "hello", nil, nil, nil)
    assert.equals(1, #fetch._entries())
    assert.equals("stdout", fetch._entries()[1].category)
    assert.equals("hello",  fetch._entries()[1].text)
  end)

  it("2.4 append splits newline-embedded text into multiple entries", function()
    fetch.append("stdout", "line1\nline2\n", nil, nil, nil)
    assert.equals(2, #fetch._entries())
    assert.equals("line1", fetch._entries()[1].text)
    assert.equals("line2", fetch._entries()[2].text)
  end)

  it("2.4 append preserves category on split entries", function()
    fetch.append("stderr", "a\nb\n", nil, nil, nil)
    assert.equals("stderr", fetch._entries()[1].category)
    assert.equals("stderr", fetch._entries()[2].category)
  end)

  it("2.4 entries beyond max_lines are trimmed from the front", function()
    fetch._reset()
    fetch._inject({ panel = nil, config = { max_lines = 3, debounce_ms = 0 } })
    fetch.append("stdout", "1", nil, nil, nil)
    fetch.append("stdout", "2", nil, nil, nil)
    fetch.append("stdout", "3", nil, nil, nil)
    fetch.append("stdout", "4", nil, nil, nil)
    local ents = fetch._entries()
    assert.equals(3, #ents)
    assert.equals("2", ents[1].text)
    assert.equals("3", ents[2].text)
    assert.equals("4", ents[3].text)
  end)

  it("2.4 clear empties the entry list", function()
    fetch.append("stdout", "hello", nil, nil, nil)
    assert.equals(1, #fetch._entries())
    fetch.clear()
    assert.equals(0, #fetch._entries())
  end)

  it("2.4 snapshot returns a copy; mutations to copy do not affect internal state", function()
    fetch.append("stdout", "hello", nil, nil, nil)
    local snap = fetch.snapshot()
    assert.equals(1, #snap)
    snap[1] = nil
    assert.equals(1, #fetch._entries(), "internal entries should be unaffected by mutation of snapshot")
  end)

  it("2.4 snapshot length equals internal entries length", function()
    fetch.append("stdout", "a", nil, nil, nil)
    fetch.append("stderr", "b", nil, nil, nil)
    local snap = fetch.snapshot()
    assert.equals(2, #snap)
  end)

  it("2.4 append preserves source location on each split entry", function()
    local src = { path = "/foo/bar.py" }
    fetch.append("stdout", "line1\nline2\n", src, 42, 7)
    assert.equals(src,  fetch._entries()[1].source)
    assert.equals(42,   fetch._entries()[1].line)
    assert.equals(7,    fetch._entries()[1].column)
    assert.equals(src,  fetch._entries()[2].source)
  end)
end)
