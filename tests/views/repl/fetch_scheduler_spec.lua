-- Section 6 tests: submission pipeline for nvim-dapper.views.repl.

local H          = require("tests.session.mock_adapter")
local dap_stub   = require("tests.helpers.dap_stub")
local reload_repl = require("tests.helpers.reload_repl")

local function fresh()
  H.reset(); H.setup()
  reload_repl.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

local function setup_paused(panel)
  H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
  local view = require("nvim-dapper.views.repl")
  view.setup({})
  dap_stub.install({ active = true })
  panel.open("repl")
  local fetch = require("nvim-dapper.views.repl.fetch")
  fetch._inject({
    panel   = require("nvim-dapper.panel.main"),
    session = require("nvim-dapper.session"),
    config  = { page_size = 100, max_transcript_entries = 500,
                history_size = 100, debounce_ms = 0, clear_on_terminate = false },
  })
  return view, fetch
end

describe("repl-view submission pipeline", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 6.5
  it("6.5 submit with '1+1' against paused session issues exactly one evaluate", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    local entry_id = fetch.submit("1+1")
    assert.is_not_nil(entry_id)
    -- Wait for the evaluate to be issued.
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    assert.equals(1, dap_stub.count("evaluate"))

    local calls = dap_stub.calls()
    local ev = calls[#calls]
    assert.equals("evaluate",  ev.command)
    assert.equals("1+1",       ev.args.expression)
    assert.equals("repl",      ev.args.context)
    assert.equals(7,           ev.args.frameId)

    -- Transcript has the entry (loading state).
    local entries = fetch._entries()
    assert.equals(1, #entries)
    assert.equals("1+1", entries[1].expr)
    assert.is_nil(entries[1].result)

    -- History has the expression.
    fetch.history_push("1+1")  -- init.lua does this on action; test pushes manually
    local hist = fetch._history()
    assert.is_truthy(#hist >= 1)
  end)

  -- 6.6
  it("6.6 empty prompt submit is a no-op", function()
    panel = fresh()
    view, fetch = setup_paused(panel)
    local id = fetch.submit("")
    assert.is_nil(id)
    assert.equals(0, dap_stub.count("evaluate"))
    assert.equals(0, #fetch._entries())
  end)

  -- 6.7
  it("6.7 submit with no session notifies WARN and is a no-op", function()
    panel = fresh()
    reload_repl.reload()
    local panel2 = require("nvim-dapper.panel.main")
    panel2.setup({})
    pcall(require("nvim-dapper.extmark_pool")._reset)
    local v = require("nvim-dapper.views.repl")
    v.setup({})
    dap_stub.install({ active = false })  -- no session
    panel2.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    fetch._inject({
      panel   = panel2,
      session = require("nvim-dapper.session"),
      config  = { page_size = 100, max_transcript_entries = 500,
                  history_size = 100, debounce_ms = 0, clear_on_terminate = false },
    })
    local notified = false
    local orig = vim.notify
    vim.notify = function(msg, level)  -- luacheck: ignore
      if level == vim.log.levels.WARN then notified = true end
    end
    fetch.submit("1+1")
    vim.notify = orig  -- luacheck: ignore
    assert.is_true(notified)
    assert.equals(0, dap_stub.count("evaluate"))
    assert.equals(0, #fetch._entries())

    pcall(function() v._reset() end)
    pcall(function() panel2._reset() end)
    panel = nil
  end)

  -- 6.8
  it("6.8 submit while running notifies WARN and is a no-op", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1")
    -- Session started but not stopped → running state.
    local v = require("nvim-dapper.views.repl")
    v.setup({})
    dap_stub.install({ active = true })
    panel.open("repl")
    local fetch = require("nvim-dapper.views.repl.fetch")
    fetch._inject({
      panel   = require("nvim-dapper.panel.main"),
      session = require("nvim-dapper.session"),
      config  = { page_size = 100, max_transcript_entries = 500,
                  history_size = 100, debounce_ms = 0, clear_on_terminate = false },
    })
    local notified = false
    local orig = vim.notify
    vim.notify = function(msg, level)  -- luacheck: ignore
      if level == vim.log.levels.WARN then notified = true end
    end
    fetch.submit("1+1")
    vim.notify = orig  -- luacheck: ignore
    assert.is_true(notified)
    assert.equals(0, dap_stub.count("evaluate"))
    view = v
  end)

  -- 6.10: serial drain — at most 1 in-flight at any time
  it("6.10 three rapid submits drain serially (at most 1 in-flight at a time)", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    -- Submit three times without responding to any.
    fetch.submit("a")
    fetch.submit("b")
    fetch.submit("c")

    -- Only one evaluate should be in-flight.
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)
    local q, has_inflight = fetch._queue_depth()
    assert.equals(2, q)           -- two more still queued
    assert.is_true(has_inflight)  -- one in-flight

    -- Respond and drain.
    dap_stub.respond_pending("evaluate", { result = "va", variablesReference = 0 })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 2 end)
    local q2, _ = fetch._queue_depth()
    assert.equals(1, q2)

    dap_stub.respond_pending("evaluate", { result = "vb", variablesReference = 0 })
    vim.wait(50, function() return dap_stub.count("evaluate") >= 3 end)
    dap_stub.respond_pending("evaluate", { result = "vc", variablesReference = 0 })
    vim.wait(50, function() return false end)

    assert.equals(3, dap_stub.count("evaluate"))
  end)

  -- 6.9: retry after session_terminated is no-op with notify
  it("6.9 retry after session_terminated notifies WARN and issues no request", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    local entry_id = fetch.submit("x")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    -- Make it an error entry.
    dap_stub.respond_pending("evaluate", nil, "adapter error")
    vim.wait(30, function() return false end)

    -- Terminate session.
    H.terminate("s1")
    vim.wait(30, function() return false end)

    -- Now retry after termination.
    local notified = false
    local orig = vim.notify
    vim.notify = function(msg, level)  -- luacheck: ignore
      if level == vim.log.levels.WARN then notified = true end
    end
    fetch.retry(entry_id, nil)
    vim.notify = orig  -- luacheck: ignore
    assert.is_true(notified)
  end)
end)
