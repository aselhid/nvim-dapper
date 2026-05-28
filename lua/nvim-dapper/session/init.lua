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
---   Handlers registered under one subscriber_id run FIFO. Ordering between
---   different subscriber_id keys is intentionally unspecified.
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

--- Return a display-oriented snapshot for the focused or last stopped session.
--- @return dapper.SessionStatus
M.current_status = manager.current_status

--- Return the current source-breakpoint state of the focused session.
--- See `dap-session-manager` capability spec for the record shape.
--- @return table[]
M.current_breakpoints = manager.current_breakpoints

--- Return the current function-breakpoint state of the focused session.
--- @return table[]
M.current_function_breakpoints = manager.current_function_breakpoints

--- Return the current exception-filter state of the focused session.
--- @return table[]
M.current_exception_filters = manager.current_exception_filters

--- Re-read `require("dap.breakpoints").get()` and dispatch a `breakpoint`
--- event. Used by the breakpoints view at panel mount with no active
--- session, so the manager picks up out-of-session keymap-driven
--- breakpoint mutations.
M.sync_breakpoints = manager.sync_breakpoints

--- Mutate the focused-frame state and dispatch a `frame_changed`
--- event carrying the new frame id. See `dap-session-manager`
--- capability spec (add-stack-view §2). Validates the supplied frame id
--- against the manager's per-thread known-frame set (populated by the
--- internal `after.stackTrace` listener). Raises a clear error on
--- invalid input; a no-op if the frame is already focused. Issues no
--- DAP request and creates no buffer or namespace.
--- @param frame_id integer
M.focus_frame = manager.focus_frame

--- Remove the manager's nvim-dap listeners and reset internal state.
--- Intended for plugin reload / shutdown; re-requiring the module reinstalls.
M.teardown = manager.teardown

---Install or remove a raw nvim-dap on_session listener under `key`.
---Intended for integration modules that need active-session timing without
---directly mutating `dap.listeners` outside the session boundary.
M.set_dap_on_session_listener = manager.set_dap_on_session_listener

return M
