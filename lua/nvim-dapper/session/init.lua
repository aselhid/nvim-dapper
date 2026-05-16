--- Public API for the nvim-dapper session manager.
---
--- This is the ONLY file that downstream code should import.
--- `manager.lua`, `events.lua`, and `types.lua` are private.
---
--- Usage (mount):
---   local session = require("nvim-dapper.session")
---   session.subscribe("my-view", function(event)
---     if event.kind == "stopped" then
---       -- read pull accessors from inside the handler (D2: state updated first)
---       local frame = session.current_frame()
---     end
---   end)
---
--- Usage (unmount):
---   session.unsubscribe("my-view")
---
--- Handler contract:
---   Handlers run synchronously on nvim-dap's event-dispatch path (main thread).
---   Do NOT call blocking primitives (vim.fn.system, io.read, vim.wait with
---   non-zero timeout) from any function reachable from a handler.
---   See docs/contributing.md.
---
--- The `event.data` field is an escape hatch for raw nvim-dap payloads.
--- Downstream code MUST NOT read `event.data`; any needed field must be
--- promoted to a named field on the payload.  A CI lint enforces this.

local manager = require("nvim-dapper.session.manager")

---@class dapper.SessionPublicAPI
local M = {}

--- Subscribe a handler under subscriber_id.
--- Multiple handlers may be registered under the same id.
--- @param subscriber_id string  non-empty, e.g. "variables-view"
--- @param handler fun(event: dapper.SessionEvent)
M.subscribe = manager.subscribe

--- Remove every handler registered under subscriber_id (atomic teardown).
--- Safe to call even if subscriber_id was never registered.
--- @param subscriber_id string
M.unsubscribe = manager.unsubscribe

--- Return the focused session id, or nil if no session is active.
--- @return dapper.SessionId|nil
M.current_session = manager.current_session

--- Return the focused thread id of the focused session, or nil.
--- Focus is sticky: persists across continued events.
--- @return integer|nil
M.current_thread = manager.current_thread

--- Return the frame id of the focused thread, or nil when not paused.
--- @return integer|nil
M.current_frame = manager.current_frame

--- Return true iff the focused thread of the focused session is currently stopped.
--- @return boolean
M.is_paused = manager.is_paused

--- Return true iff a session is active and the focused thread is not stopped.
--- @return boolean
M.is_running = manager.is_running

--- Remove the manager's nvim-dap listeners and reset internal state.
--- Intended for plugin reload / shutdown; re-requiring the module reinstalls.
M.teardown = manager.teardown

return M
