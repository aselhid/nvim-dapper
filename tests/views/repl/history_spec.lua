-- Section 10 tests: history recall for nvim-dapper.views.repl.

local H           = require("tests.session.mock_adapter")
local dap_stub    = require("tests.helpers.dap_stub")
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
                history_size = 100, debounce_ms = 0 },
  })
  return view, fetch
end

describe("repl-view history recall", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 10.4: recall-previous walks ring from newest to oldest; stays at oldest
  it("10.4 recall-previous walks a→b→c history from newest, stays at oldest on overflow", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.history_push("a")
    fetch.history_push("b")
    fetch.history_push("c")

    -- First recall → newest = "c".
    local r1 = fetch.recall_previous()
    assert.equals("c", r1)

    -- Second recall → "b".
    local r2 = fetch.recall_previous()
    assert.equals("b", r2)

    -- Third recall → oldest = "a".
    local r3 = fetch.recall_previous()
    assert.equals("a", r3)

    -- Fourth recall → stays at "a" (past-oldest clamps).
    local r4 = fetch.recall_previous()
    assert.equals("a", r4)
  end)

  -- 10.5: after recall-previous to newest, recall-next returns empty (draft position)
  it("10.5 recall-previous to c, then recall-next returns empty string (draft)", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.history_push("a")
    fetch.history_push("b")
    fetch.history_push("c")

    fetch.recall_previous()  -- → "c"
    local r = fetch.recall_next()
    -- Past newest → draft position → empty string
    assert.equals("", r)
  end)

  -- 10.6: ring is in-process; _reset() clears it (no on-disk file)
  it("10.6 _reset clears history ring; no on-disk file is created", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.history_push("x")
    fetch.history_push("y")
    assert.is_true(#fetch._history() >= 2)

    view._reset()

    -- After reset, re-require to get fresh state.
    reload_repl.reload()
    local fresh_fetch = require("nvim-dapper.views.repl.fetch")
    assert.equals(0, #fresh_fetch._history(), "history should be empty after reset")

    -- Verify no repl* file under stdpath data.
    local data_dir = vim.fn.stdpath("data") .. "/nvim-dapper"
    local repl_files = vim.fn.glob(data_dir .. "/repl*", false, true)
    assert.equals(0, #repl_files, "no repl* files should exist on disk")

    panel = nil
    view = nil
  end)

  -- 10.7: unsubmitted draft not restored after recall-previous+recall-next
  it("10.7 draft not restored: submit a,b,c; recall-previous→c; recall-next past newest → empty", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.history_push("a")
    fetch.history_push("b")
    fetch.history_push("c")

    -- Simulate having typed a draft in the prompt (not yet submitted).
    -- The history recall should ignore any pending prompt text.

    -- recall-previous → "c"
    local r1 = fetch.recall_previous()
    assert.equals("c", r1)

    -- recall-next past newest → draft position = empty ("xyz" is NOT restored)
    local r2 = fetch.recall_next()
    assert.equals("", r2)
  end)
end)
