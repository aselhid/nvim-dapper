-- Section 2 tests: prompt module & TextChanged guard.

local reload_repl = require("tests.helpers.reload_repl")

local function make_buf(lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines or { "> " })
  return buf
end

describe("repl-view prompt module", function()
  local prompt

  before_each(function()
    reload_repl.reload()
    prompt = require("nvim-dapper.views.repl.prompt")
  end)

  -- 2.5: prompt.read after prompt.clear returns ""
  it("2.5 prompt.read after prompt.clear returns empty string; last line is '> '", function()
    local buf = make_buf({ "line1", "> some text" })
    prompt.clear(buf)
    assert.equals("", prompt.read(buf))
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("> ", lines[#lines])
  end)

  it("2.5 prompt.read returns text trimmed after '> '", function()
    local buf = make_buf({ "line1", ">  1+1 " })
    -- read trims
    local text = prompt.read(buf)
    assert.equals("1+1", text)
  end)

  it("prompt.set replaces the text after '> '", function()
    local buf = make_buf({ "> old" })
    prompt.set(buf, "new text")
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("> new text", lines[1])
  end)

  it("prompt.set with empty string leaves '> '", function()
    local buf = make_buf({ "> old" })
    prompt.set(buf, "")
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("> ", lines[1])
  end)

  -- 2.4a: reverting flag short-circuits a second TextChanged
  it("2.4a reverting flag short-circuits re-entrant TextChanged", function()
    local buf = make_buf({ "auth line", "> " })
    vim.bo[buf].modifiable = true
    local render_count = 0
    local augroup = vim.api.nvim_create_augroup("ReplGuardTest", { clear = true })
    local auth_lines = { "auth line" }

    prompt.install_guard(buf, augroup,
      function() return auth_lines end,
      function(_b) render_count = render_count + 1 end
    )

    -- Simulate a non-prompt edit.
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "changed line" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })

    -- Schedule runs; render should fire exactly once.
    vim.wait(50, function() return render_count >= 1 end)
    assert.equals(1, render_count)
  end)

  -- 2.6: user deleting a transcript line is reverted
  it("2.6 deleting a transcript line is reverted on next scheduler tick", function()
    local buf = make_buf({ "entry1", "entry2", "> " })
    vim.bo[buf].modifiable = true
    local rendered = false
    local augroup = vim.api.nvim_create_augroup("ReplGuardTest2", { clear = true })
    local auth_lines = { "entry1", "entry2" }

    prompt.install_guard(buf, augroup,
      function() return auth_lines end,
      function(b)
        -- Revert: restore authoritative lines + prompt.
        vim.bo[b].modifiable = true
        vim.api.nvim_buf_set_lines(b, 0, -1, false,
          vim.list_extend(vim.deepcopy(auth_lines), { "> " }))
        rendered = true
      end
    )

    -- Delete the first transcript line.
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, {})
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })

    vim.wait(100, function() return rendered end)
    assert.is_true(rendered, "guard should have reverted the deletion")
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(3, #lines)
    assert.equals("entry1", lines[1])
    assert.equals("> ", lines[3])
  end)

  -- 2.7: user typing in prompt does NOT trigger re-render
  it("2.7 editing the prompt line does not trigger re-render", function()
    local buf = make_buf({ "entry1", "> " })
    vim.bo[buf].modifiable = true
    local render_count = 0
    local augroup = vim.api.nvim_create_augroup("ReplGuardTest3", { clear = true })
    local auth_lines = { "entry1" }

    prompt.install_guard(buf, augroup,
      function() return auth_lines end,
      function(_b) render_count = render_count + 1 end
    )

    -- Edit only the prompt line (line 2 = index 1).
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "> 1+1" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    vim.wait(50, function() return false end)
    assert.equals(0, render_count)
  end)

  -- 2.8: :%d is reverted
  it("2.8 wiping the entire buffer is reverted", function()
    local buf = make_buf({ "entry1", "entry2", "> " })
    vim.bo[buf].modifiable = true
    local rendered = false
    local augroup = vim.api.nvim_create_augroup("ReplGuardTest4", { clear = true })
    local auth_lines = { "entry1", "entry2" }

    prompt.install_guard(buf, augroup,
      function() return auth_lines end,
      function(b)
        vim.bo[b].modifiable = true
        vim.api.nvim_buf_set_lines(b, 0, -1, false,
          vim.list_extend(vim.deepcopy(auth_lines), { "> " }))
        rendered = true
      end
    )

    -- Simulate :%d (clear all lines).
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })

    vim.wait(100, function() return rendered end)
    assert.is_true(rendered)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(3, #lines)
    assert.equals("entry1", lines[1])
    assert.equals("> ", lines[3])
  end)
end)
