-- Section 2 (tasks 2.7, 2.8, 2.11): transcript protection + prompt prefix + highlights.

local H              = require("tests.session.mock_adapter")
local dap_stub       = require("tests.helpers.dap_stub")
local reload_console = require("tests.helpers.reload_console")

local function fresh()
  H.reset(); H.setup()
  reload_console.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

local function prompt_decoration_mark(buf)
  for _, ns in pairs(vim.api.nvim_get_namespaces()) do
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    for _, mark in ipairs(marks) do
      local details = mark[4]
      if details and details.virt_text then
        for _, vt in ipairs(details.virt_text) do
          if vt[1] == "> " and vt[2] == "DapperVariablesMeta" then
            return mark
          end
        end
      end
    end
  end
  return nil
end

local function saw_prompt_decoration(buf)
  return prompt_decoration_mark(buf) ~= nil
end

describe("console-view prompt + transcript guard", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("2.11 highlight groups defined after setup", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    assert.equals(1, vim.fn.hlexists("DapperOutputStdout"))
    assert.equals(1, vim.fn.hlexists("DapperOutputStderr"))
    assert.equals(1, vim.fn.hlexists("DapperOutputConsole"))
    assert.equals(1, vim.fn.hlexists("DapperOutputTelemetry"))
  end)

  it("2.7 deleting a transcript line is reverted on next scheduler tick", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local entries = require("nvim-dapper.views.console.entries")
    entries.append_output("stdout", "line A", nil, nil, nil)
    panel.request_redraw("console")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("line A", before[1])

    -- Simulate `dd` on transcript line: delete line 1.
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, {})
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    vim.wait(30, function() return false end)
    local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("line A", after[1], "transcript line A should be restored")
  end)

  it("2.7 active prompt buffer text is expression-only with visible decoration", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local count = vim.api.nvim_buf_line_count(buf)
    local prompt = require("nvim-dapper.views.console.prompt")
    prompt.set(buf, "1+1")
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    vim.wait(30, function() return false end)
    local last = vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1]
    assert.equals("1+1", last)
    assert.equals("1+1", prompt.read(buf))
    assert.is_true(saw_prompt_decoration(buf), "expected visible prompt decoration")
  end)

  it("2.8 legacy combined prompt text is read compatibly without repair prefix", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local count = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_buf_set_lines(buf, count - 1, count, false, { "> a+b" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    vim.wait(30, function() return false end)
    local last = vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1]
    assert.equals("> a+b", last)
    assert.equals("a+b", require("nvim-dapper.views.console.prompt").read(buf))
  end)

  it("normal-mode i at focused active prompt inserts into expression text", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local win = panel.get_win()
    local buf = vim.api.nvim_win_get_buf(win)
    vim.api.nvim_set_current_win(win)
    local count = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_win_set_cursor(win, { count, 0 })

    vim.cmd("normal! itest")

    local mark = prompt_decoration_mark(buf)
    assert.is_not_nil(mark)
    assert.equals(0, mark[3], "prompt decoration must stay left of inserted text")
    assert.equals("test", require("nvim-dapper.views.console.prompt").read(buf))
    assert.equals("test", vim.api.nvim_buf_get_lines(buf, count - 1, count, false)[1])
  end)

  it("insert-mode backspace at active prompt start is a no-op", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local win = panel.get_win()
    local buf = vim.api.nvim_win_get_buf(win)
    vim.api.nvim_set_current_win(win)
    local count = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_win_set_cursor(win, { count, 0 })

    local rhs
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "i")) do
      if m.lhs == "<BS>" then rhs = m.callback; break end
    end

    assert.is_function(rhs)
    assert.equals("", rhs())
    assert.equals(count, vim.api.nvim_buf_line_count(buf))
    assert.equals("", vim.api.nvim_buf_get_lines(buf, count - 1, count, false)[1])
  end)

  it("backspace boundary damage restores an empty prompt and cursor line", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")
    local entries = require("nvim-dapper.views.console.entries")
    entries.append_output("stdout", "line A", nil, nil, nil)
    panel.request_redraw("console")
    local win = panel.get_win()
    local buf = vim.api.nvim_win_get_buf(win)
    vim.api.nvim_set_current_win(win)
    local count = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_win_set_cursor(win, { count, 0 })

    vim.api.nvim_buf_set_lines(buf, count - 2, count, false, { "line A" })
    vim.api.nvim_exec_autocmds("TextChangedI", { buffer = buf })
    vim.wait(30, function() return false end)

    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("line A", lines[#lines - 1])
    assert.equals("", lines[#lines])
    assert.equals("", require("nvim-dapper.views.console.prompt").read(buf))
    assert.equals(#lines, vim.api.nvim_win_get_cursor(win)[1])
  end)
end)
