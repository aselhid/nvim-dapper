# nvim-dapper Session Manager

The session manager is the single source of truth for live nvim-dap session
state in nvim-dapper.  Every Phase 1 view (variables, stack, inline values,
REPL) and the Phase 2 agent tool registry consume their session state through
this module.  Downstream code **MUST NOT** reach into nvim-dap directly.

## Dependency

Requires **nvim-dap ≥ 0.8.0** (verified against commit `d5b09c2`, 2024-01).
The hooks this module relies on:

| Hook | Purpose |
|---|---|
| `dap.listeners.before.launch` | Detect new session, start init-timeout |
| `dap.listeners.before.attach` | Detect attach session, start init-timeout |
| `dap.listeners.after.event_initialized` | Emit `session_started` |
| `dap.listeners.after.event_stopped` | Emit `stopped`, manage focus |
| `dap.listeners.after.event_continued` | Emit `continued` |
| `dap.listeners.after.event_exited` | Detect termination / `early_exit` |
| `dap.listeners.after.event_terminated` | Detect termination |
| `dap.listeners.after.event_thread` | Thread-exit focus management |
| `dap.listeners.after.event_output` | Emit `output` |
| `dap.listeners.after.stackTrace` | Primary `frame_changed` detection (D2) |
| `dap.listeners.after.disconnect` | Termination / `connection_closed_pre_init` |
| `dap.listeners.after.attach` | Detect `attach_error_response` |

If nvim-dap changes these tables, the `vscode-js-debug` smoke test will fail
before any downstream view breaks.

## API

```lua
local session = require("nvim-dapper.session")
```

### Subscribe / Unsubscribe

```lua
-- Register a handler under a subscriber_id (a caller-chosen non-empty string).
-- Multiple handlers may be registered under the same id.
session.subscribe("my-view", function(event)
  if event.kind == "stopped" then
    local frame = session.current_frame()  -- pull is synchronised with push (D2)
    -- ... render
  end
end)

-- Remove ALL handlers registered under "my-view" atomically (call on unmount).
session.unsubscribe("my-view")
```

`subscriber_id` is an arbitrary string key such as `"variables-view"`,
`"inline-values"`, `"investigation-surface"`.  It is **not** a Neovim extmark
namespace.

### Pull Accessors

All accessors are synchronous and describe the *focused* session:

| Accessor | Returns |
|---|---|
| `session.current_session()` | Focused session id (`string\|nil`) |
| `session.current_thread()` | Focused thread id (`integer\|nil`) |
| `session.current_frame()` | Current frame id (`integer\|nil`); nil when not paused |
| `session.is_paused()` | `true` iff focused thread is currently stopped |
| `session.is_running()` | `true` iff a session is active and not paused |
| `session.current_status()` | Fresh display snapshot for the focused session or last stopped session |

Accessors reflect state **after** the most recent dispatched event.  A view
mounting mid-session calls `current_frame()` to render its initial state
without waiting for the next event (the "pull" half of push+pull, design D2).

`current_status()` is the display-oriented accessor for UI chrome such as the
main panel statusline. It returns a fresh table on every call:

```lua
{
  state = "idle" | "running" | "paused" | "stopped",
  label = "IDLE" | "RUNNING" | "PAUSED" | "STOPPED",
  profile = "Debug API",          -- optional DAP config name
  request = "launch" | "attach",  -- optional
  target = "/repo/server.js",     -- optional program/url/cwd/processName hint
  connection = "127.0.0.1:9229",  -- optional host/address + port hint
  pid = 12345,                    -- optional processId
  location = "@ auth.js:18",      -- optional paused source location
  reason = "breakpoint",          -- optional stop/failure/termination reason
}
```

`IDLE` means no session is active and no terminated session is remembered.
`RUNNING` means the focused session has initialized and the focused thread is
not paused. `PAUSED` means the focused thread is stopped; when nvim-dap has
already populated `session.current_frame.source` and `line`, the manager adds
a compact `location` using the source basename. `STOPPED` means the focused
session terminated or failed and the manager is retaining its last display
metadata until a new session starts or the manager resets.

Profile, request, target, connection, and pid metadata are projected from the
existing `before.launch` / `before.attach` request arguments. The manager
supports both direct configuration tables and request-envelope shapes that
carry the debug configuration under `arguments` or `configuration`. It does
not retain the full request body for display and does not issue DAP requests to
improve the status snapshot.

### Event Payload Shape

Every event carries:

