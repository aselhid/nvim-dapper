-- Section 9 tests: integration & end-to-end for nvim-dapper.views.output.

local H             = require("tests.session.mock_adapter")
local reload_output = require("tests.helpers.reload_output")
local events_mod    = require("nvim-dapper.session.events")

local function fresh()
  H.reset(); H.setup()
  reload_output.reload()
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  return panel
end

local function make_output_event(category, text)
  return events_mod.make(events_mod.OUTPUT, {
    session_id = "s1",
    reason     = category,
    text       = text,
    data       = { category = category, output = text },
  })
end

describe("output-view integration", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(H.teardown)
  end)

  -- 9.1: full mount → OUTPUT event → render → unmount → re-mount cycle
  it("9.1 entries survive unmount/remount (state in module-level fetch)", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({})
    panel.open("output")

    local fetch = require("nvim-dapper.views.output.fetch")
    fetch._inject({ panel = panel, config = { max_lines = 1000, debounce_ms = 0,
      show_categories = { stdout = true, stderr = true, console = true, telemetry = false } } })

    view._on_session_event(make_output_event("stdout", "hello"))
    assert.equals(1, #fetch._entries())

    -- Close panel (triggers on_unmount).
    panel.close()

    -- Entries should still be in module-level state (not cleared by unmount).
    assert.equals(1, #fetch._entries())

    -- Re-open panel (triggers on_mount again).
    panel.open("output")

    local buf = vim.api.nvim_win_get_buf(panel.get_win())
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    -- After remount and initial render: one entry visible.
    assert.equals(1, #lines)
    assert.equals("hello", lines[1])
  end)

  -- 9.2: max_lines=3 with 5 appended events results in 3 buffer lines
  it("9.2 max_lines=3 with 5 appended events results in 3 buffer lines after render", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({ max_lines = 3 })
    panel.open("output")

    local fetch = require("nvim-dapper.views.output.fetch")
    fetch._inject({ panel = panel, config = { max_lines = 3, debounce_ms = 0,
      show_categories = { stdout = true, stderr = true, console = true, telemetry = false } } })

    view._on_session_event(make_output_event("stdout", "msg1"))
    view._on_session_event(make_output_event("stdout", "msg2"))
    view._on_session_event(make_output_event("stdout", "msg3"))
    view._on_session_event(make_output_event("stdout", "msg4"))
    view._on_session_event(make_output_event("stdout", "msg5"))

    assert.equals(3, #fetch._entries())

    -- Render the current state.
    local pool = require("nvim-dapper.extmark_pool")
    local ns   = pool.concern("output-view")
    local buf  = vim.api.nvim_win_get_buf(panel.get_win())
    local tree = require("nvim-dapper.views.output.tree")
    tree.render(buf, ns, fetch.snapshot())

    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(3, #lines)
    assert.equals("msg3", lines[1])
    assert.equals("msg4", lines[2])
    assert.equals("msg5", lines[3])
  end)

  -- 9.3: show_categories.stderr=false → stderr events never rendered
  it("9.3 show_categories.stderr=false: stderr OUTPUT events never appear in buffer", function()
    panel = fresh()
    view = require("nvim-dapper.views.output")
    view.setup({
      show_categories = { stdout = true, stderr = false, console = true, telemetry = false }
    })
    panel.open("output")

    local fetch = require("nvim-dapper.views.output.fetch")
    fetch._inject({ panel = panel, config = { max_lines = 1000, debounce_ms = 0,
      show_categories = { stdout = true, stderr = false, console = true, telemetry = false } } })

    view._on_session_event(make_output_event("stdout", "ok"))
    view._on_session_event(make_output_event("stderr", "error!"))
    view._on_session_event(make_output_event("stderr", "another error"))

    assert.equals(1, #fetch._entries())
    assert.equals("ok",     fetch._entries()[1].text)
    assert.equals("stdout", fetch._entries()[1].category)

    -- Render and check buffer.
    local pool = require("nvim-dapper.extmark_pool")
    local ns   = pool.concern("output-view")
    local buf  = vim.api.nvim_win_get_buf(panel.get_win())
    local tree = require("nvim-dapper.views.output.tree")
    tree.render(buf, ns, fetch.snapshot())

    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals(1, #lines)
    assert.equals("ok", lines[1])
    for _, line in ipairs(lines) do
      assert.is_falsy(line:find("error"), "stderr text should not appear in buffer")
    end
  end)
end)
