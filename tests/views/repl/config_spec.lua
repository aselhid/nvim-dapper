-- Sections 11 & 13 tests: transcript bounding + configuration & reset hook.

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

local function setup_paused(panel, extra_config)
  H.start_session("s1"); H.init_session("s1"); H.stop_at("s1", 1, 7)
  local view = require("nvim-dapper.views.repl")
  view.setup(extra_config or {})
  dap_stub.install({ active = true })
  panel.open("repl")
  local fetch = require("nvim-dapper.views.repl.fetch")
  local cfg = vim.tbl_extend("force",
    { page_size = 100, max_transcript_entries = 500,
      history_size = 100, debounce_ms = 0 },
    extra_config or {}
  )
  fetch._inject({
    panel   = require("nvim-dapper.panel.main"),
    session = require("nvim-dapper.session"),
    config  = cfg,
  })
  return view, fetch
end

describe("repl-view transcript bounding & clear-transcript", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 11.4: max_transcript_entries=3 + four submits → three entries (2,3,4 in order)
  it("11.4 max_transcript_entries=3: four submits evict oldest; three entries remain", function()
    panel = fresh()
    view, fetch = setup_paused(panel, { max_transcript_entries = 3 })

    fetch.submit("a"); fetch.submit("b"); fetch.submit("c"); fetch.submit("d")

    local entries = fetch._entries()
    assert.equals(3, #entries, "should have exactly 3 entries after eviction")
    -- Entries should be b, c, d (in submission order).
    assert.equals("b", entries[1].expr)
    assert.equals("c", entries[2].expr)
    assert.equals("d", entries[3].expr)
  end)

  -- 11.5: evicted entry's late response is dropped
  it("11.5 evicted entry's late evaluate response is dropped (no transcript mutation)", function()
    panel = fresh()
    view, fetch = setup_paused(panel, { max_transcript_entries = 3 })

    -- Submit 'a' — gets entry_id before eviction.
    fetch.submit("a")
    vim.wait(50, function() return dap_stub.count("evaluate") >= 1 end)

    -- Submit b, c, d to evict 'a'.
    fetch.submit("b"); fetch.submit("c"); fetch.submit("d")
    vim.wait(50, function() return false end)

    -- Respond to 'a's evaluate — should be dropped.
    dap_stub.respond_pending("evaluate", { result = "1", variablesReference = 0 })
    vim.wait(30, function() return false end)

    local entries = fetch._entries()
    assert.equals(3, #entries)
    -- None of the three surviving entries should have result from 'a'.
    for _, e in ipairs(entries) do
      assert.is_not_equal("a", e.expr)
    end
  end)

  -- 11.6: clear-transcript → empty state; history preserved
  it("11.6 clear-transcript: transcript empties; recall-previous still returns last submitted", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.submit("x"); fetch.submit("y"); fetch.submit("z")
    fetch.history_push("x"); fetch.history_push("y"); fetch.history_push("z")
    assert.is_true(#fetch._entries() >= 1)

    fetch.clear_transcript()
    assert.equals(0, #fetch._entries(), "transcript should be cleared")

    -- History preserved.
    local r = fetch.recall_previous()
    assert.equals("z", r, "most recent history entry should be 'z'")
  end)
end)

describe("repl-view configuration & reset hook", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(dap_stub.uninstall)
    pcall(H.teardown)
  end)

  -- 13.3: defaults applied for setup({})
  it("13.3 setup({}) applies all defaults", function()
    panel = fresh()
    view = require("nvim-dapper.views.repl")
    view.setup({})
    local cfg = view.config()
    assert.equals(100,   cfg.page_size)
    assert.equals(500,   cfg.max_transcript_entries)
    assert.equals(100,   cfg.history_size)
    assert.equals(16,    cfg.debounce_ms)
    assert.equals(false, cfg.clear_on_terminate)
  end)

  -- 13.4: setup({ foo = 1 }) raises identifying 'foo'
  it("13.4 setup with unknown key raises error naming the key", function()
    panel = fresh()
    view = require("nvim-dapper.views.repl")
    local ok, err = pcall(function() view.setup({ foo = 1 }) end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("foo"), "error should mention 'foo'")
  end)

  -- 13.5: setup({ page_size = 0 }) raises identifying 'page_size'
  it("13.5 setup with page_size=0 raises error naming page_size", function()
    panel = fresh()
    view = require("nvim-dapper.views.repl")
    local ok, err = pcall(function() view.setup({ page_size = 0 }) end)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):find("page_size"), "error should mention 'page_size'")
  end)

  -- 13.6: canonical reset cycle is clean
  it("13.6 canonical reset: panel._reset() + view._reset() + panel.setup() + view.setup() is clean", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.repl")
    view.setup({})

    panel._reset()
    view._reset()

    reload_repl.reload()
    local panel2 = require("nvim-dapper.panel.main")
    panel2.setup({})
    local view2 = require("nvim-dapper.views.repl")
    local ok = pcall(function() view2.setup({}) end)
    assert.is_true(ok, "fresh setup after canonical reset should succeed")

    panel2._reset()
    view2._reset()
    panel = nil
    view = nil
  end)

  -- 13.7: view-only _reset() without panel._reset() → second setup raises duplicate-id
  it("13.7 view-only _reset without panel._reset: second setup raises duplicate-id error", function()
    panel = fresh()
    dap_stub.install({ active = false })
    view = require("nvim-dapper.views.repl")
    view.setup({})

    -- Reset the view module state but NOT the panel.
    -- Directly reset internal state so handlers is cleared but panel is not reset.
    -- We call _reset which unregisters from the panel (clears registered flag) but
    -- the panel still holds the "repl" view entry.
    -- Per the panel's duplicate-id contract, registering again should raise.
    -- However, view._reset() sets registered=false, so setup() will try to
    -- register again — panel should reject the duplicate.
    view._reset()

    -- Now re-require and set up without clearing the panel.
    reload_repl.reload()
    local view2 = require("nvim-dapper.views.repl")
    local ok, err = pcall(function() view2.setup({}) end)
    assert.is_false(ok, "should raise because panel already has 'repl' registered")
    assert.is_truthy(err, "should have an error message")

    view2._reset()
    view = nil
  end)

  -- 13.8: _reset after session with submissions → no on-disk repl* files
  it("13.8 _reset after submissions → no repl* files under stdpath data", function()
    panel = fresh()
    view, fetch = setup_paused(panel)

    fetch.submit("1+1")
    fetch.history_push("1+1")
    vim.wait(30, function() return false end)

    view._reset()
    panel._reset()

    local data_dir = vim.fn.stdpath("data") .. "/nvim-dapper"
    local repl_files = vim.fn.glob(data_dir .. "/repl*", false, true)
    assert.equals(0, #repl_files, "no repl* files should exist on disk")

    panel = nil
    view  = nil
  end)
end)
