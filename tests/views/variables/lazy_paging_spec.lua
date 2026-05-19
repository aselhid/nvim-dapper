-- Sections 7 (lazy presentation), 8 (paging), and 10 (expansion-state
-- preservation) tests for nvim-dapper.views.variables.

local H = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload_variables = require("tests.helpers.reload_variables")

local function fresh()
  H.reset()
  H.setup()
  reload_variables.reload()
  local panel = require("nvim-dapper.panel.main")
  panel.setup({})
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
  return panel
end

local function mount_paused_at(frame_id, view_opts)
  local panel = fresh()
  H.start_session("s1")
  H.init_session("s1")
  H.stop_at("s1", 1, frame_id)
  dap_stub.install({ active = true })
  local view = require("nvim-dapper.views.variables")
  view.setup(view_opts or {})
  panel.open("variables")
  vim.wait(50, function() return dap_stub.count("scopes") > 0 end)
  return panel, view
end

local function buf_lines(panel)
  local buf = vim.api.nvim_win_get_buf(panel.get_win())
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

describe("variables-view lazy presentation (§7)", function()
  local panel, view
  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("7.4 lazy variable in a variables response triggers zero follow-up requests until expanded", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "deferred", presentationHint = { lazy = true }, variablesReference = 500 },
      { name = "x", value = "1", variablesReference = 0 },
    } })
    -- After Locals' page, NO further variables request must fire.
    assert.equals(1, dap_stub.count("variables"))

    -- The lazy row renders with the affordance text.
    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("deferred"))
    assert.is_truthy(joined:find("lazy"))
    assert.is_truthy(joined:find("expand to evaluate"))
  end)

  it("7.2 lazy variables are excluded from the eager-window count (auto top-up)", function()
    -- Spec §7.2: "Lazy variables MUST be excluded from the eager_window
    -- count for their parent (i.e. fetching N variables returns N
    -- variables exclusive of any not-yet-evaluated lazies)." When the
    -- initial eager-window slice contains lazy rows AND more children
    -- remain in the parent, the view issues a follow-up request sized to
    -- refill the missing non-lazy slots. The carve-out target is the
    -- request, not the rendered tree — once the top-up lands, the §6.2
    -- viewport machinery may continue paging if affordance rows are
    -- visible, but that is a separate (and orthogonal) concern.
    panel, view = mount_paused_at(42, { eager_window = 5, page_size = 100 })
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false, indexedVariables = 10 },
    } })
    -- First eager slice: count=5. 2 of the 5 are lazy, so non_lazy=3 and
    -- the view must enqueue exactly one follow-up for start=5, count=2.
    dap_stub.respond_pending("variables", { variables = {
      { name = "a",         value = "1", variablesReference = 0 },
      { name = "lazy_one",  presentationHint = { lazy = true }, variablesReference = 500 },
      { name = "b",         value = "2", variablesReference = 0 },
      { name = "lazy_two",  presentationHint = { lazy = true }, variablesReference = 501 },
      { name = "c",         value = "3", variablesReference = 0 },
    } })
    -- Top-up landed on the wire — 2 variables requests total (the eager
    -- request + the carve-out follow-up). The follow-up's args carry
    -- the carve-out's intent: start at #items, count = the missing
    -- non-lazy slots only.
    assert.equals(2, dap_stub.count("variables"))
    local last_args = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then last_args = c.args end
    end
    assert.equals(100, last_args.variablesReference)
    assert.equals(5, last_args.start)
    assert.equals(2, last_args.count)
  end)

  it("7.2b lazy carve-out: no top-up when parent has no more children", function()
    -- Edge case: indexedVariables unknown AND the slice did not fill the
    -- request count (i.e. has_more=false) → no carve-out top-up, even if
    -- some rows are lazy. (Today's 7.4 covers this via the rendered output;
    -- here we assert it from the request-count direction.)
    panel, view = mount_paused_at(42, { eager_window = 5, page_size = 100 })
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "deferred", presentationHint = { lazy = true }, variablesReference = 500 },
      { name = "x", value = "1", variablesReference = 0 },
    } })
    -- Only 1 variables request: parent had no indexedVariables and the
    -- response was smaller than the eager window, so has_more=false →
    -- no follow-up fires even though one row was lazy.
    assert.equals(1, dap_stub.count("variables"))
  end)

  it("7.5 expand on a lazy row issues exactly one variables request", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "deferred", presentationHint = { lazy = true }, variablesReference = 500 },
    } })
    assert.equals(1, dap_stub.count("variables"))

    view.dispatch("expand", {}, { variablesReference = 500, presentationHint = { lazy = true } })
    assert.equals(2, dap_stub.count("variables"))
    local last = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then last = c.args end
    end
    assert.equals(500, last.variablesReference)
  end)
