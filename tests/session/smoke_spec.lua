-- vscode-js-debug smoke test (D6 layer 2).
--
-- Requires:
--   - vscode-js-debug installed and on PATH (or VSCODEJSDEBUG env var set to the
--     path of the js-debug extension directory)
--   - A real Neovim session with nvim-dap loaded
--
-- Run locally:
--   nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedFile tests/session/smoke_spec.lua"
--
-- CI: runs unconditionally; fails on missing dependency.
-- The pinned nvim-dap version this test was verified against: 0.8.0 (commit d5b09c2).
-- If this test fails after an nvim-dap upgrade, check for changes to
-- after.stackTrace, after.event_initialized, and session.current_frame.

local function find_vscode_js_debug()
  local path = vim.env.VSCODEJSDEBUG
  if path and path ~= "" then return path end

  -- Common install locations.
  local candidates = {
    vim.fn.expand("~/.vscode/extensions"),
    vim.fn.expand("~/.vscode-server/extensions"),
    "/usr/local/lib/vscode-js-debug",
    vim.fn.expand("~/node_modules/vscode-js-debug"),
  }
  for _, base in ipairs(candidates) do
    local matches = vim.fn.glob(base .. "/ms-vscode.js-debug*/extension", false, true)
    if matches and #matches > 0 then
      return matches[1]
    end
  end
  return nil
end

local js_debug_path = find_vscode_js_debug()

local function skip_locally(msg)
  local in_ci = vim.env.CI == "true" or vim.env.GITHUB_ACTIONS == "true"
  if in_ci then
    error("CI smoke test failed: " .. msg ..
      "\nPinned nvim-dap: 0.8.0 (commit d5b09c2). Check nvim-dap upgrade compatibility.")
  else
    -- In non-CI env, log a visible warning and mark as pending.
    vim.notify("[nvim-dapper] SMOKE TEST SKIPPED: " .. msg, vim.log.levels.WARN)
    pending(msg)
  end
end

local function wait_for_event(recorded, kind, timeout_ms)
  local deadline = vim.uv.hrtime() + timeout_ms * 1e6
  while vim.uv.hrtime() < deadline do
    for _, e in ipairs(recorded) do
      if e.kind == kind then return e end
    end
    vim.wait(50)
  end
  return nil
end

