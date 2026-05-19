# dap-session-manager Specification

## Purpose

The session manager is the single source of truth for live DAP session
state in `nvim-dapper`. It owns all interaction with `nvim-dap`'s
listener tables and session registry, exposes a typed event stream and
synchronous pull accessors to downstream views, and enforces isolation
of UI and DAP-request orchestration from session-state tracking.
## Requirements
### Requirement: Single source of truth for live session state

The session manager SHALL be the only module in `nvim-dapper` that reads
`nvim-dap`'s listener tables, session registry, or per-session mutable
state. Downstream code MUST consume session state through the manager's
public API.

#### Scenario: Downstream view reads current frame
- **WHEN** a Phase 1 view (e.g. variables view) needs the currently focused
  stack frame
- **THEN** it calls `manager.current_frame()` and does not access
  `require("dap").session()` directly

#### Scenario: Downstream view reacts to a pause
- **WHEN** the debuggee pauses
- **THEN** any view subscribed via
  `manager.subscribe(subscriber_id, handler)` receives a `stopped`
  event without registering with `nvim-dap` directly

### Requirement: Typed event stream

The manager SHALL expose a single event stream whose payloads are tagged
unions discriminated by a `kind` field. The kind set MUST include exactly
`session_started`, `session_terminated`, `stopped`, `continued`,
`thread_changed`, `frame_changed`, `focus_changed`, `output`,
`adapter_failed`, and `attach_failed`. Every payload MUST carry a
`session_id` field.

#### Scenario: Session lifecycle events fire in order
- **WHEN** a debug session is launched, hits a breakpoint, is continued,
  and terminates
- **THEN** subscribers receive events with kinds in this order:
  `session_started`, `stopped`, `continued`, `session_terminated`

#### Scenario: Stopped event carries thread and frame
- **WHEN** the debuggee pauses on a breakpoint in thread `T` at frame `F`
- **THEN** the dispatched event has `kind = "stopped"`, `thread_id = T`,
  `frame_id = F`, and a non-nil `reason` (e.g. `"breakpoint"`)

#### Scenario: Initial pause does not emit a redundant frame_changed
- **WHEN** the debuggee pauses for the first time in a session (no prior
  `frame_changed` or `stopped` has been observed for this session)
- **THEN** the manager dispatches `stopped` (carrying the new frame id)
  and does NOT dispatch a `frame_changed` event with the same frame id
  immediately after
- **AND** subsequent `dap.up`/`dap.down` invocations against this session
  DO emit `frame_changed` events when the frame id actually changes

#### Scenario: Continued event for the focused thread is dispatched with sticky focus
- **WHEN** a `continued` event is dispatched for the focused thread of
  the focused session
- **THEN** a handler calling `is_paused()` synchronously inside the
  event receives `false`
- **AND** a handler calling `current_frame()` synchronously inside the
  event receives `nil` (the focused thread is no longer stopped, so its
  frame is not defined)
- **AND** `current_thread()` continues to return the previously
  focused thread id (focus is sticky across `continued`, per the
  thread-focus model — see "Focused thread tracking" requirement)

#### Scenario: Output event carries category
- **WHEN** the debuggee writes to stdout via the debug adapter's `output`
  event
- **THEN** the dispatched event has `kind = "output"`, `text` set to the
  payload, and `reason` set to the output category (e.g. `"stdout"`)

#### Scenario: Termination is idempotent across exited and terminated
- **WHEN** the debug adapter fires both `event_exited` and
  `event_terminated` for the same session in either order
- **THEN** the manager dispatches exactly one `session_terminated` event
  for that session
- **AND** that event's `reason` field distinguishes the cause (e.g.
  `"exited"` when an `exited` event arrived with a non-zero exit code,
  `"terminated"` when only `terminated` arrived, `"exited+terminated"`
  when both arrived)

#### Scenario: Unknown event kinds are not introduced silently
- **WHEN** a handler receives an event whose `kind` is not in the declared
  set
- **THEN** the manager treats this as a programming error, logs it via
  `vim.notify` at error level, and does not dispatch the event

### Requirement: Subscriber-keyed subscriptions with atomic teardown