end)

describe("variables-view paging (§8)", function()
  local panel, view
  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("8.4 first page renders 'Load more (N remaining)' when the parent has more children than fetched", function()
    panel, view = mount_paused_at(42, { eager_window = 100, page_size = 100 })
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "BigArr", variablesReference = 700, expensive = false, indexedVariables = 500 },
    } })
    -- Build 100 stub variables.
    local vars = {}
    for i = 1, 100 do
      vars[i] = { name = string.format("[%d]", i - 1), value = tostring(i - 1), variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = vars })
    assert.equals(1, dap_stub.count("variables"))

    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("Load more %(400 remaining%)"))
  end)

  it("8.5 load-more issues one paged variables request and updates the row", function()
    panel, view = mount_paused_at(42, { eager_window = 100, page_size = 100 })
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "BigArr", variablesReference = 700, expensive = false, indexedVariables = 500 },
    } })
    local vars = {}
    for i = 1, 100 do
      vars[i] = { name = string.format("[%d]", i - 1), value = tostring(i - 1), variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = vars })

    view.dispatch("load-more", {}, { variablesReference = 700, total = 500 })
    assert.equals(2, dap_stub.count("variables"))
    local last_args = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then last_args = c.args end
    end
    assert.equals(100, last_args.start)
    assert.equals(100, last_args.count)

    local more = {}
    for i = 1, 100 do
      more[i] = { name = string.format("[%d]", 99 + i), value = tostring(99 + i), variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = more })

    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("Load more %(300 remaining%)"))
  end)

  it("9.11 retry on a failed paged variables request resumes from next_offset", function()
    -- Reviewer issue #2: M.retry must NOT restart from start=0 when
    -- prior pages have already landed, otherwise it overwrites them.
    panel, view = mount_paused_at(42, { eager_window = 100, page_size = 100 })
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Arr", variablesReference = 700, expensive = false, indexedVariables = 300 },
    } })
    -- First page lands.
    local page1 = {}
    for i = 1, 100 do
      page1[i] = { name = string.format("[%d]", i - 1), value = tostring(i - 1), variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = page1 })

    -- User triggers load-more; second page fails.
    view.dispatch("load-more", {}, { variablesReference = 700, total = 300 })
    assert.equals(2, dap_stub.count("variables"))
    dap_stub.respond_pending("variables", nil, "transient adapter error")

    -- Retry: must resume from start=100 (next_offset), append=true.
    view.dispatch("retry", {}, { variablesReference = 700, total = 300 })
    assert.equals(3, dap_stub.count("variables"))
    local last_args = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then last_args = c.args end
    end
    assert.equals(100, last_args.start)
    assert.equals(100, last_args.count)

    -- Respond; the previously-loaded page1 rows must still be visible.
    local page2 = {}
    for i = 1, 100 do
      page2[i] = { name = string.format("[%d]", 99 + i), value = tostring(99 + i), variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = page2 })
    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("%[0%] = 0"))    -- page1 survived
    assert.is_truthy(joined:find("%[100%] = 100")) -- page2 landed
    assert.is_truthy(joined:find("Load more %(100 remaining%)"))
  end)

  it("8.6 final page removes the load-more row", function()
    panel, view = mount_paused_at(42, { eager_window = 100, page_size = 100 })
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Arr", variablesReference = 700, expensive = false, indexedVariables = 150 },
    } })
    local vars = {}
    for i = 1, 100 do
      vars[i] = { name = string.format("[%d]", i - 1), value = tostring(i - 1), variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = vars })
    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("Load more"))

    view.dispatch("load-more", {}, { variablesReference = 700, total = 150 })
    local more = {}
    for i = 1, 50 do
      more[i] = { name = string.format("[%d]", 99 + i), value = tostring(99 + i), variablesReference = 0 }
    end
    dap_stub.respond_pending("variables", { variables = more })

    joined = table.concat(buf_lines(panel), "\n")
    assert.is_falsy(joined:find("Load more"))
  end)
