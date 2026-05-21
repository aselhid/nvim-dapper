-- Inline-values: annotation, staleness, clear, and re-annotation tests.
-- Covers tasks 5.8, 6.1, 7.2, 8.2.

local H        = require("tests.session.mock_adapter")
local dap_stub = require("tests.helpers.dap_stub")
local reload   = require("tests.helpers.reload_inline_values")

local function fresh()
  H.reset()
  H.setup()
  reload.reload()
  local pool = require("nvim-dapper.extmark_pool")
  pcall(pool._reset)
end

-- Create a listed buffer with a given path and lines. Returns the buf handle.
local function make_buf(path, lines)
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, path)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  return buf
end

-- Return all extmarks in the "inline-values" namespace on `buf`.
-- Details are included (virt_text is in details.virt_text).
local function get_marks(buf)
  local pool   = require("nvim-dapper.extmark_pool")
  local ns_id  = pool.concern("inline-values").id
  return vim.api.nvim_buf_get_extmarks(buf, ns_id, 0, -1, { details = true })
end

-- Standard stub responses for a simple stopped scenario.
local function respond_stopped(buf_path, frame_id, thread_id, variables)
  -- stackTrace
  assert.equals(1, dap_stub.count("stackTrace"))
  dap_stub.respond_pending("stackTrace", {
    stackFrames = {
      { id = frame_id, name = "main", source = { path = buf_path }, line = 1 },
    },
  })
  -- scopes
  assert.equals(1, dap_stub.count("scopes"))
  dap_stub.respond_pending("scopes", {
    scopes = {
      { name = "Locals", variablesReference = 100, expensive = false },
    },
  })
  -- variables
  assert.equals(1, dap_stub.count("variables"))
  dap_stub.respond_pending("variables", { variables = variables })
end