The manager SHALL support `subscribe(subscriber_id, handler)` and
`unsubscribe(subscriber_id)`. A single `subscriber_id` MAY hold multiple
handlers. `unsubscribe(subscriber_id)` MUST remove every handler
registered under that key and MUST NOT affect handlers under other
keys. `subscriber_id` is an opaque caller-chosen string; it is NOT a
Neovim extmark namespace (project.md §3.5) and the manager MUST NOT
call `nvim_create_namespace` in any code path.

#### Scenario: Single-key teardown
- **WHEN** a view subscribes two handlers under
  `subscriber_id = "variables-view"` and then calls
  `unsubscribe("variables-view")`
- **THEN** neither handler is invoked on subsequent events

#### Scenario: Cross-subscriber isolation
- **WHEN** `subscriber_id = "variables-view"` is unsubscribed
- **THEN** handlers registered under any other `subscriber_id` continue
  to receive events

#### Scenario: Mount-unmount-mount cycle does not leak
- **WHEN** a view subscribes, unsubscribes, and re-subscribes under the
  same `subscriber_id` 100 times
- **THEN** the next dispatched event invokes its handler exactly once

### Requirement: Synchronous pull accessors

The manager SHALL expose synchronous accessors `current_session()`,
`current_thread()`, `current_frame()`, `is_paused()`, and `is_running()`.
Each accessor MUST return the value reflecting the most recent event
already dispatched. All accessors describe the *focused* session; the
event stream is the channel for observing non-focused sessions via the
`session_id` field on every payload.

#### Scenario: Mid-session mount sees current state
- **WHEN** a view mounts after a `stopped` event has already fired
- **THEN** `is_paused()` returns `true` and `current_frame()` returns the
  frame from the most recent `stopped` or `frame_changed` event

#### Scenario: Accessors return nil when no session is active
- **WHEN** no debug session is active
- **THEN** `current_session()`, `current_thread()`, and `current_frame()`
  return `nil`, `is_paused()` returns `false`, and `is_running()` returns
  `false`

### Requirement: Push and pull are synchronised

The manager SHALL update its internal state before dispatching any
event that mutates that state (`session_started`, `session_terminated`,
`stopped`, `continued`, `thread_changed`, `frame_changed`,
`focus_changed`), so that any handler calling a pull accessor
synchronously inside the event sees the new value.

#### Scenario: Handler reads new frame inside frame_changed
- **WHEN** a `frame_changed` event fires for frame `F2`
- **AND** the handler calls `manager.current_frame()` synchronously
- **THEN** the returned frame is `F2`, not the previous frame

#### Scenario: Handler observes terminated session
- **WHEN** a `session_terminated` event fires for the focused session
- **AND** the handler calls `manager.current_session()` synchronously
- **THEN** the returned value is `nil` (unless another session was
  already tracked, in which case `focus_changed` fires first — see
  multi-session requirement below)

### Requirement: Subscription mutation during dispatch is well-defined

The manager SHALL iterate a snapshot of the subscriber list captured
at the start of each event dispatch, so that handlers may safely call
`subscribe(...)` or `unsubscribe(...)` during their own invocation.
Handlers added during dispatch MUST NOT receive the in-flight event;
they are eligible for the next event. Handlers removed during dispatch
from a `subscriber_id` other than the currently-running one MUST be
skipped if not yet reached. Handlers removed during dispatch from the
currently-running `subscriber_id` MAY still be invoked for the
in-flight event (the snapshot pre-dates the removal) but MUST NOT be
invoked for any subsequent event.

#### Scenario: Handler subscribed during dispatch is not invoked for the in-flight event
- **WHEN** a `stopped` event is being dispatched
- **AND** a handler invoked during that dispatch calls
  `subscribe("late-joiner", new_handler)`
- **THEN** `new_handler` is NOT invoked for the in-flight `stopped`
  event
- **AND** `new_handler` IS invoked for the next event the manager
  dispatches

#### Scenario: Handler unsubscribes itself during dispatch
- **WHEN** a handler under `subscriber_id = "one-shot"` calls
  `unsubscribe("one-shot")` during its own invocation
- **THEN** dispatch of remaining handlers for the in-flight event
  continues normally
- **AND** the same handler is NOT invoked for any subsequent event

### Requirement: Per-subscriber error isolation

Handlers SHALL be invoked synchronously in registration order. If a
handler raises an error, the manager MUST catch it with `pcall`, log
the error with the owning `subscriber_id` via `vim.notify` at error
level, and continue dispatching to remaining handlers.