end)

describe("variables-view expansion-state preservation (§10)", function()
  local panel, view
  after_each(function()
    pcall(function() if view then view._reset() end end)
    pcall(function() if panel then panel._reset() end end)
    dap_stub.uninstall()
    H.teardown()
  end)

  it("10.4 stepping within the same frame preserves the expansion of Locals > obj > inner", function()
    panel, view = mount_paused_at(42)
    -- 1) initial fetch & expand obj > inner manually
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "table", variablesReference = 200 },
    } })
    view.dispatch("expand", {}, { variablesReference = 200 })
    dap_stub.respond_pending("variables", { variables = {
      { name = "inner", value = "table", variablesReference = 300 },
    } })
    view.dispatch("expand", {}, { variablesReference = 300 })
    dap_stub.respond_pending("variables", { variables = {
      { name = "leaf", value = "1", variablesReference = 0 },
    } })

    -- 2) re-stop at the SAME frame. The view must re-issue scopes, but
    --    after the new variables arrive, the previously expanded rows
    --    (obj, inner) must be re-fetched, leaving the tree visually
    --    expanded again.
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 1 end)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "table", variablesReference = 201 },
    } })
    -- The view should have enqueued a variables request for obj's ref.
    dap_stub.respond_pending("variables", { variables = {
      { name = "inner", value = "table", variablesReference = 301 },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "leaf", value = "1", variablesReference = 0 },
    } })

    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("obj"))
    assert.is_truthy(joined:find("inner"))
    assert.is_truthy(joined:find("leaf"))
  end)

  it("10.5 stepping into a new frame collapses all scopes", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "table", variablesReference = 200 },
    } })
    view.dispatch("expand", {}, { variablesReference = 200 })
    dap_stub.respond_pending("variables", { variables = {
      { name = "inner", value = "table", variablesReference = 300 },
    } })

    -- New frame.
    H.move_frame("s1", 99)
    vim.wait(50, function() return dap_stub.count("scopes") > 1 end)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 101, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "table", variablesReference = 202 },
    } })

    -- No further variables request was issued for obj's new ref (202).
    local count_for_202 = 0
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" and c.args.variablesReference == 202 then
        count_for_202 = count_for_202 + 1
      end
    end
    assert.equals(0, count_for_202)
  end)

  it("10.6 a previously expanded path that no longer exists in the new tree is silently dropped", function()
    panel, view = mount_paused_at(42)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "obj", value = "table", variablesReference = 200 },
    } })
    view.dispatch("expand", {}, { variablesReference = 200 })
    dap_stub.respond_pending("variables", { variables = {} })

    -- Re-stop at the same frame, but the obj row no longer exists.
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("scopes") > 1 end)
    dap_stub.respond_pending("scopes", { scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    } })
    dap_stub.respond_pending("variables", { variables = {
      { name = "other", value = "1", variablesReference = 0 },
    } })

    -- Did not raise, did not enqueue a request for the missing obj.
    local joined = table.concat(buf_lines(panel), "\n")
    assert.is_truthy(joined:find("other"))
    assert.is_falsy(joined:find("obj"))
  end)
end)
