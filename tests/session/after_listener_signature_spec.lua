-- Contract spec: nvim-dap dispatches `after.<command>` listeners with the
-- shape `(session, err, body, request_args)`. The manager binds to this
-- contract; if upstream changes the shape, this test fails first.

local PROBE_KEY = "__nvim_dapper_contract_probe__"

describe("nvim-dap after.<command> listener dispatch shape", function()
  local dap
  local Session
  local original_listener

  before_each(function()
    dap = require("dap")
    Session = require("dap.session")
    original_listener = dap.listeners.after.stackTrace[PROBE_KEY]
  end)

  after_each(function()
    dap.listeners.after.stackTrace[PROBE_KEY] = original_listener
  end)

  it("delivers (session, err, body, request_args) to after.stackTrace", function()
    local captured = { fired = false }

    dap.listeners.after.stackTrace[PROBE_KEY] = function(...)
      captured.fired = true
      captured.argc = select("#", ...)
      captured.args = { ... }
      -- Record per-positional types separately so that `nil` in `args` (which
      -- elides table indices) doesn't lose information.
      captured.types = {}
      for i = 1, captured.argc do
        captured.types[i] = type(select(i, ...))
      end
    end

    -- Construct a session-shaped table backed by nvim-dap's real Session
    -- metatable. handle_body only needs `id`, `message_callbacks`, and
    -- `message_requests` populated to walk the response-dispatch path.
    local request_args = { threadId = 99, startFrame = 0, levels = 20 }
    local session = setmetatable({
      id = 9999,
      message_callbacks = { [1] = function() end },
      message_requests  = { [1] = request_args },
    }, { __index = Session })

    session:handle_body(vim.json.encode({
      type        = "response",
      request_seq = 1,
      success     = true,
      command     = "stackTrace",
      body        = { stackFrames = {} },
    }))

    -- handle_body wraps dispatch in vim.schedule(); drain.
    vim.wait(200, function() return captured.fired end)

    assert.is_true(captured.fired, "probe was never invoked")
    assert.is_true(captured.argc >= 4,
      "expected at least 4 positional args, got " .. tostring(captured.argc))
    -- arg #1 is the session table.
    assert.equals("table", captured.types[1])
    -- arg #2 is `err`: `nil` on success, table on error.
    assert.is_true(captured.args[2] == nil or type(captured.args[2]) == "table")
    -- arg #3 is the response body table.
    assert.equals("table", captured.types[3])
    -- arg #4 is the original request args table.
    assert.equals("table", captured.types[4])
    assert.equals(99, captured.args[4].threadId)
  end)

  it("delivers a non-nil err table on failure response", function()
    local captured = { fired = false }

    dap.listeners.after.stackTrace[PROBE_KEY] = function(...)
      captured.fired = true
      captured.args = { ... }
      captured.argc = select("#", ...)
    end

    local request_args = { threadId = 99, startFrame = 0, levels = 20 }
    local session = setmetatable({
      id = 9998,
      message_callbacks = { [2] = function() end },
      message_requests  = { [2] = request_args },
    }, { __index = Session })

    session:handle_body(vim.json.encode({
      type        = "response",
      request_seq = 2,
      success     = false,
      command     = "stackTrace",
      message     = "no such frame",
      body        = nil,
    }))

    vim.wait(200, function() return captured.fired end)

    assert.is_true(captured.fired, "probe was never invoked")
    -- arg #2 is the err table carrying the adapter's message.
    assert.equals("table", type(captured.args[2]))
    assert.equals("no such frame", captured.args[2].message)
  end)
end)