#### Scenario: Error in one handler does not block others
- **WHEN** handler `A` (registered first) raises an error during dispatch
- **AND** handler `B` (registered later) is also subscribed
- **THEN** handler `B` is still invoked for the same event

#### Scenario: Error includes owning subscriber_id
- **WHEN** a handler under `subscriber_id = "variables-view"` raises an
  error
- **THEN** the logged error message identifies `"variables-view"` as
  the source

### Requirement: Handlers must not block the main thread

Handlers SHALL NOT call blocking primitives that stall the editor,
since they run synchronously on the `nvim-dap` event-dispatch path. A
CI lint MUST scan the syntactic body of the function literal passed to
`manager.subscribe(...)` and reject any of: `vim.fn.system`,
`vim.fn.systemlist`, `vim.wait` with a non-zero timeout, `io.read`,
`io.popen`, or `coroutine.yield` to a non-`vim.uv`-backed scheduler.
The lint is shallow by design (it does not walk into helper functions
the handler calls) — see design D3 for the rationale and the
contributor convention that complements it.

#### Scenario: Lint rejects a blocking handler
- **WHEN** a developer subscribes a handler whose body inlines
  `vim.fn.system("...")`
- **THEN** the repository's lint step fails with a message identifying
  the call site and the disallowed call

### Requirement: Infrastructure-failure events are first-class

The manager SHALL emit `adapter_failed` when the debug adapter process
fails to start, exits before producing a usable connection, or — for a
*launch* session — closes its connection before the `initialized` event
arrives. The manager SHALL emit `attach_failed` when an `attach` request
returns an error response or — for an *attach* session — the connection
to the remote adapter closes before the `initialized` event arrives.
Each event MUST carry a human-readable `text` describing the cause and a
`reason` field naming the detection path (one of `"spawn_failed"`,
`"early_exit"`, `"init_timeout"`, `"attach_error_response"`,
`"connection_closed_pre_init"`). The reason `"connection_closed_pre_init"`
is shared across both event kinds; the event kind disambiguates whether
the session was launched or attached.

#### Scenario: Adapter binary missing
- **WHEN** a debug session is launched but the adapter binary path is
  invalid such that the spawn fails synchronously
- **THEN** an `adapter_failed` event is dispatched with `reason =
  "spawn_failed"` and a `text` identifying the missing binary
- **AND** no `session_started` event is dispatched

#### Scenario: Adapter exits before initialized
- **WHEN** the adapter binary spawns but exits non-zero before
  `event_initialized` arrives
- **THEN** an `adapter_failed` event is dispatched with `reason =
  "early_exit"` and a `text` including the exit code if available

#### Scenario: Adapter never initialises
- **WHEN** the adapter binary spawns and stays alive but does not emit
  `event_initialized` within the configured timeout
- **THEN** an `adapter_failed` event is dispatched with `reason =
  "init_timeout"`

#### Scenario: Attach to closed port
- **WHEN** an attach request targets a port that closes before
  `initialized` arrives
- **THEN** an `attach_failed` event is dispatched with `reason =
  "connection_closed_pre_init"` and a `text` describing the connection
  failure

#### Scenario: Launched adapter closes connection before initialized
- **WHEN** a launch session's adapter connection closes before
  `event_initialized` arrives (DAP `disconnect` while the entry is still
  uninitialised)
- **THEN** an `adapter_failed` event is dispatched with `reason =
  "connection_closed_pre_init"` and a `text` describing the connection
  failure
- **AND** no `attach_failed` event is dispatched (the session was
  launched, not attached)

### Requirement: Focused thread tracking within the focused session

The manager SHALL designate at most one thread of the focused session
as the *focused thread* (the conceptual subject of the current pause
for downstream views). Focus SHALL be sticky: once a thread becomes
focused it remains focused across `continued` events and across
`stopped` events on other threads, until either (a) a `stopped` event
arrives for a different thread *while* the focused thread is no longer
stopped, or (b) the focused thread itself dies via `event_thread`
with `reason = "exited"`. `current_thread()` SHALL return the focused
thread id, or nil if no thread has been focused yet or the focused
thread died with no replacement. `is_paused()` SHALL return true iff
the focused thread exists *and* is currently stopped. When refocusing
to one of multiple stopped threads (after focused-thread death), the
manager SHALL deterministically pick the lowest-numbered stopped
thread id. When both `thread_changed` and `frame_changed` are
dispatched as part of the same logical transition, `thread_changed`
MUST be dispatched first.