describe("inline-values annotation on stopped (§5)", function()
  local view, buf

  before_each(function()
    fresh()
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.inline_values")
    view.setup({})
    buf = make_buf("/tmp/iv_test.lua", {
      "-- header",
      "local a = 1",
      "local x = 42",   -- line 3 (1-indexed) = 2 (0-indexed)
      "local b = 2",
    })
  end)

  after_each(function()
    if view then pcall(view._reset) end
    if buf and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    dap_stub.uninstall()
    H.teardown()
  end)

  it("5.8 stopped places virt_text extmark containing variable name and value", function()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)

    respond_stopped("/tmp/iv_test.lua", 42, 1, {
      { name = "x", value = "42", type = "number" },
    })

    local marks = get_marks(buf)
    assert.equals(1, #marks, "expected exactly one extmark")
    -- mark: { mark_id, row, col, details }
    assert.equals(2, marks[1][2], "extmark should be on row 2 (0-indexed = line 3)")
    local vt = marks[1][4].virt_text
    -- Find the text containing "x"
    local text = table.concat(vim.tbl_map(function(c) return c[1] end, vt))
    assert.is_truthy(text:find("x"), "virt_text should contain variable name 'x'")
    assert.is_truthy(text:find("42"), "virt_text should contain value '42'")
  end)

  it("5.8 no extmark when source path has no matching buffer", function()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)

    -- Respond with a source path that doesn't match our buffer.
    assert.equals(1, dap_stub.count("stackTrace"))
    dap_stub.respond_pending("stackTrace", {
      stackFrames = {
        { id = 42, name = "main", source = { path = "/no/such/file.lua" }, line = 1 },
      },
    })
    -- scopes should NOT have been requested (no matching buffer).
    assert.equals(0, dap_stub.count("scopes"))
    assert.equals(0, #get_marks(buf))
  end)

  it("5.8 expensive scopes are NOT fetched", function()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)

    assert.equals(1, dap_stub.count("stackTrace"))
    dap_stub.respond_pending("stackTrace", {
      stackFrames = {
        { id = 42, name = "main", source = { path = "/tmp/iv_test.lua" }, line = 1 },
      },
    })
    assert.equals(1, dap_stub.count("scopes"))
    dap_stub.respond_pending("scopes", {
      scopes = {
        { name = "Locals",  variablesReference = 100, expensive = false },
        { name = "Globals", variablesReference = 200, expensive = true  },
      },
    })
    -- Only one variables request: for Locals (ref=100). Globals is expensive.
    assert.equals(1, dap_stub.count("variables"))
    local args = dap_stub.calls()
    local var_call = nil
    for _, c in ipairs(args) do
      if c.command == "variables" then var_call = c.args end
    end
    assert.equals(100, var_call.variablesReference)
  end)

  it("5.8 annotation respects max_vars cap", function()
    view._reset()
    reload.reload()
    view = require("nvim-dapper.views.inline_values")
    view.setup({ max_vars = 2 })

    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)

    assert.equals(1, dap_stub.count("stackTrace"))
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 42, source = { path = "/tmp/iv_test.lua" }, line = 1 } },
    })
    assert.equals(1, dap_stub.count("scopes"))
    dap_stub.respond_pending("scopes", {
      scopes = { { name = "Locals", variablesReference = 100, expensive = false } },
    })
    -- The variables request should ask for count = max_vars = 2.
    local var_call = nil
    for _, c in ipairs(dap_stub.calls()) do
      if c.command == "variables" then var_call = c.args end
    end
    assert.equals(2, var_call.count)
  end)

  it("5.7 buffer with more lines than max_lines is skipped", function()
    view._reset()
    reload.reload()
    view = require("nvim-dapper.views.inline_values")
    view.setup({ max_lines = 2 })  -- our test buffer has 4 lines → should be skipped

    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)

    assert.equals(1, dap_stub.count("stackTrace"))
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 42, source = { path = "/tmp/iv_test.lua" }, line = 1 } },
    })
    dap_stub.respond_pending("scopes", {
      scopes = { { name = "Locals", variablesReference = 100, expensive = false } },
    })
    dap_stub.respond_pending("variables", {
      variables = { { name = "x", value = "42", type = "number" } },
    })
    -- Buffer was skipped, no extmarks.
    assert.equals(0, #get_marks(buf))
  end)

  it("5.8 multiple variables on the same line are concatenated in one extmark", function()
    -- Buffer where the first (and only) occurrence of both `alpha` and `beta`
    -- is the same line. This is the only construction that exercises the
    -- concat path: scan_lines records the FIRST whole-word match per variable,
    -- so to land both on the same line, neither name may appear earlier.
    local concat_buf = make_buf("/tmp/iv_concat.lua", {
      "-- header (no variable names here)",
      "local alpha, beta = 1, 2",     -- line 2 (0-indexed: 1) — both first match here
      "return alpha + beta",
    })

    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)

    assert.equals(1, dap_stub.count("stackTrace"))
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 42, source = { path = "/tmp/iv_concat.lua" }, line = 2 } },
    })
    dap_stub.respond_pending("scopes", {
      scopes = { { name = "Locals", variablesReference = 100, expensive = false } },
    })
    dap_stub.respond_pending("variables", {
      variables = {
        { name = "alpha", value = "1", type = "number" },
        { name = "beta",  value = "2", type = "number" },
      },
    })

    local ns_id = require("nvim-dapper.extmark_pool").concern("inline-values").id
    local marks = vim.api.nvim_buf_get_extmarks(concat_buf, ns_id, 0, -1, { details = true })

    -- Exactly one extmark on row 1, with BOTH variable names in its virt_text.
    assert.equals(1, #marks, "concat case must produce a single extmark, not one per variable")
    assert.equals(1, marks[1][2], "extmark must be on row 1 (the shared line)")

    local vt = marks[1][4].virt_text
    local text = table.concat(vim.tbl_map(function(c) return c[1] end, vt))
    assert.is_truthy(text:find("alpha"), "virt_text must contain 'alpha'")
    assert.is_truthy(text:find("beta"),  "virt_text must contain 'beta'")
    -- Order is preserved: alpha before beta.
    assert.is_true(text:find("alpha") < text:find("beta"),
      "variables should be concatenated in their original order")

    if concat_buf and vim.api.nvim_buf_is_valid(concat_buf) then
      vim.api.nvim_buf_delete(concat_buf, { force = true })
    end
  end)
end)

describe("inline-values staleness guard (§6)", function()
  local view, buf

  before_each(function()
    fresh()
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.inline_values")
    view.setup({})
    buf = make_buf("/tmp/iv_stale.lua", {
      "local x = 10",
      "local y = 20",
    })
  end)

  after_each(function()
    if view then pcall(view._reset) end
    if buf and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    dap_stub.uninstall()
    H.teardown()
  end)

  it("6.1 second stopped before first stackTrace response discards first response", function()
    -- First stopped at frame 42.
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)
    assert.equals(1, dap_stub.count("stackTrace"))

    -- Second stopped before the first stackTrace response arrives → bumps generation.
    H.stop_at("s1", 1, 99)
    vim.wait(50, function() return dap_stub.count("stackTrace") >= 2 end, 5)

    -- Now respond to the FIRST stackTrace (generation N, now stale).
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 42, source = { path = "/tmp/iv_stale.lua" }, line = 1 } },
    })
    -- The stale response should not issue a scopes request.
    assert.equals(0, dap_stub.count("scopes"))

    -- Respond to the second stackTrace (current generation N+1).
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 99, source = { path = "/tmp/iv_stale.lua" }, line = 1 } },
    })
    assert.equals(1, dap_stub.count("scopes"))
  end)
end)

