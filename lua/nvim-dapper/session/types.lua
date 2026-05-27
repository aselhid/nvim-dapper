-- LuaCATS type annotations only — no runtime code.

---@alias dapper.SessionId string

---@alias dapper.SessionEventKind
---| "session_started"
---| "session_terminated"
---| "stopped"
---| "continued"
---| "thread_changed"
---| "frame_changed"
---| "focus_changed"
---| "output"
---| "adapter_failed"
---| "attach_failed"
---| "breakpoint"

---@class dapper.Frame
---@field id integer
---@field name string
---@field source table|nil
---@field line integer|nil
---@field column integer|nil

---@class dapper.Thread
---@field id integer
---@field name string
---@field stopped boolean

---@class dapper.SessionEvent
---@field kind dapper.SessionEventKind
---@field session_id dapper.SessionId
---@field thread_id integer|nil
---@field frame_id integer|nil
---@field previous_session_id dapper.SessionId|nil
---@field previous_thread_id integer|nil
---@field reason string|nil
---@field text string|nil
---@field source table|nil    -- OUTPUT event: DAP source object (path, name, …)
---@field line integer|nil    -- OUTPUT event: 1-based source line
---@field column integer|nil  -- OUTPUT event: 1-based source column
---@field data table|nil   -- escape hatch; MUST NOT be read outside lua/nvim-dapper/session/

---@class dapper.SessionEntry
---@field session_id dapper.SessionId
---@field parent_session_id dapper.SessionId|nil
---@field root_session_id dapper.SessionId
---@field is_child_session boolean
---@field focused_thread_id integer|nil     -- sticky focus; persists across continued
---@field frame_id integer|nil              -- frame of the focused thread when stopped
---@field last_frame_id_seen integer|nil|false  -- last frame id observed; false = before first stop (initial-pause sentinel)
---@field stopped_threads table<integer, boolean>  -- threads currently in stopped state
---@field stopped_thread_frames table<integer, integer|nil>  -- latest stopped frame id per stopped thread
---@field stopped_thread_frame_details table<integer, dapper.Frame|nil>  -- latest stopped frame object per stopped thread
---@field initialized boolean
---@field terminated_paths table<string, boolean>  -- which termination events have arrived
---@field exit_code integer|nil             -- adapter exit code from event_exited, if any
---@field termination_timer any|nil         -- vim.defer_fn timer handle
---@field init_timeout_timer any|nil        -- init-timeout timer handle
---@field is_attach boolean                 -- true when session started via attach
---@field status dapper.SessionStatus       -- display-oriented focused-session snapshot

---@class dapper.SessionStatus
---@field state "idle"|"running"|"paused"|"stopped"
---@field label "IDLE"|"RUNNING"|"PAUSED"|"STOPPED"
---@field profile string|nil
---@field request string|nil
---@field target string|nil
---@field connection string|nil
---@field pid string|number|nil
---@field location string|nil
---@field reason string|nil

return {}
