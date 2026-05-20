-- Event-kind string constants and payload constructor.

local M = {}

M.SESSION_STARTED    = "session_started"
M.SESSION_TERMINATED = "session_terminated"
M.STOPPED            = "stopped"
M.CONTINUED          = "continued"
M.THREAD_CHANGED     = "thread_changed"
M.FRAME_CHANGED      = "frame_changed"
M.FOCUS_CHANGED      = "focus_changed"
M.OUTPUT             = "output"
M.ADAPTER_FAILED     = "adapter_failed"
M.ATTACH_FAILED      = "attach_failed"
M.BREAKPOINT         = "breakpoint"

local VALID_KINDS = {
  [M.SESSION_STARTED]    = true,
  [M.SESSION_TERMINATED] = true,
  [M.STOPPED]            = true,
  [M.CONTINUED]          = true,
  [M.THREAD_CHANGED]     = true,
  [M.FRAME_CHANGED]      = true,
  [M.FOCUS_CHANGED]      = true,
  [M.OUTPUT]             = true,
  [M.ADAPTER_FAILED]     = true,
  [M.ATTACH_FAILED]      = true,
  [M.BREAKPOINT]         = true,
}

---@param kind string
---@return boolean
function M.is_valid_kind(kind)
  return VALID_KINDS[kind] == true
end

---Construct a validated event payload.
---Asserts that `kind` is a known SessionEventKind; merges `fields` into the event.
---@param kind dapper.SessionEventKind
---@param fields table<string, any>
---@return dapper.SessionEvent
function M.make(kind, fields)
  assert(VALID_KINDS[kind], "Unknown event kind: " .. tostring(kind))
  local event = { kind = kind }
  if fields then
    for k, v in pairs(fields) do
      event[k] = v
    end
  end
  return event
end

return M