```lua
---@class dapper.SessionEvent
---@field kind       dapper.SessionEventKind  -- discriminant
---@field session_id string                   -- always non-nil
---@field thread_id  integer|nil
---@field frame_id   integer|nil
---@field previous_session_id string|nil      -- focus_changed only
---@field previous_thread_id  integer|nil     -- thread_changed only
---@field reason     string|nil               -- stopped reason, output category, failure reason
---@field text       string|nil               -- output text, error message
---@field data       table|nil                -- raw nvim-dap payload; DO NOT READ (see below)
```

### Event Kinds

| Kind | Meaning |
|---|---|
| `session_started` | A new debug session has initialised |
| `session_terminated` | The session has ended; `reason` ∈ `"exited"`, `"terminated"`, `"exited+terminated"` |
| `stopped` | The debuggee paused; `thread_id` and `frame_id` identify where |
| `continued` | A thread resumed; `thread_id` identifies it |
| `thread_changed` | The focused thread changed; `previous_thread_id` names the old one |
| `frame_changed` | The current frame changed (dap.up/dap.down or new stop) |
| `focus_changed` | The focused session changed; `previous_session_id` names the old one |
| `output` | Debuggee output; `text` is the content, `reason` is the category |
| `adapter_failed` | Adapter failed to start; `reason` ∈ `"early_exit"`, `"init_timeout"` (see note below) |
| `attach_failed` | Attach failed; `reason` ∈ `"attach_error_response"`, `"connection_closed_pre_init"` |

> **Note — `spawn_failed` reason:** The design reserves `"spawn_failed"` as a
> possible `adapter_failed` reason for when the adapter process cannot be
> spawned at all.  nvim-dap 0.8.0 (the pinned minimum version) does not expose
> a synchronous spawn-failure callback, so this reason is never emitted by the
> current implementation.  Spawn failures instead surface as `"init_timeout"`
> because the adapter never sends an `initialized` event.  If a future nvim-dap
> version adds a spawn-failure hook, a separate proposal should add support.

### Focus Model

The session manager designates one session as *focused* — whichever session
most recently emitted `stopped`.  Within the focused session, at most one
thread is the *focused thread*.

**Thread focus is sticky:** once a thread becomes focused it stays focused
across `continued` events and across `stopped` events on other threads.  Focus
only moves when:

- A `stopped` arrives for a non-focused thread *while* the focused thread is
  no longer stopped → focus moves to the new thread.
- The focused thread exits via `event_thread reason="exited"` → focus moves
  to the lowest-numbered remaining stopped thread, or becomes nil.
- The focused session terminates → focus moves to another live session if one
  exists.

`is_paused()` returns `true` iff the focused thread is currently stopped.
`current_thread()` returns the focused thread id even when `is_paused()` is
`false` (sticky focus across `continued`).

### Push + Pull Synchronisation

Internal state is updated **before** dispatch.  Any handler calling a pull
accessor synchronously inside its event body sees the new value:

```lua
session.subscribe("my-view", function(event)
  if event.kind == "frame_changed" then
    local frame = session.current_frame()  -- returns the NEW frame (event.frame_id)
  end
  if event.kind == "session_terminated" then
    local s = session.current_session()   -- returns nil (or next focused session)
  end
end)
```

### The `data` Field — DO NOT READ

`event.data` is an escape hatch holding the raw nvim-dap payload.  Downstream
code **MUST NOT** read it.  Any field you need must be promoted to a named
field on the payload.  A CI lint rejects reads of `event.data` outside the
session module.

## Rules Downstream Code Must Follow

1. **Never import nvim-dap directly** for session state.  Use the pull
   accessors and the event stream instead.
2. **Never read `event.data`.**  Request a new named field if you need data
   that isn't exposed yet.
3. **Unsubscribe on unmount.**  Call `session.unsubscribe(subscriber_id)` when
   a view is torn down; never rely on garbage-collection.
4. **No blocking primitives in handlers.**  Handlers run synchronously on the
   nvim-dap event thread.  See `docs/contributing.md` for the full list of
   disallowed calls.

Both rules 1 and 2 are enforced by the CI lint jobs `lint-dap-isolation` and
`lint-event-data`.

## Example: View Subscribing on Mount, Unsubscribing on Unmount

```lua
local session = require("nvim-dapper.session")

local MyView = {}

function MyView:mount()
  -- Initial render using pull accessors.
  if session.is_paused() then
    self:render_frame(session.current_frame())
  end

  -- Subscribe for future updates.
  session.subscribe("my-view", function(event)
    if event.kind == "stopped" then
      self:render_frame(session.current_frame())
    elseif event.kind == "continued" then
      self:clear()
    elseif event.kind == "frame_changed" then
      self:render_frame(session.current_frame())
    elseif event.kind == "session_terminated" then
      self:clear()
    end
  end)
end

function MyView:unmount()
  session.unsubscribe("my-view")
end
```
