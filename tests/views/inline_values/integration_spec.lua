-- Inline-values integration spec.
-- Covers task 9.1: full lifecycle: setup → stopped → extmarks → continued → cleared
-- → frame_changed → re-annotated.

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

local function make_buf(path, lines)
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(buf, path)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  return buf
end

local function get_marks(buf)
  local pool  = require("nvim-dapper.extmark_pool")
  local ns_id = pool.concern("inline-values").id
  return vim.api.nvim_buf_get_extmarks(buf, ns_id, 0, -1, { details = true })
end

describe("inline-values full lifecycle (§9)", function()
  local view, buf
  local BUF_PATH = "/tmp/iv_integration.lua"

  before_each(function()
    fresh()
    H.start_session("s1")
    H.init_session("s1")
    dap_stub.install({ active = true })
    view = require("nvim-dapper.views.inline_values")
    view.setup({})
    buf = make_buf(BUF_PATH, {
      "-- integration test file",
      "local x = 10",         -- line 2 (1-indexed) = row 1 (0-indexed)
      "local y = 20",         -- line 3 (1-indexed) = row 2 (0-indexed)
      "return x + y",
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

  it("9.1 full lifecycle: stopped → extmarks present → continued → extmarks cleared → frame_changed → re-annotated", function()

    -- ── Phase 1: stopped event → extmarks placed ──────────────────────────────

    H.stop_at("s1", 1, 42)
    vim.wait(50, function() return dap_stub.count("stackTrace") > 0 end, 5)
    assert.equals(1, dap_stub.count("stackTrace"), "stackTrace should be requested on stopped")

    dap_stub.respond_pending("stackTrace", {
      stackFrames = {
        { id = 42, name = "main", source = { path = BUF_PATH }, line = 2 },
      },
    })
    assert.equals(1, dap_stub.count("scopes"), "scopes should be requested after stackTrace")

    dap_stub.respond_pending("scopes", {
      scopes = {
        { name = "Locals", variablesReference = 100, expensive = false },
      },
    })
    assert.equals(1, dap_stub.count("variables"), "variables should be requested after scopes")

    dap_stub.respond_pending("variables", {
      variables = {
        { name = "x", value = "10", type = "number" },
        { name = "y", value = "20", type = "number" },
      },
    })

    local marks = get_marks(buf)
    assert.is_true(#marks >= 1, "extmarks should be placed after annotation pipeline")

    -- Verify content: at least one mark should contain "x" and "10".
    local found_x = false
    for _, m in ipairs(marks) do
      local vt = m[4].virt_text or {}
      for _, chunk in ipairs(vt) do
        if chunk[1] and chunk[1]:find("x") then found_x = true end
      end
    end
    assert.is_true(found_x, "annotation should include variable 'x'")

    -- ── Phase 2: continued → extmarks cleared ─────────────────────────────────

    H.continue("s1", 1)
    assert.equals(0, #get_marks(buf), "extmarks should be cleared on continued")

    -- ── Phase 3: stopped again + frame_changed → re-annotated ─────────────────

    H.stop_at("s1", 1, 55)
    vim.wait(50, function() return dap_stub.count("stackTrace") >= 2 end, 5)
    assert.is_true(dap_stub.count("stackTrace") >= 2, "second stackTrace on re-stop")

    dap_stub.respond_pending("stackTrace", {
      stackFrames = {
        { id = 55, name = "inner", source = { path = BUF_PATH }, line = 3 },
      },
    })
    dap_stub.respond_pending("scopes", {
      scopes = {
        { name = "Locals", variablesReference = 200, expensive = false },
      },
    })
    dap_stub.respond_pending("variables", {
      variables = {
        { name = "y", value = "99", type = "number" },
      },
    })

    local marks2 = get_marks(buf)
    assert.is_true(#marks2 >= 1, "extmarks should be re-placed after second stop")

    -- Navigate to a different frame.
    H.move_frame("s1", 77)
    assert.equals(0, #get_marks(buf), "extmarks should be cleared on frame_changed")

    -- Wait for the re-annotation stackTrace.
    vim.wait(50, function() return dap_stub.count("stackTrace") >= 3 end, 5)
    assert.is_true(dap_stub.count("stackTrace") >= 3, "stackTrace for frame_changed re-annotation")

    dap_stub.respond_pending("stackTrace", {
      stackFrames = {
        { id = 77, name = "outer", source = { path = BUF_PATH }, line = 2 },
      },
    })
    dap_stub.respond_pending("scopes", {
      scopes = {
        { name = "Locals", variablesReference = 300, expensive = false },
      },
    })
    dap_stub.respond_pending("variables", {
      variables = {
        { name = "x", value = "42", type = "number" },
      },
    })

    local marks3 = get_marks(buf)
    assert.is_true(#marks3 >= 1, "extmarks should be present after frame_changed re-annotation")
  end)
end)
