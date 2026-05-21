-- Section 6.4-6.7 tests: rendering & tree for nvim-dapper.views.output.

local reload_output = require("tests.helpers.reload_output")

local function fresh()
  reload_output.reload()
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  return panel
end

describe("output-view rendering", function()
  local panel, view, ns, buf

  before_each(function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    panel.open("output")
    buf = vim.api.nvim_win_get_buf(panel.get_win())
    local pool = require("nvim-dapper.extmark_pool")
    ns = pool.concern("output-view")
  end)

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
  end)

  -- 6.4: two entries produce exactly two buffer lines
  it("6.4 render with two entries produces exactly two buffer lines", function()
    local tree = require("nvim-dapper.views.output.tree")
    local entries = {
      { category = "stdout", text = "hello" },
      { category = "stderr", text = "world" },
    }
    tree.render(buf, ns, entries)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(2, #lines)
    assert.equals("hello", lines[1])
    assert.equals("world", lines[2])
  end)

  -- 6.4: buffer text contains no prefix characters (prefix is extmark only)
  it("6.4 buffer text does not contain the category prefix characters", function()
    local tree = require("nvim-dapper.views.output.tree")
    local entries = { { category = "stdout", text = "hello" } }
    tree.render(buf, ns, entries)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("hello", lines[1])
    assert.is_falsy(lines[1]:find("%[out%]"), "prefix should not appear in buffer text")
  end)

  -- 6.5: extmarks include correct category pill for stdout entry
  it("6.5 stdout entry has [out] extmark with DapperOutputStdout highlight", function()
    local tree = require("nvim-dapper.views.output.tree")
    local entries = { { category = "stdout", text = "hello" } }
    tree.render(buf, ns, entries)
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns.id, { 0, 0 }, { 0, -1 }, { details = true })
    assert.is_true(#marks >= 1, "expected at least one extmark on line 0")
    local found = false
    for _, m in ipairs(marks) do
      local details = m[4]
      if details and details.virt_text then
        for _, vt in ipairs(details.virt_text) do
          if vt[1] == "[out] " and vt[2] == "DapperOutputStdout" then
            found = true
          end
        end
      end
    end
    assert.is_true(found, "expected [out] / DapperOutputStdout virtual text extmark")
  end)

  it("6.5 stderr entry has [err] extmark with DapperOutputStderr highlight", function()
    local tree = require("nvim-dapper.views.output.tree")
    local entries = { { category = "stderr", text = "oops" } }
    tree.render(buf, ns, entries)
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns.id, { 0, 0 }, { 0, -1 }, { details = true })
    local found = false
    for _, m in ipairs(marks) do
      local details = m[4]
      if details and details.virt_text then
        for _, vt in ipairs(details.virt_text) do
          if vt[1] == "[err] " and vt[2] == "DapperOutputStderr" then
            found = true
          end
        end
      end
    end
    assert.is_true(found, "expected [err] / DapperOutputStderr virtual text extmark")
  end)

  -- 6.6: render with empty entries shows empty-state line
  it("6.6 render with empty entries shows non-empty buffer (empty-state placeholder)", function()
    local tree = require("nvim-dapper.views.output.tree")
    tree.render(buf, ns, {})
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    assert.is_truthy(#lines[1] > 0, "empty-state line should be non-empty")
  end)

  -- 6.7: buffer is not modifiable after render
  it("6.7 buffer modifiable is false after render completes", function()
    local tree = require("nvim-dapper.views.output.tree")
    tree.render(buf, ns, { { category = "stdout", text = "hello" } })
    assert.equals(false, vim.bo[buf].modifiable)
  end)

  it("6.7 buffer modifiable is false after empty-state render", function()
    local tree = require("nvim-dapper.views.output.tree")
    tree.render(buf, ns, {})
    assert.equals(false, vim.bo[buf].modifiable)
  end)

  -- entry_at_line and transcript_lines
  it("entry_at_line returns the correct entry for a given 1-based row", function()
    local tree = require("nvim-dapper.views.output.tree")
    local entries = {
      { category = "stdout", text = "a" },
      { category = "stderr", text = "b" },
    }
    assert.same(entries[1], tree.entry_at_line(entries, 1))
    assert.same(entries[2], tree.entry_at_line(entries, 2))
    assert.is_nil(tree.entry_at_line(entries, 3))
  end)

  it("transcript_lines returns max(1, #entries)", function()
    local tree = require("nvim-dapper.views.output.tree")
    assert.equals(1, tree.transcript_lines({}))
    assert.equals(1, tree.transcript_lines({ { category = "stdout", text = "x" } }))
    assert.equals(3, tree.transcript_lines({
      { category = "stdout", text = "a" },
      { category = "stdout", text = "b" },
      { category = "stdout", text = "c" },
    }))
  end)
end)
