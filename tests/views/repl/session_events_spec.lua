-- Section 5 tests: session-event handler for nvim-dapper.views.repl.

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

local function open_repl(panel, opts)
  opts = opts or {}
  local view = require("nvim-dapper.views.repl")
  view.setup({})
  dap_stub.install({ active = opts.active ~= false })
  panel.open("repl")
  return view, vim.api.nvim_win_get_buf(panel.get_win())
end

describe("repl-view session-event handler", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 5.7: unknown event kinds are no-ops
  it("5.7 other event kinds produce no DAP requests and no buffer changes", function()
    panel = fresh()
    view, _ = open_repl(panel, { active = true })
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)

    local fetch = require("nvim-dapper.views.repl.fetch")
    local irrelevant = {
      "output", "thread_changed", "frame_changed",
      "focus_changed", "adapter_failed", "attach_failed", "breakpoint",
    }
    for _, kind in ipairs(irrelevant) do
      fetch.on_session_event({ kind = kind })
    end
    -- Let any scheduled renders run.
    vim.wait(30, function() return false end)

    local after = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(#before, #after)
    for i, l in ipairs(before) do assert.equals(l, after[i]) end
    assert.equals(0, dap_stub.count("evaluate"))
  end)

  -- 5.8: continued drops in-flight evaluate
  it("5.8 continued bumps generation so a pending evaluate response is dropped", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 10)
    view, _ = open_repl(panel, { active = true })

    local fetch = require("nvim-dapper.views.repl.fetch")
    fetch._inject({
      panel   = require("nvim-dapper.panel.main"),
      session = require("nvim-dapper.session"),
      config  = { page_size = 100, max_transcript_entries = 500, history_size = 100, debounce_ms = 0 },
    })

    -- Submit an expression (queues evaluate).
    fetch.submit("1+1")
    local gen_before = fetch.current_generation()

    -- Simulate continued — bumps generation.
    fetch.on_session_event({ kind = "continued" })
    local gen_after = fetch.current_generation()
    assert.is_true(gen_after > gen_before)

    -- Now respond to the evaluate — should be dropped (generation check).
    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local entries_before = #fetch._entries()
    dap_stub.respond_pending("evaluate", { result = "2", type = "number", variablesReference = 0 })
    vim.wait(30, function() return false end)

    -- The entry's result should still be nil (response was dropped).
    local entries = fetch._entries()
    for _, e in ipairs(entries) do
      assert.is_nil(e.result, "response after continued should be dropped")
    end
  end)

  -- 5.9: clear_on_terminate = true clears transcript; history preserved
  it("5.9 clear_on_terminate=true + session_terminated clears transcript, preserves history", function()
    panel = fresh()
    H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 10)
    local v = require("nvim-dapper.views.repl")
    v.setup({ clear_on_terminate = true })
    dap_stub.install({ active = true })
    panel.open("repl")

    local fetch = require("nvim-dapper.views.repl.fetch")
    fetch._inject({
      panel   = require("nvim-dapper.panel.main"),
      session = require("nvim-dapper.session"),
      config  = { page_size = 100, max_transcript_entries = 500, history_size = 100,
                  debounce_ms = 0, clear_on_terminate = true },
    })
    -- Add a couple of fake completed entries.
    fetch.submit("expr1")
    fetch.submit("expr2")
    fetch.history_push("expr1"); fetch.history_push("expr2")

    assert.equals(2, #fetch._entries())

    fetch.on_session_event({ kind = "session_terminated" })
    assert.equals(0, #fetch._entries(), "transcript should be cleared")

    -- History preserved.
    local hist = fetch._history()
    assert.is_true(#hist >= 2, "history should be preserved after clear_on_terminate")
  end)
end)