#### Scenario: First stopped sets focused thread without separate thread_changed
- **WHEN** the first `stopped` event for a session names thread `T`
- **THEN** the focused thread becomes `T`
- **AND** no separate `thread_changed` event is dispatched (the
  `stopped` event already carries the thread id)

#### Scenario: Stopped on the focused thread does not refocus
- **WHEN** the focused thread `T` is currently stopped and a new
  `stopped` event arrives also naming `T`
- **THEN** no `thread_changed` event is dispatched

#### Scenario: Stopped on a non-focused thread while focused thread still stopped
- **WHEN** the focused thread `T` is currently stopped and a new
  `stopped` event arrives naming a different thread `U`
- **THEN** a `stopped` event with `thread_id = U` is dispatched (so
  views can render the additional pause)
- **AND** no `thread_changed` event is dispatched
- **AND** `current_thread()` continues to return `T`

#### Scenario: Step-on-multithread does not flicker focus
- **WHEN** the focused thread `T` is stepped while another thread `V`
  remains stopped
- **THEN** the dispatched event sequence for the step is `continued`
  (`thread_id = T`) followed by `stopped` (`thread_id = T`), with no
  `thread_changed` event between them
- **AND** `current_thread()` returns `T` throughout

#### Scenario: Stopped on a non-focused thread while focused thread is no longer stopped
- **WHEN** the focused thread `T` was previously continued and a new
  `stopped` event arrives naming a different thread `U`
