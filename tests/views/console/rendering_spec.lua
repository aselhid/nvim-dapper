-- Section 2 (tasks 2.6, 2.9, 2.10): rendering + OUTPUT ingestion + virt pills.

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

describe("console-view rendering", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  it("2.6 chronological interleaving: output, REPL, output", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = true })
    panel.open("console")

    local fetch   = require("nvim-dapper.views.console.fetch")
    local entries = require("nvim-dapper.views.console.entries")
    -- inject sane config
    fetch._inject({
      panel   = panel,
      session = require("nvim-dapper.session"),
      config  = { page_size = 10, max_entries = 500, history_size = 100,
                  debounce_ms = 0,
                  show_categories = { stdout = true, stderr = true, console = true, telemetry = false } },
    })

    -- Output 1
    entries.append_output("stdout", "hello", nil, nil, nil)
    -- REPL submit 1+1
    fetch.submit("1+1")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    dap_stub.respond_pending("evaluate", { result = "2", type = "number", variablesReference = 0 })
    vim.wait(30, function() return false end)
    -- Output 2
    entries.append_output("stderr", "oops", nil, nil, nil)

    -- Force redraw
    panel.request_redraw("console")
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)

    -- Expected transcript: hello, > 1+1, 2, oops; active prompt buffer text is expression-only.
    assert.equals("hello",         lines[1])
    assert.equals("> 1+1",         lines[2])
    assert.equals("2",             lines[3])
    assert.equals("oops",          lines[4])
    assert.equals("",              lines[5])
  end)

  it("2.9 OUTPUT ingestion: show_categories gating + multi-line split", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = false })
    panel.open("console")
    local fetch = require("nvim-dapper.views.console.fetch")
    fetch._inject({
      panel   = panel,
      session = require("nvim-dapper.session"),
      config  = { page_size = 10, max_entries = 500, history_size = 100,
                  debounce_ms = 0,
                  show_categories = { stdout = true, stderr = true, console = true, telemetry = false } },
    })

    -- Telemetry suppressed.
    fetch.on_session_event({ kind = "output", reason = "telemetry", text = "metric" })
    assert.equals(0, #fetch._entries())

    -- Multi-line stdout splits into separate entries.
    fetch.on_session_event({
      kind = "output", reason = "stdout", text = "line1\nline2\n",
      source = { path = "/tmp/x.js" }, line = 3, column = 1,
    })
    local entries = fetch._entries()
    assert.equals(2, #entries)
    assert.equals("line1", entries[1].text)
    assert.equals("line2", entries[2].text)
    assert.equals("stdout", entries[1].category)
    assert.equals("/tmp/x.js", entries[1].source.path)
  end)

  it("2.10 category pill virt-text: buffer text has no '[out]' but extmark does", function()
    panel = fresh()
    view = require("nvim-dapper.views.console")
    view.setup({})
    dap_stub.install({ active = false })
    panel.open("console")
    local fetch   = require("nvim-dapper.views.console.fetch")
    local entries = require("nvim-dapper.views.console.entries")
    fetch._inject({
      panel   = panel,
      session = require("nvim-dapper.session"),
      config  = { page_size = 10, max_entries = 500, history_size = 100,
                  debounce_ms = 0,
                  show_categories = { stdout = true, stderr = true, console = true, telemetry = true } },
    })
    entries.append_output("stdout", "hello", nil, nil, nil)
    panel.request_redraw("console")

    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("hello", lines[1])
    assert.is_nil(lines[1]:find("%[out%]"))

    -- An extmark with the [out] virt_text + DapperOutputStdout HL must exist on row 0.
    local pool = require("nvim-dapper.extmark_pool")
    -- Find the namespace handle.
    local ns_id = nil
    for _, ns in pairs(vim.api.nvim_get_namespaces()) do
      -- can't tell name; instead query buffer extmarks across all namespaces
      ns_id = ns; break
    end
    -- Simpler: iterate all namespace ids in buffer.
    local all_marks = {}
    for _, ns in pairs(vim.api.nvim_get_namespaces()) do
      local m = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
      for _, mark in ipairs(m) do all_marks[#all_marks + 1] = mark end
    end
    local saw_pill = false
    for _, mark in ipairs(all_marks) do
      local details = mark[4]
      if details and details.virt_text then
        for _, vt in ipairs(details.virt_text) do
          if vt[1] == "[out] " and vt[2] == "DapperOutputStdout" then saw_pill = true end
        end
      end
    end
    assert.is_true(saw_pill, "expected [out] virt-text pill with DapperOutputStdout highlight")
  end)
end)
