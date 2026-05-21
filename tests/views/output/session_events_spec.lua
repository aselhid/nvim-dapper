-- Section 5.3-5.6 tests: session-event handler for nvim-dapper.views.output.

local H             = require("tests.session.mock_adapter")
local reload_output = require("tests.helpers.reload_output")
local events_mod    = require("nvim-dapper.session.events")

local function fresh()
  H.reset(); H.setup()
  reload_output.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  pcall(require("nvim-dapper.extmark_pool")._reset)
  return panel
end

local function open_output(panel, opts)
  local view = require("nvim-dapper.views.output")
  view.setup(opts or {})
  panel.open("output")
  local fetch = require("nvim-dapper.views.output.fetch")
  fetch._inject({
    panel  = panel,
    config = vim.tbl_extend("force",
      { max_lines = 1000, debounce_ms = 0, clear_on_terminate = false,
        show_categories = { stdout = true, stderr = true, console = true, telemetry = false } },
      opts or {}
    ),
  })
  return view, fetch
end

local function make_output_event(category, text, source, line, col)
  return events_mod.make(events_mod.OUTPUT, {
    session_id = "s1",
    reason     = category,
    text       = text,
    source     = source,
    line       = line,
    column     = col,
  })
end

describe("output-view session-event handler", function()
  local panel, view

  after_each(function()
    pcall(function() if view  then view._reset()  end end)
    pcall(function() if panel then panel._reset() end end)
    pcall(H.teardown)
  end)

  -- 5.3: OUTPUT event with enabled category appends one entry
  it("5.3 OUTPUT stdout event (enabled) appends one entry", function()
    panel = fresh()
    view, fetch = open_output(panel)

    view._on_session_event(make_output_event("stdout", "hello\n"))
    assert.equals(1, #fetch._entries())
    assert.equals("hello", fetch._entries()[1].text)
    assert.equals("stdout", fetch._entries()[1].category)
  end)

  it("5.3 OUTPUT stderr event (enabled) appends one entry", function()
    panel = fresh()
    view, fetch = open_output(panel)

    view._on_session_event(make_output_event("stderr", "error msg"))
    assert.equals(1, #fetch._entries())
    assert.equals("stderr", fetch._entries()[1].category)
  end)

  -- 5.4: OUTPUT with disabled category is ignored
  it("5.4 OUTPUT telemetry event (disabled by default) is ignored", function()
    panel = fresh()
    view, fetch = open_output(panel)

    view._on_session_event(make_output_event("telemetry", "some telemetry"))
    assert.equals(0, #fetch._entries())
  end)

  it("5.4 OUTPUT stdout event with show_categories.stdout=false is ignored", function()
    panel = fresh()
    view, fetch = open_output(panel, {
      show_categories = { stdout = false, stderr = true, console = true, telemetry = false },
    })

    view._on_session_event(make_output_event("stdout", "hello"))
    assert.equals(0, #fetch._entries())
  end)

  -- 5.3 source location: OUTPUT event source/line/column forwarded to entries
  it("5.3 OUTPUT event with source location stores source fields on entry", function()
    panel = fresh()
    view, fetch = open_output(panel)

    local src = { path = "/src/main.py", name = "main.py" }
    view._on_session_event(make_output_event("stdout", "hello", src, 10, 3))
    local e = fetch._entries()[1]
    assert.same(src, e.source)
    assert.equals(10, e.line)
    assert.equals(3,  e.column)
  end)

  -- 5.5: multi-line output produces multiple entries
  it("5.5 multi-line OUTPUT text produces multiple entries", function()
    panel = fresh()
    view, fetch = open_output(panel)

    view._on_session_event(make_output_event("stdout", "line1\nline2\n"))
    assert.equals(2, #fetch._entries())
    assert.equals("line1", fetch._entries()[1].text)
    assert.equals("line2", fetch._entries()[2].text)
  end)

  -- 5.6: SESSION_TERMINATED with clear_on_terminate=true clears entries
  it("5.6 SESSION_TERMINATED with clear_on_terminate=true clears entries", function()
    panel = fresh()
    view, fetch = open_output(panel, { clear_on_terminate = true })

    view._on_session_event(make_output_event("stdout", "hello"))
    assert.equals(1, #fetch._entries())

    view._on_session_event(events_mod.make(events_mod.SESSION_TERMINATED, {
      session_id = "s1",
    }))
    assert.equals(0, #fetch._entries())
  end)

  -- 5.6: SESSION_TERMINATED with clear_on_terminate=false (default) preserves entries
  it("5.6 SESSION_TERMINATED with clear_on_terminate=false (default) preserves entries", function()
    panel = fresh()
    view, fetch = open_output(panel)

    view._on_session_event(make_output_event("stdout", "hello"))
    assert.equals(1, #fetch._entries())

    view._on_session_event(events_mod.make(events_mod.SESSION_TERMINATED, {
      session_id = "s1",
    }))
    assert.equals(1, #fetch._entries(), "entries should be preserved when clear_on_terminate=false")
  end)

  -- non-output event kinds are no-ops
  it("other event kinds are no-ops", function()
    panel = fresh()
    view, fetch = open_output(panel)

    local irrelevant_kinds = { "session_started", "stopped", "continued", "thread_changed",
                                "frame_changed", "focus_changed", "adapter_failed" }
    for _, kind in ipairs(irrelevant_kinds) do
      view._on_session_event({ kind = kind })
    end
    assert.equals(0, #fetch._entries())
  end)
end)
