--- Test helper: a swappable fake `dap` module.
---
--- Replaces `package.loaded["dap"]` with a stub whose `session():request(...)`
--- records calls and lets tests inject responses synchronously. Use in tests
--- that need to assert §3.4 lazy-fetch behaviour by counting requests rather
--- than inspecting rendered rows.
---
--- Usage:
---   local dap_stub = require("tests.helpers.dap_stub")
---   dap_stub.install({ active = true })
---   -- exercise the view
---   assert.equals(1, dap_stub.count("scopes"))
---   dap_stub.respond("scopes", { scopes = { ... } })   -- fire pending cb
---   dap_stub.uninstall()

local M = {}

---@class dapper.test.DapStubCall
---@field command string
---@field args    table|nil
---@field cb      fun(err: any, body: any)|nil
---@field gen     integer            generation counter at issue time

local saved_loaded_dap = nil
local active = false

---@type dapper.test.DapStubCall[]
local calls = {}
local seq = 0

---Default response queue per command (FIFO). If a request issues and a
---queued response exists, the response is fired synchronously inside the
---call (matching the real adapter's "callback eventually" contract is the
---caller's job — most §3.4 tests can use the synchronous form).
local responses = {}  ---@type table<string, { err: any, body: any }[]>

local session_singleton

local function make_session()
  return {
    capabilities = {},
    request = function(_self, command, args, cb)
      seq = seq + 1
      local call = { command = command, args = args, cb = cb, gen = seq }
      calls[#calls + 1] = call
      local queue = responses[command]
      if queue and #queue > 0 then
        local r = table.remove(queue, 1)
        if cb then cb(r.err, r.body) end
      end
      return call
    end,
    set_exception_breakpoints = function(_self, filters, exception_options, cb)
      seq = seq + 1
      local call = {
        command = "set_exception_breakpoints",
        filters = filters,
        exceptionOptions = exception_options,
        cb = cb,
        gen = seq,
      }
      calls[#calls + 1] = call
      local queue = responses.set_exception_breakpoints
      if queue and #queue > 0 then
        local r = table.remove(queue, 1)
        if cb then cb(r.err, r.body) end
      end
      return call
    end,
  }
end

---Install the stub. `opts.active = false` makes `session()` return nil to
---model the "no active session" branch.
---@param opts { active: boolean }|nil
function M.install(opts)
  opts = opts or { active = true }
  if not active then
    saved_loaded_dap = package.loaded["dap"]
    active = true
  end
  calls = {}
  seq = 0
  responses = {}
  session_singleton = opts.active and make_session() or nil
  if session_singleton and type(opts.capabilities) == "table" then
    session_singleton.capabilities = opts.capabilities
  end
  package.loaded["dap"] = {
    defaults = opts.defaults or {},
    session = function() return session_singleton end,
  }
end

function M.uninstall()
  if not active then return end
  package.loaded["dap"] = saved_loaded_dap
  saved_loaded_dap = nil
  active = false
  session_singleton = nil
  calls = {}
  seq = 0
  responses = {}
end

---Count requests issued with the given command.
---@param command string
---@return integer
function M.count(command)
  local n = 0
  for _, c in ipairs(calls) do
    if c.command == command then n = n + 1 end
  end
  return n
end

---Return the call list (most recent at end).
---@return dapper.test.DapStubCall[]
function M.calls()
  local out = {}
  for i, c in ipairs(calls) do out[i] = c end
  return out
end

---Queue a response for the next request with `command`. If a request has
---already been issued and the call's `cb` is still pending (no queued
---response was available at issue time), use `respond_pending(command, ...)`
---instead.
---@param command string
---@param body table
---@param err any|nil
function M.queue_response(command, body, err)
  responses[command] = responses[command] or {}
  table.insert(responses[command], { err = err, body = body })
end

---Fire the callback for the oldest pending call to `command`.
---@param command string
---@param body table
---@param err any|nil
function M.respond_pending(command, body, err)
  for _, c in ipairs(calls) do
    if c.command == command and c.cb then
      local cb = c.cb
      c.cb = nil
      cb(err, body)
      return true
    end
  end
  return false
end

return M