describe("Smoke test: vscode-js-debug", function()
  local dap
  local session_mgr
  local recorded = {}

  before_each(function()
    if not js_debug_path then
      skip_locally("vscode-js-debug not found. Set VSCODEJSDEBUG env var to its extension directory.")
      return
    end

    local ok_dap
    ok_dap, dap = pcall(require, "dap")
    if not ok_dap then
      skip_locally("nvim-dap not available")
      return
    end

    session_mgr = require("nvim-dapper.session")
    recorded = {}

    session_mgr.subscribe("smoke-test", function(event)
      table.insert(recorded, vim.deepcopy(event))
    end)

    -- Configure vscode-js-debug adapter.
    dap.adapters["pwa-node"] = {
      type = "server",
      host = "localhost",
      port = "${port}",
      executable = {
        command = "node",
        args = {
          js_debug_path .. "/src/dapDebugServer.js",
          "${port}",
        },
      },
    }

    dap.configurations.javascript = {{
      type    = "pwa-node",
      request = "launch",
      name    = "smoke-test",
      program = "${workspaceFolder}/tests/session/smoke_script.js",
      cwd     = vim.fn.getcwd(),
      stopOnEntry = false,
    }}
  end)

  after_each(function()
    if session_mgr then session_mgr.unsubscribe("smoke-test") end
    if dap then pcall(function() dap.terminate() end) end
    if dap then vim.wait(500) end
  end)

  -- ── 6.1 + 6.2 + 6.3: full smoke sequence ──────────────────────────────

  it("6.1/6.2 session_started → stopped → frame_changed (up/down) → continued → terminated", function()
    -- Skip if prerequisites were not met in before_each.
    if not js_debug_path or not dap then return end

    -- The test script is a committed fixture at tests/session/smoke_script.js.
    -- We read it (rather than rewriting it) so the test cannot dirty the
    -- working tree and so the fixture is a single source of truth.
    -- Resolve via this file's own location rather than CWD so the test works
    -- under any runner.
    local this_file = debug.getinfo(1, "S").source:sub(2)  -- strip leading "@"
    local script_path = vim.fn.fnamemodify(this_file, ":h") .. "/smoke_script.js"
    local rf = io.open(script_path, "r")
    assert(rf, "smoke_script.js fixture not found at " .. script_path)
    local script_text = rf:read("*a")
    rf:close()
    local script_lines = vim.split(script_text, "\n", { plain = true })
    -- vim.split on a trailing newline yields a final empty element; drop it.
    if script_lines[#script_lines] == "" then table.remove(script_lines) end

    -- Set a breakpoint at line 5 (const x = 1, inside helper()).
    -- nvim-dap's set_breakpoint() reads the current buffer and cursor position,
    -- so we temporarily make the script buffer current at line 5.
    local bp_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bp_buf, script_path)
    vim.api.nvim_buf_set_lines(bp_buf, 0, -1, false, script_lines)
    local orig_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_set_current_buf(bp_buf)
    vim.api.nvim_win_set_cursor(0, {5, 0})
    dap.set_breakpoint()
    vim.api.nvim_set_current_buf(orig_buf)

    -- Launch.
    dap.run(dap.configurations.javascript[1])

    -- Wait for session_started.
    local started = wait_for_event(recorded, "session_started", 10000)
    if not started then
      skip_locally("session_started not received within 10s — adapter may not have started")
    end
    assert.is_not_nil(started)
    local status = session_mgr.current_status()
    assert.equals("running", status.state)
    assert.equals("smoke-test", status.profile)
    assert.is_truthy(
      status.target and status.target:find("smoke_script.js", 1, true),
      "expected status target to include smoke_script.js, got " .. tostring(status.target)
    )

    -- Wait for stopped.
    local stopped = wait_for_event(recorded, "stopped", 10000)
    if not stopped then
      skip_locally("stopped not received — breakpoint may not have been hit")
    end
    assert.is_not_nil(stopped)
    assert.is_not_nil(stopped.thread_id)
    assert.is_not_nil(stopped.frame_id)

    -- Assert no frame_changed between session_started and first stopped.
    local fc_before_stopped = false
    for _, e in ipairs(recorded) do
      if e.kind == "frame_changed" then fc_before_stopped = true; break end
      if e.kind == "stopped" then break end
    end
    assert.is_false(fc_before_stopped, "frame_changed must not fire before first stopped")

    local frame_count_before_up = 0
    for _, e in ipairs(recorded) do
      if e.kind == "frame_changed" then frame_count_before_up = frame_count_before_up + 1 end
    end

    -- Drive dap.up() and assert frame_changed fires.
    dap.up()
    vim.wait(2000)
    local fc_after_up = 0
    local last_fc_frame = nil
    for _, e in ipairs(recorded) do
      if e.kind == "frame_changed" then
        fc_after_up = fc_after_up + 1
        last_fc_frame = e.frame_id
      end
    end
    assert.is_true(fc_after_up > frame_count_before_up, "frame_changed expected after dap.up()")
    -- The frame_id in the event should match dap.session().current_frame.id.
    local real_frame = dap.session() and dap.session().current_frame and dap.session().current_frame.id
    if real_frame then
      assert.equals(real_frame, last_fc_frame)
    end

    -- Drive dap.down() and assert another frame_changed.
    local fc_before_down = fc_after_up
    dap.down()
    vim.wait(2000)
    local fc_after_down = 0
    for _, e in ipairs(recorded) do
      if e.kind == "frame_changed" then fc_after_down = fc_after_down + 1 end
    end
    assert.is_true(fc_after_down > fc_before_down, "frame_changed expected after dap.down()")

    -- Continue and wait for session_terminated.
    dap.continue()
    local terminated = wait_for_event(recorded, "session_terminated", 10000)
    assert.is_not_nil(terminated, "session_terminated not received")

    -- Verify the full sequence order.
    local seq = {}
    for _, e in ipairs(recorded) do
      -- Only include the canonical lifecycle events.
      if e.kind == "session_started" or e.kind == "stopped" or
         e.kind == "frame_changed" or e.kind == "continued" or
         e.kind == "session_terminated" then
        table.insert(seq, e.kind)
      end
    end

    -- Expected: started, stopped, frame_changed (up), frame_changed (down), continued, terminated.
    assert.equals("session_started",    seq[1])
    assert.equals("stopped",            seq[2])
    assert.equals("frame_changed",      seq[3])  -- dap.up
    assert.equals("frame_changed",      seq[4])  -- dap.down
    -- continued and session_terminated may have other events between them; just check they appear.
    local has_continued   = false
    local has_terminated  = false
    for _, k in ipairs(seq) do
      if k == "continued"          then has_continued  = true end
      if k == "session_terminated" then has_terminated = true end
    end
    assert.is_true(has_continued,  "continued event expected")
    assert.is_true(has_terminated, "session_terminated event expected")
  end)
end)