describe("inline-values clear on resume (§7)", function()
  local view, buf

  before_each(function()
    fresh()
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.inline_values")
    view.setup({})
    buf = make_buf("/tmp/iv_clear.lua", {
      "local x = 1",
      "local y = 2",
    })
  end)

  after_each(function()
    if view then pcall(view._reset) end
    if buf and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    dap_stub.uninstall()
    H.teardown()
  end)

  -- Helper: fully annotate the buffer, returning when extmarks are present.
  local function annotate()
    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 42, source = { path = "/tmp/iv_clear.lua" }, line = 1 } },
    })
    dap_stub.respond_pending("scopes", {
      scopes = { { name = "Locals", variablesReference = 100, expensive = false } },
    })
    dap_stub.respond_pending("variables", {
      variables = { { name = "x", value = "1", type = "number" } },
    })
    assert.is_true(#get_marks(buf) > 0, "precondition: extmarks placed")
  end

  it("7.2 annotations cleared on continued", function()
    annotate()
    H.continue("s1", 1)
    assert.equals(0, #get_marks(buf))
  end)

  it("7.2 annotations cleared on session_terminated", function()
    annotate()
    H.stop_at("s1", 1, 42)  -- re-stop to reset timer state
    H.exit("s1", 0)
    H.terminate("s1")
    H.flush_timers()
    assert.equals(0, #get_marks(buf))
  end)

  it("7.2 annotations cleared on adapter_failed", function()
    -- Place annotations via the established s1 stopped flow.
    annotate()
    -- A second (launch) session starts but exits before init → adapter_failed.
    -- The inline_values handler clears regardless of which session failed.
    H.start_session("s2", false)
    H.exit("s2", 1)
    assert.equals(0, #get_marks(buf),
      "extmarks should be cleared when adapter_failed fires")
  end)

  it("7.2 annotations cleared on attach_failed", function()
    annotate()
    -- An attach session that disconnects before init emits attach_failed.
    H.start_session("s3", true)
    H.disconnect("s3")
    assert.equals(0, #get_marks(buf),
      "extmarks should be cleared when attach_failed fires")
  end)
end)

describe("inline-values re-annotation on frame_changed (§8)", function()
  local view, buf

  before_each(function()
    fresh()
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.inline_values")
    view.setup({})
    buf = make_buf("/tmp/iv_reann.lua", {
      "local x = 1",
      "local y = 2",
      "local z = 3",
    })
  end)

  after_each(function()
    if view then pcall(view._reset) end
    if buf and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    dap_stub.uninstall()
    H.teardown()
  end)

  it("8.2 frame_changed clears existing annotations before re-annotating", function()
    -- First stop: annotate with x=1.
    H.stop_at("s1", 1, 10)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 10, source = { path = "/tmp/iv_reann.lua" }, line = 1 } },
    })
    dap_stub.respond_pending("scopes", {
      scopes = { { name = "Locals", variablesReference = 100, expensive = false } },
    })
    dap_stub.respond_pending("variables", {
      variables = { { name = "x", value = "1", type = "number" } },
    })
    local marks_before = get_marks(buf)
    assert.is_true(#marks_before > 0, "precondition: extmarks from first stop")

    -- Navigate to a different frame (frame_changed).
    -- The session manager's focus_frame fires frame_changed.
    -- We simulate by firing stackTrace (which triggers frame_changed when frame changes).
    -- For simplicity, use H.move_frame which calls after.stackTrace.
    H.move_frame("s1", 20)  -- changes current_frame to 20 → frame_changed event

    -- After frame_changed: old marks should be cleared.
    assert.equals(0, #get_marks(buf), "old extmarks should be cleared on frame_changed")

    -- The re-annotation pipeline should have started.
    vim.wait(50, function() return dap_stub.count("stackTrace") >= 2 end, 5)
    assert.is_true(dap_stub.count("stackTrace") >= 2)

    -- Respond with new frame annotations (z=3).
    dap_stub.respond_pending("stackTrace", {
      stackFrames = { { id = 20, source = { path = "/tmp/iv_reann.lua" }, line = 1 } },
    })
    dap_stub.respond_pending("scopes", {
      scopes = { { name = "Locals", variablesReference = 200, expensive = false } },
    })
    dap_stub.respond_pending("variables", {
      variables = { { name = "z", value = "3", type = "number" } },
    })

    -- New marks should be present.
    local marks_after = get_marks(buf)
    assert.is_true(#marks_after > 0, "new extmarks should appear after re-annotation")

    -- And the new marks should be for 'z', not 'x'.
    local found_z = false
    for _, m in ipairs(marks_after) do
      local vt = m[4].virt_text or {}
      for _, chunk in ipairs(vt) do
        if chunk[1] and chunk[1]:find("z") then found_z = true end
      end
    end
    assert.is_true(found_z, "re-annotation should show 'z' variable")
  end)
end)