- **THEN** events fire in order: `stopped` (`thread_id = U`), then
  `thread_changed` (`thread_id = U`, `previous_thread_id = T`), then
  `frame_changed` (`frame_id = U`'s top frame)
- **AND** `current_thread()` returns `U` synchronously inside the
  `thread_changed` handler

#### Scenario: Focused thread death with another stopped thread
- **WHEN** an `event_thread` arrives with `reason = "exited"` naming
  the focused thread `T`, and another thread `V` of the same session
  is currently stopped
- **THEN** a `thread_changed` event is dispatched with
  `thread_id = V` and `previous_thread_id = T`
- **AND** a `frame_changed` event is dispatched with `V`'s top frame
- **AND** `current_thread()` returns `V`

#### Scenario: Focused thread death with no other stopped thread
- **WHEN** an `event_thread` arrives with `reason = "exited"` naming
  the focused thread `T`, and no other thread of the same session is
  currently stopped
- **THEN** a `thread_changed` event is dispatched with
  `thread_id = nil` and `previous_thread_id = T`
- **AND** no `frame_changed` event is dispatched
- **AND** `current_thread()` returns nil

#### Scenario: Non-focused thread death is silent
- **WHEN** an `event_thread` arrives with `reason = "exited"` naming a
  thread other than the focused thread
- **THEN** no `thread_changed` event is dispatched
- **AND** no `frame_changed` event is dispatched

#### Scenario: thread_changed precedes frame_changed when both fire
- **WHEN** any single transition causes both `thread_changed` and
  `frame_changed` to be dispatched
- **THEN** `thread_changed` is dispatched before `frame_changed`

#### Scenario: Deterministic refocus on multiple stopped candidates
- **WHEN** the focused thread `T` dies and threads `5` and `2` of the
  same session are both currently stopped
- **THEN** focus moves to thread `2` (the lowest-numbered stopped
  thread id)

#### Scenario: Manager accepts stopped for an unannounced thread
- **WHEN** a `stopped` event arrives naming a thread for which no
  `event_thread reason = "started"` was previously observed
- **THEN** the `stopped` event is dispatched normally and the thread
  is treated as live (the manager does not gate on `started` payloads)

### Requirement: Session identity and focus tracking

The manager SHALL tag every event payload and every accessor return
value that refers to a session with a `session_id`. The manager SHALL
observe all live `nvim-dap` sessions (since `nvim-dap` itself supports
parallel sessions and may spawn child sessions via `startDebugging`)
and SHALL designate exactly one as *focused*. Focus MUST follow
`nvim-dap`'s own convention: the session most recently emitting a
`stopped` event becomes focused; on focused-session termination, focus
moves to another live session if one exists.

#### Scenario: Event payload includes session_id
- **WHEN** any event is dispatched
- **THEN** its payload's `session_id` field is non-nil and identifies the
  originating session

#### Scenario: Focus shifts on stopped in another session
- **WHEN** session `A` is focused and session `B` (already running) emits
  a `stopped` event
- **THEN** the manager dispatches the `stopped` event with
  `session_id = B`
- **AND** a `focus_changed` event is dispatched with `session_id = B`
  carrying a `previous_session_id` field equal to `A`
- **AND** subsequent calls to `current_session()` return `B`

#### Scenario: Focus shifts on termination of the focused session
- **WHEN** the focused session terminates and another live session `C`
  remains
- **THEN** `session_terminated` is dispatched for the focused session
- **AND** `focus_changed` is dispatched naming `C` as the new focus
- **AND** `current_session()` returns `C`

#### Scenario: Child session via startDebugging is observed, not displaced
- **WHEN** a debug adapter spawns a child session via the
  `startDebugging` request while the parent is still active
- **THEN** the manager dispatches `session_started` for the child with
  the child's `session_id`
- **AND** no `session_terminated` is dispatched for the parent
- **AND** focus follows whichever session next emits a `stopped` event,
  per the focus rule above

### Requirement: No UI, no DAP request orchestration

This module MUST NOT create or modify buffers, windows, extmarks,
namespaces, signs, or highlights. It MUST NOT issue DAP requests
(`stackTrace`, `scopes`, `variables`, `evaluate`, etc.). It MUST NOT
pre-fetch stack, scopes, or variables on `stopped`.

#### Scenario: No buffer creation in module load or operation
- **WHEN** the session manager is loaded and a full session lifecycle runs
- **THEN** the count of buffers, windows, and `nvim_create_namespace`
  calls attributable to this module is zero

#### Scenario: Stopped does not trigger a stackTrace request
- **WHEN** a `stopped` event arrives from `nvim-dap`
- **THEN** the manager dispatches its own `stopped` event without issuing
  any DAP request to fetch the stack

### Requirement: Downstream isolation enforced by CI

A CI lint MUST reject:
- any import of `dap.listeners` from any file under `lua/nvim-dapper/`
  outside `lua/nvim-dapper/session/`;
- any access to `require("dap").session` (the function itself, or any
  field on its result) from any file under `lua/nvim-dapper/` outside
  `lua/nvim-dapper/session/`, **except** for calls of the exact shape
  `require("dap").session():request(command, args, callback)` from
  files under `lua/nvim-dapper/views/`. Views MAY use this shape to
  issue DAP requests (e.g. `scopes`, `variables`) for the data they
  render. All other field access on `require("dap").session()` from
  view files remains rejected;
- any read of the `data` field on a `dapper.SessionEvent` from any file
  under `lua/nvim-dapper/` outside `lua/nvim-dapper/session/`.

The session manager itself MUST NOT issue DAP requests — the existing
"No UI, no DAP request orchestration" requirement is unchanged. The
narrowing above grants only views the right to issue requests; it does
not introduce a request-proxy API on the manager.

#### Scenario: Downstream view importing dap.listeners fails CI
- **WHEN** a file under `lua/nvim-dapper/views/` calls
  `dap.listeners.after.event_stopped[...] = ...`
- **THEN** the CI lint step fails identifying the file and the disallowed
  access

#### Scenario: Downstream view reading event.data fails CI
- **WHEN** a file under `lua/nvim-dapper/views/` reads `event.data` from
  a session-manager event
- **THEN** the CI lint step fails identifying the file and the disallowed
  read

#### Scenario: View issuing a DAP request via session:request passes CI
- **WHEN** a file under `lua/nvim-dapper/views/variables/` calls
  `require("dap").session():request("scopes", { frameId = 1 }, cb)`
- **THEN** the CI lint step passes for that call site

#### Scenario: View accessing a non-request field on dap.session fails CI
- **WHEN** a file under `lua/nvim-dapper/views/variables/` reads
  `require("dap").session().capabilities` or any field other than
  invoking `:request(...)`
- **THEN** the CI lint step fails identifying the file and the disallowed
  access

#### Scenario: Non-view downstream module attempting dap.session:request fails CI
- **WHEN** a file under `lua/nvim-dapper/panel/` calls
  `require("dap").session():request(...)`
- **THEN** the CI lint step fails identifying the file and the disallowed
  access (the narrow allowance is scoped to `lua/nvim-dapper/views/`
  only)

