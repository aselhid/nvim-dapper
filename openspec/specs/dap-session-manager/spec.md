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
`adapter_failed`, `attach_failed`, and `breakpoint`. Every payload MUST
carry a `session_id` field.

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

#### Scenario: Breakpoint event signals a re-pull
- **WHEN** any of the following occurs:
  (a) the adapter fires an `event_breakpoint` event (focused
      session is always non-nil in this case);
  (b) the manager observes a successful response to a
      `setBreakpoints`, `setFunctionBreakpoints`, or
      `setExceptionBreakpoints` request issued against the focused
      session;
  (c) the manager seeds its initial breakpoint state at
      `session_started` time (per the new "Breakpoint state tracking
      and accessors" requirement);
  (d) the user toggles a breakpoint via `nvim-dap`'s source-buffer
      keymap with NO active session (the manager observes the
      mutation by re-reading `require("dap.breakpoints").get()`
      after `dap.toggle_breakpoint` returns — see "Breakpoint state
      tracking and accessors")
- **THEN** the manager dispatches exactly one event with
  `kind = "breakpoint"` and a `session_id` field set to: the
  focused session's id for cases (a)/(b)/(c); the sentinel value
  `vim.NIL` for case (d) when no session is focused
- **AND** the event payload carries no diff data — consumers re-pull
  via `current_breakpoints()` / `current_function_breakpoints()` /
  `current_exception_filters()`
- **AND** consumers MUST treat `session_id == vim.NIL` as "no
  active session" rather than as a missing field (preserving the
  "Every payload MUST carry a `session_id` field" invariant)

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

Handlers SHALL be invoked synchronously. Multiple handlers registered under
the same `subscriber_id` SHALL be invoked in their registration order. The
relative order between different `subscriber_id` keys is not part of the
public contract, and consumers MUST NOT rely on cross-subscriber ordering.

If a handler raises an error, the manager MUST catch it with `pcall`, log
the error with the owning `subscriber_id` via `vim.notify` at error level,
and continue dispatching to remaining handlers that are still eligible for
the in-flight event.

#### Scenario: Error in one handler does not block others

- **WHEN** handler `A` raises an error during dispatch
- **AND** handler `B` is also subscribed and still eligible for the
  in-flight event
- **THEN** handler `B` is still invoked for the same event

#### Scenario: Error includes owning subscriber_id

- **WHEN** a handler under `subscriber_id = "variables-view"` raises an
  error
- **THEN** the logged error message identifies `"variables-view"` as
  the source

#### Scenario: Same-subscriber handlers are invoked FIFO

- **WHEN** two handlers are registered under the same
  `subscriber_id = "stack-view"`
- **THEN** those handlers are invoked in the order they were registered
  for each event they both receive

#### Scenario: Cross-subscriber ordering is unspecified

- **WHEN** handlers are registered under different subscriber ids
  `"variables-view"` and `"stack-view"`
- **THEN** neither handler may rely on running before or after the other
  subscriber id
- **AND** correctness MUST come from pull-accessor state already being
  updated before dispatch, not from subscriber ordering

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
arrives. The manager SHALL emit `attach_failed` when — for an *attach* session —
the connection to the remote adapter closes before the `initialized`
event arrives. Each event MUST carry a human-readable `text` describing
the cause and a `reason` field naming the detection path (one of
`"spawn_failed"`, `"early_exit"`, `"init_timeout"`,
`"connection_closed_pre_init"`). The reason `"connection_closed_pre_init"`
is shared across both event kinds; the event kind disambiguates whether
the session was launched or attached.

Adapter-reported errors on the `attach` request itself MUST NOT dispatch
`attach_failed`; they surface through the request-response listener
WARN-and-early-return policy (see the "Request-response listeners use
the `(session, err, body, request_args)` shape" requirement). Cleanup
of a never-initialised attach session falls to the init-timeout path
above.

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
the focused thread exists *and* is currently stopped.

For every stopped thread, the manager SHALL track that thread's latest
observed stopped frame independently from the currently focused frame. When
focus moves to a different stopped thread, `current_frame()` and any emitted
`frame_changed` event MUST use the new focused thread's stored frame, not a
stale frame from the previously focused thread.

When refocusing to one of multiple stopped threads (after focused-thread
death), the manager SHALL deterministically pick the lowest-numbered stopped
thread id. When both `thread_changed` and `frame_changed` are dispatched as
part of the same logical transition, `thread_changed` MUST be dispatched
first.

#### Scenario: First stopped sets focused thread without separate thread_changed

- **WHEN** the first `stopped` event for a session names thread `T`
- **THEN** the focused thread becomes `T`
- **AND** no separate `thread_changed` event is dispatched (the
  `stopped` event already carries the thread id)

#### Scenario: Stopped on the focused thread does not refocus

- **WHEN** the focused thread `T` is currently stopped and a new
  `stopped` event arrives also naming `T`
- **THEN** no `thread_changed` event is dispatched
- **AND** the stored frame for thread `T` is updated to the event's frame

#### Scenario: Stopped on a non-focused thread while focused thread still stopped

- **WHEN** the focused thread `T` is currently stopped and a new
  `stopped` event arrives naming a different thread `U`
- **THEN** a `stopped` event with `thread_id = U` is dispatched (so
  views can render the additional pause)
- **AND** no `thread_changed` event is dispatched
- **AND** `current_thread()` continues to return `T`
- **AND** the manager stores `U`'s stopped frame for possible later refocus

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
- **AND** `current_frame()` returns `U`'s frame synchronously inside the
  `frame_changed` handler

#### Scenario: Focused thread death with another stopped thread

- **WHEN** an `event_thread` arrives with `reason = "exited"` naming
  the focused thread `T`, and another thread `V` of the same session
  is currently stopped at frame `FV`
- **THEN** a `thread_changed` event is dispatched with
  `thread_id = V` and `previous_thread_id = T`
- **AND** a `frame_changed` event is dispatched with `frame_id = FV`
- **AND** `current_thread()` returns `V`
- **AND** `current_frame()` returns `FV`

#### Scenario: Focused thread death with no other stopped thread

- **WHEN** an `event_thread` arrives with `reason = "exited"` naming
  the focused thread `T`, and no other thread of the same session is
  currently stopped
- **THEN** a `thread_changed` event is dispatched with
  `thread_id = nil` and `previous_thread_id = T`
- **AND** no `frame_changed` event is dispatched
- **AND** `current_thread()` returns nil
- **AND** `current_frame()` returns nil

#### Scenario: Non-focused thread death is silent

- **WHEN** an `event_thread` arrives with `reason = "exited"` naming a
  thread other than the focused thread
- **THEN** no `thread_changed` event is dispatched
- **AND** no `frame_changed` event is dispatched
- **AND** that thread is removed from the stopped-thread candidate set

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

For events whose payload conceptually has no originating session — at
present only `breakpoint` events dispatched while no session is
focused (per the "Breakpoint event signals a re-pull" scenario in
this requirement set) — the manager SHALL set `session_id` to the
sentinel value `vim.NIL` rather than `nil`. Consumers MUST treat
`vim.NIL` as "no active session" rather than as a missing field, so
the "Every payload MUST carry a `session_id` field" invariant of the
typed event stream is preserved at the language level (the field is
always present; only its value is the sentinel). All other event
kinds (`session_started`, `session_terminated`, `stopped`,
`continued`, `thread_changed`, `frame_changed`, `focus_changed`,
`output`, `adapter_failed`, `attach_failed`) MUST carry a non-nil,
non-`vim.NIL` `session_id` identifying the originating session.

#### Scenario: Event payload includes session_id
- **WHEN** any event is dispatched whose kind is one of
  `session_started`, `session_terminated`, `stopped`, `continued`,
  `thread_changed`, `frame_changed`, `focus_changed`, `output`,
  `adapter_failed`, or `attach_failed`
- **THEN** its payload's `session_id` field is non-nil, is not
  `vim.NIL`, and identifies the originating session

#### Scenario: Breakpoint event with no focused session uses vim.NIL
- **WHEN** a `breakpoint` event is dispatched while no session is
  focused (e.g. the user toggled a breakpoint via `nvim-dap`'s
  source-buffer keymap with no active session)
- **THEN** its payload's `session_id` field is present (the typed
  event stream invariant is preserved)
- **AND** its value is exactly `vim.NIL` (not `nil`, not an empty
  string, not zero)
- **AND** consumers reading the field observe a value distinguishable
  from "field absent"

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

Adapter errors observed via request-response listeners do not change
this: the manager's only response to a non-nil `err` is the
`vim.notify(WARN)` mandated by the
"Request-response listeners use the `(session, err, body, request_args)`
shape" requirement — it never retries, escalates, or issues a follow-up
DAP request.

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

### Requirement: Breakpoint state tracking and accessors

The session manager SHALL track the current breakpoint state for the
focused session and expose three synchronous pull accessors:

- `current_breakpoints()` — array of source-breakpoint records of the
  shape `{ id, source_path, line, column?, condition?, hit_condition?,
  log_message?, enabled, verified, message? }`.
- `current_function_breakpoints()` — array of function-breakpoint
  records of the shape `{ id, name, condition?, hit_condition?,
  enabled, verified, message? }`.
- `current_exception_filters()` — array of exception-filter records
  of the shape `{ filter_id, label, enabled, supports_condition,
  condition? }`.

The manager updates this state by:

1. **Observing the adapter:** registering a `dap.listeners`
   subscription for `event_breakpoint` and for the responses of
   `setBreakpoints`, `setFunctionBreakpoints`, and
   `setExceptionBreakpoints`. The manager's existing
   `LISTENER_KEY` (currently `"nvim-dapper-session-manager"`,
   used for the manager's existing `after.stackTrace` listener)
   is reused for these new listeners; the manager keeps a single
   listener-key namespace and adds entries to it.
2. **Bootstrapping at session_started AND outside any session:**
   the manager seeds initial state from `require("dap.breakpoints").get()`
   (the canonical `nvim-dap` accessor returning the global
   breakpoint table keyed by buffer number). The manager re-reads
   this table whenever it needs to re-sync (at `session_started`,
   at `session_terminated`, and when the panel mounts the
   breakpoints view with no active session). There is no fallback
   to "wait for the first event_breakpoint" — `dap.breakpoints` is
   always synchronously readable. Function breakpoints come from
   `require("dap.breakpoints").to_qf_list_function_breakpoints()`
   or the equivalent accessor; exception filters are tracked via
   the adapter's `capabilities.exceptionBreakpointFilters` plus the
   current enabled set (which the manager maintains as it observes
   `setExceptionBreakpoints` responses, since `nvim-dap` does not
   expose a synchronous getter for this).

The manager MUST update breakpoint state before dispatching the
`breakpoint` event so a handler calling the accessors
synchronously inside the event sees the new state (per the
existing "Push and pull are synchronised" requirement).

The "No UI, no DAP request orchestration" requirement is
preserved: the manager only OBSERVES `dap.listeners` and does NOT
issue any `setBreakpoints`/`setFunctionBreakpoints`/
`setExceptionBreakpoints` request itself, including when exception
filter state changes are initiated by the breakpoints view.

#### Scenario: event_breakpoint dispatches a breakpoint event with updated state
- **WHEN** the adapter fires an `event_breakpoint` carrying a
  changed breakpoint id `7` with `verified = true`
- **THEN** the manager updates its breakpoint state for id 7
- **AND** dispatches exactly one event with
  `kind = "breakpoint"` and the focused session's `session_id`
- **AND** a handler calling `current_breakpoints()` synchronously
  inside the event observes id 7 with `verified = true`

#### Scenario: setBreakpoints response dispatches a breakpoint event
- **WHEN** the manager observes a successful response to a
  `setBreakpoints` request for source path `a.ts`
- **THEN** the manager replaces its tracked source breakpoints
  for `a.ts` with the response's payload
- **AND** dispatches exactly one event with
  `kind = "breakpoint"` and the focused session's `session_id`

#### Scenario: setExceptionBreakpoints response updates exception filters
- **WHEN** the manager observes a successful response to a
  `setExceptionBreakpoints` request whose arguments enable the
  `"uncaught"` exception filter
- **THEN** `current_exception_filters()` reports the `"uncaught"` filter with
  `enabled = true`
- **AND** the manager dispatches exactly one event with
  `kind = "breakpoint"` and the focused session's `session_id`

#### Scenario: Accessors return empty arrays before bootstrap completes
- **WHEN** `session_started` has fired but no breakpoint
  observation has yet reached the manager (no synchronous getter
  available and no `event_breakpoint` arrived yet)
- **THEN** all three accessors return empty arrays
- **AND** no error is raised

#### Scenario: Manager issues no DAP request for breakpoint tracking
- **WHEN** an `event_breakpoint` arrives or a
  `setBreakpoints`/`setFunctionBreakpoints`/`setExceptionBreakpoints`
  response is observed
- **THEN** the manager issues no DAP request of its own
- **AND** no buffer is created
- **AND** `nvim_create_namespace` is not called

#### Scenario: Terminated leaves accessors with whatever nvim-dap holds globally
- **WHEN** `session_terminated` fires
- **THEN** the manager re-syncs its accessors by re-reading
  `require("dap.breakpoints").get()` (which may still hold
  user-armed breakpoints across the session boundary)
- **AND** dispatches a `breakpoint` event reflecting the post-
  termination state
- **AND** the `breakpoint` event's `session_id` is set to
  `vim.NIL` (the just-terminated session is no longer focused)

### Requirement: UI-level focus_frame mutator

The session manager SHALL expose a `focus_frame(frame_id)` function
that mutates the manager's focused-frame state and dispatches a
`frame_changed` event carrying the new `frame_id`. The function MUST
NOT issue any DAP request — frame focus is a UI-level concept the
manager already tracks via `current_frame()`; the mutator only makes
that state writeable by callers (currently the stack view) that
need to drive other views' frame-scoped fetches via the existing
event stream.

The function MUST:

1. Validate that `frame_id` is one of the frame ids the manager has
   most recently observed for the focused thread via its internal
   `after.stackTrace` listener (per the "Internal observation of
   stackTrace responses" requirement below). If `frame_id` is
   unknown to the manager, the call MUST raise a clear error and
   MUST NOT mutate state or dispatch any event.
2. Be a no-op (return without raising, without dispatching) if the
   `frame_id` is already the focused frame.
3. Update the focused-frame state BEFORE dispatching the event,
   per the existing "Push and pull are synchronised" requirement,
   so that handlers calling `current_frame()` synchronously inside
   the event see the new value.
4. Dispatch exactly one `frame_changed` event whose `session_id`
   matches `current_session()`, `thread_id` matches
   `current_thread()`, and `frame_id` is the supplied value.

`focus_frame` is the sole new write surface on the manager
introduced by this capability. The manager does NOT expose any
caller-side helper to push observed frame ids; the known-frame set
is populated exclusively by the manager's own observation of
`after.stackTrace` responses. This preserves the manager's existing
role as the single source of truth for live session state — views
read, dispatch a write via `focus_frame`, and never inject
observation data.

The "No UI, no DAP request orchestration" requirement is preserved:
`focus_frame` does not issue any DAP request, does not create
buffers or windows, and does not call `nvim_create_namespace`.

#### Scenario: focus_frame mutates state and dispatches frame_changed
- **WHEN** the focused thread T's most recently observed
  `stackTrace` response (via the manager's internal listener)
  contained frames {1, 2, 3}, the focused frame is currently 1, and
  a caller invokes `session.focus_frame(2)`
- **THEN** the manager updates its focused-frame state to 2
- **AND** dispatches exactly one `frame_changed` event with
  `frame_id = 2`, the same `session_id` and `thread_id` as before
- **AND** a handler calling `current_frame()` synchronously inside
  the event receives 2

#### Scenario: focus_frame with unknown frame id raises
- **WHEN** the manager's internal known-frame set for the focused
  thread is `{1, 2, 3}` and a caller invokes
  `session.focus_frame(99)`
- **THEN** the call raises a clear error identifying that 99 is
  not a known frame id for the focused thread
- **AND** no event is dispatched
- **AND** `current_frame()` is unchanged

#### Scenario: focus_frame on the already-focused frame is a no-op
- **WHEN** the focused frame is 2 and a caller invokes
  `session.focus_frame(2)`
- **THEN** no event is dispatched
- **AND** `current_frame()` returns 2

#### Scenario: focus_frame with nil raises
- **WHEN** a caller invokes `session.focus_frame(nil)`
- **THEN** the call raises a clear error identifying the missing
  argument
- **AND** no event is dispatched
- **AND** `current_frame()` is unchanged

#### Scenario: focus_frame does not issue DAP requests
- **WHEN** `session.focus_frame(2)` is invoked
- **THEN** no DAP request is observed (e.g. via the test stub's
  request counter)
- **AND** no buffer is created
- **AND** `nvim_create_namespace` is not called

### Requirement: Internal observation of stackTrace responses

The session manager SHALL register a listener under its existing
`LISTENER_KEY` (currently `"nvim-dapper-session-manager"`) for the
`after.stackTrace` callback path on `dap.listeners`. The manager
keeps a single listener-key namespace and adds entries to it; no
second listener key is introduced. The listener:

1. MUST project every successful `stackTrace` response into a
   per-session, per-thread "known-frame set" indexed by both the
   originating `session_id` and the response's `threadId` request
   argument. Frame ids observed for one session MUST NOT validate
   `focus_frame()` calls in another session, even when thread ids
   overlap.
2. MUST NOT dispatch any event (the response is observation data,
   not a state transition). The known-frame set is consumed
   exclusively by `focus_frame`'s validation step; it is not
   exposed via any pull accessor and is not part of any view's
   data path.
3. MUST NOT issue any DAP request, create any buffer, or call
   `nvim_create_namespace`. The manager remains a pure
   observe-and-dispatch module.
4. MUST clear the known-frame set for a thread when the manager
   dispatches `thread_changed` away from that thread within that
   session, so a stale set from a no-longer-focused thread cannot
   satisfy a `focus_frame` validation against the wrong thread.
5. MUST clear all known-frame sets for a session when that session
   terminates, without clearing known-frame sets for other live
   sessions.

The "No UI, no DAP request orchestration" requirement is preserved:
the listener observes -- it never issues a request, even
transitively. This mirrors the pattern already used by the manager
for `after.set*Breakpoints` observation.

#### Scenario: stackTrace response populates the known-frame set for its session and thread

- **WHEN** session `S1` receives a successful
  `stackTrace` response for `{ threadId = T, startFrame = 0, levels = 20 }`
  with frames whose `id` fields are `{101, 102, 103}`
- **THEN** the manager's internal known-frame set for `(S1, T)`
  contains `{101, 102, 103}` after the response is observed
- **AND** no event is dispatched by the listener itself
- **AND** `focus_frame(101)`, `focus_frame(102)`, and
  `focus_frame(103)` validate successfully only while session `S1`
  and thread `T` are focused

#### Scenario: Overlapping thread ids in different sessions do not share known frames

- **GIVEN** session `S1` and session `S2` both have a focused thread
  whose DAP `threadId` is `1`
- **AND** session `S1` has observed frame ids `{101, 102}`
- **AND** session `S2` has not observed those frame ids
- **WHEN** session `S2` is focused and a caller invokes `focus_frame(101)`
- **THEN** the call raises a clear unknown-frame error
- **AND** no `frame_changed` event is dispatched for session `S2`

#### Scenario: Paged stackTrace response accumulates within one session and thread

- **WHEN** the most recent page-zero `stackTrace` response for `(S, T)`
  contained frames `{101, 102, 103}` and a subsequent paged response
  for `(S, T)` with `startFrame = 3` returns frames `{104, 105}`
- **THEN** the manager's known-frame set for `(S, T)` contains all
  currently-rendered frame ids observed in that contiguous request sequence
- **AND** the set does not include stale ids from a previous stopped cycle

#### Scenario: thread_changed clears only the previous thread in the same session

- **WHEN** the manager dispatches `thread_changed` for session `S` such
  that thread `T` is no longer the focused thread
- **THEN** the manager's known-frame set for `(S, T)` is cleared
- **AND** known-frame sets for other sessions are unchanged
- **AND** a subsequent `focus_frame(F)` where `F` was previously valid
  only for `(S, T)` raises a clear error

#### Scenario: session_terminated clears only that session's known-frame sets

- **WHEN** focused session `S1` terminates while session `S2` remains live
- **THEN** every known-frame set for `S1` is cleared
- **AND** known-frame sets for `S2` remain available for validation when
  `S2` is focused

#### Scenario: Internal listener issues no DAP request or namespace work

- **WHEN** the listener fires for any number of `stackTrace` responses
- **THEN** the manager issues no DAP request of its own
- **AND** creates no buffer
- **AND** does not call `nvim_create_namespace`

#### Scenario: Listener registered under the existing LISTENER_KEY

- **WHEN** static import audit runs against
  `lua/nvim-dapper/session/`
- **THEN** the `after.stackTrace` listener is registered under the
  string key `"nvim-dapper-session-manager"` (the manager's
  existing key)
- **AND** no second listener-key namespace is introduced

### Requirement: Request-response listeners use the `(session, err, body, request_args)` shape

`dap.listeners.after.<request>` SHALL be treated as invoked by
nvim-dap with the signature
`function(session, err, body, request_args)` for every command
listener. This is distinct from event listeners
(`after.event_*`), which use `function(session, body)`. The session
manager MUST install request-response listeners with the four-positional
signature, and MUST early-return on non-nil `err` with a
`vim.notify(level = WARN)` carrying:

1. the originating request command name,
2. `err.message` if present, otherwise `tostring(err)`.

A non-nil `err` MUST NOT result in mutation of `bp_by_path`, `fn_bps`,
`exception_filters`, `current_frame`, `current_thread`, `focused_session`,
or any subscriber dispatch. The diagnostic is informational only; retry
policy is the caller's responsibility. The `after.disconnect` listener
is the lone exception: the remote session is gone whether or not the
disconnect ack succeeded, so the listener MAY still route removal
through the normal termination pipeline after emitting the WARN.

This requirement is cross-referenced from
"No UI, no DAP request orchestration" — the WARN-and-early-return
policy is the manager's only response to adapter errors on
request-response listeners, and it does not initiate any DAP request
in response.

#### Scenario: stackTrace request with adapter error

- **GIVEN** a paused session and a focused thread
- **WHEN** the after.stackTrace listener receives `err = { message = "no such frame" }`
- **THEN** the manager emits one `vim.notify` at level WARN containing
  the string `"stackTrace"` and the substring `"no such frame"`
- **AND** `current_frame()` is unchanged
- **AND** no `frame_changed` event is dispatched

#### Scenario: setBreakpoints request with adapter error

- **GIVEN** an armed source path `/tmp/a.ts` with one tracked breakpoint
- **WHEN** the after.setBreakpoints listener receives `err = { message = "invalid line" }`
- **THEN** the manager emits one WARN notify naming `"setBreakpoints"`
  and the substring `"invalid line"`
- **AND** `current_breakpoints()` returns the previously-tracked list
  unchanged
- **AND** no `breakpoint` event is dispatched

#### Scenario: event listeners are unaffected

- **GIVEN** the session manager has been initialized
- **WHEN** `dap.listeners.after.event_stopped` is invoked with
  `(session, body)`
- **THEN** the listener accepts both positionals and dispatches the
  `stopped` event as before; no `err` parameter is read or expected
  for event listeners.

### Requirement: Focused debug status snapshot

The session manager SHALL expose `current_status()` on
`require("nvim-dapper.session")`. The accessor SHALL return a fresh table that
summarizes the user-visible debug status for UI display without requiring
callers to inspect `nvim-dap`, `dap.session()`, `dap.listeners`, or raw
`dapper.SessionEvent.data`.

The returned table SHALL contain at least:

- `state`: one of `"idle"`, `"running"`, `"paused"`, or `"stopped"`;
- `label`: one of `"IDLE"`, `"RUNNING"`, `"PAUSED"`, or `"STOPPED"`;
- optional `profile`, `request`, `target`, `connection`, `pid`, `location`,
  and `reason` fields when known.

`IDLE` SHALL mean there is no active session and no remembered terminated
session. `STOPPED` SHALL mean the user-facing root/top-level debug session
terminated or failed and the manager is retaining its last display metadata
until a new user-facing session starts or the manager is reset.

The manager SHALL derive `profile`, target, process, and connection metadata
from launch/attach request args observed by its existing start listeners,
including request-envelope shapes that carry the debug configuration under
`arguments` or `configuration`. When the focused operational DAP session is a
child target session, `current_status()` MUST prefer display metadata from the
nearest root/top-level session in the same hierarchy. The focused child target
MAY still contribute live state, paused location, and stop reason, but internal
target metadata such as `about:blank` MUST NOT replace the root debug profile
while root display metadata is available.

The manager SHALL derive paused `location` from observed frame state when a
focused frame exposes source path/name and line, formatting it as a compact
string such as `@ auth.js:18`. The manager MUST NOT issue a DAP request solely
to populate or improve the status snapshot.

#### Scenario: Idle status before any session

- **WHEN** no debug session has started
- **THEN** `session.current_status()` returns a table with
  `state = "idle"` and `label = "IDLE"`
- **AND** `profile`, `target`, `connection`, `pid`, and `location` are absent

#### Scenario: Launch captures profile and target

- **WHEN** a launch session starts with request args containing
  `name = "Debug API"` and `program = "/repo/server.js"`
- **AND** the session initializes
- **THEN** `session.current_status()` returns `state = "running"`
- **AND** the returned status has `profile = "Debug API"`
- **AND** the returned status has a target derived from
  `/repo/server.js`

#### Scenario: Attach captures connection and process hints

- **WHEN** an attach session starts with request args containing
  `name = "Remote-Docker"`, `host = "192.168.1.50"`, `port = 9229`,
  and `processId = 12345`
- **AND** the session initializes
- **THEN** `session.current_status()` returns `state = "running"`
- **AND** the returned status has `profile = "Remote-Docker"`
- **AND** the returned status has `connection` derived from
  `192.168.1.50:9229`
- **AND** the returned status has `pid` derived from `12345`

#### Scenario: Child target running uses root display profile

- **GIVEN** a root session starts with `profile = "Chrome Debug"` and
  `target = "http://localhost:3000"`
- **AND** a child target session in the same hierarchy starts with
  `profile = "about:blank"` and `target = "about:blank"`
- **AND** the child target becomes the focused operational session after a
  `stopped` event
- **WHEN** that child target continues and remains the focused operational
  session
- **THEN** `session.current_status()` returns `state = "running"`
- **AND** the returned status has `profile = "Chrome Debug"`
- **AND** the returned status does not expose `about:blank` as the profile
  while the root profile is known

#### Scenario: Child target paused uses root display profile with child location

- **GIVEN** a root session starts with `profile = "Chrome Debug"`
- **AND** a child target session in the same hierarchy starts with
  `profile = "about:blank"`
- **WHEN** the child target stops at a current frame whose source path is
  `/repo/src/app.js` and line is `18`
- **THEN** `session.current_status()` returns `state = "paused"`
- **AND** the returned status has `profile = "Chrome Debug"`
- **AND** the returned status has `location = "@ app.js:18"`

#### Scenario: Root termination is not hidden by a lingering child target

- **GIVEN** a root session starts with `profile = "Chrome Debug"`
- **AND** a child target session in the same hierarchy is still tracked as live
- **WHEN** the root session terminates and no other top-level user session
  remains live
- **THEN** `session.current_status()` returns `state = "stopped"`
- **AND** the returned status has `label = "STOPPED"`
- **AND** the returned status has `profile = "Chrome Debug"`
- **AND** the returned status does not report the lingering child target as
  `state = "running"`

#### Scenario: Stopped status includes paused location

- **WHEN** the focused session stops at a current frame whose source path is
  `/repo/src/auth.js` and line is `18`
- **THEN** `session.current_status()` returns `state = "paused"`
- **AND** the returned status has `label = "PAUSED"`
- **AND** the returned status has `location = "@ auth.js:18"`

#### Scenario: Continued status clears paused location and stop reason

- **WHEN** the focused session is paused with `location = "@ auth.js:18"` and
  `reason = "breakpoint"`
- **AND** the focused thread continues
- **THEN** `session.current_status()` returns `state = "running"`
- **AND** the returned status no longer has `location`
- **AND** the returned status no longer has `reason = "breakpoint"`

#### Scenario: Terminated session retains last display metadata

- **WHEN** a focused root/top-level session with `profile = "Remote-Docker"`
  terminates
- **THEN** `session.current_status()` returns `state = "stopped"`
- **AND** the returned status has `label = "STOPPED"`
- **AND** the returned status retains `profile = "Remote-Docker"`

#### Scenario: Terminate request response reports stopped status

- **WHEN** a focused root/top-level session with `profile = "Debug API"`
  is closed by the successful `terminate` request-response path used by
  `dap.terminate()`
- **AND** no adapter `event_terminated` follows
- **THEN** `session.current_status()` returns `state = "stopped"`
- **AND** the returned status has `label = "STOPPED"`
- **AND** the returned status retains `profile = "Debug API"`
- **AND** subscribed statusline consumers can refresh from running to stopped
  without waiting for a termination-dedupe timer

#### Scenario: Raw session close reports stopped status after fallback window

- **WHEN** a focused root/top-level session with `profile = "Debug API"`
  is closed by nvim-dap without a corresponding adapter termination event or
  successful request-response listener
- **THEN** `session.current_status()` returns `state = "stopped"` after the
  termination-dedupe window
- **AND** the returned status has `label = "STOPPED"`
- **AND** the returned status retains `profile = "Debug API"`
- **AND** subscribed statusline consumers can refresh from running to stopped

#### Scenario: New session replaces stopped status

- **WHEN** `session.current_status()` returns stopped metadata for a previous
  session
- **AND** a new root/top-level session starts and initializes
- **THEN** `session.current_status()` returns the new session's running
  metadata
- **AND** stale profile, target, connection, pid, location, and reason values
  from the previous session are not retained unless present on the new session

#### Scenario: Returned status is immutable by convention

- **WHEN** a caller mutates the table returned by `session.current_status()`
- **THEN** a subsequent `session.current_status()` call returns the manager's
  actual status, not the caller-mutated table

#### Scenario: Status snapshot does not issue DAP requests

- **WHEN** a stopped event arrives without source or line information on the
  observed current frame
- **THEN** the manager still dispatches the stopped event normally
- **AND** `session.current_status()` returns `state = "paused"` without a
  `location`
- **AND** the manager does not issue a DAP request to fetch stack data for the
  status snapshot

### Requirement: Accessor snapshots do not expose mutable manager records

The session manager SHALL return fresh tables from every public snapshot
accessor. For accessors that return arrays of records, each returned record
MUST also be a fresh table owned by the caller. Mutating a returned snapshot
MUST NOT mutate manager-owned state or affect subsequent accessor calls.

This requirement applies to `current_status()`, `current_breakpoints()`,
`current_function_breakpoints()`, and `current_exception_filters()`.

#### Scenario: Source breakpoint record mutation does not affect manager state

- **GIVEN** `current_breakpoints()` returns a source breakpoint with
  `source_path = "/tmp/a.ts"` and `line = 10`
- **WHEN** a caller mutates that returned record's `line` to `99`
- **THEN** a subsequent `current_breakpoints()` call still returns the
  manager's actual breakpoint with `line = 10`

#### Scenario: Function breakpoint record mutation does not affect manager state

- **GIVEN** `current_function_breakpoints()` returns a function breakpoint
  with `name = "main"`
- **WHEN** a caller mutates that returned record's `name` to `"changed"`
- **THEN** a subsequent `current_function_breakpoints()` call still returns
  the manager's actual function breakpoint with `name = "main"`

#### Scenario: Exception filter record mutation does not affect manager state

- **GIVEN** `current_exception_filters()` returns an exception filter with
  `filter_id = "uncaught"` and `enabled = true`
- **WHEN** a caller mutates that returned record's `enabled` to `false`
- **THEN** a subsequent `current_exception_filters()` call still returns
  the manager's actual filter with `enabled = true`

### Requirement: Optional DAP event fields are handled defensively

The session manager SHALL normalize optional DAP event fields at the listener
boundary before mutating state. A `continued` event whose
`allThreadsContinued` field is absent MUST be treated the same as
`allThreadsContinued = true`, because the DAP default is "all threads
continued." Only an explicit `allThreadsContinued = false` means the named
thread alone continued.

A `stopped` event whose `threadId` field is absent MUST NOT raise an error.
The manager SHALL dispatch a `stopped` event carrying `thread_id = nil` and
the observed reason, but MUST NOT invent a focused thread or focused frame
without a concrete thread id.

#### Scenario: Continued without allThreadsContinued clears all stopped threads

- **GIVEN** threads `1` and `2` of session `S` are both stopped and thread `1`
  is focused
- **WHEN** the adapter emits `continued` for session `S` with a `threadId`
  but without an `allThreadsContinued` field
- **THEN** the manager treats the event as all-threads-continued
- **AND** `is_paused()` returns `false`
- **AND** `current_frame()` returns `nil`
- **AND** the dispatched `continued` event uses `thread_id = nil`

#### Scenario: Continued with explicit false clears only the named thread

- **GIVEN** threads `1` and `2` of session `S` are both stopped and thread `1`
  is focused
- **WHEN** the adapter emits `continued` with `threadId = 1` and
  `allThreadsContinued = false`
- **THEN** only thread `1` is marked continued
- **AND** thread `2` remains a stopped candidate for later refocus
- **AND** the dispatched `continued` event uses `thread_id = 1`

#### Scenario: Stopped without threadId does not crash

- **GIVEN** session `S` is initialized
- **WHEN** the adapter emits `stopped` with `reason = "pause"` and no
  `threadId`
- **THEN** the manager dispatches a `stopped` event for session `S` with
  `thread_id = nil` and `reason = "pause"`
- **AND** no error is raised from indexing internal stopped-thread tables
- **AND** `current_thread()` and `current_frame()` remain unchanged unless a
  prior concrete focused thread/frame already existed

### Requirement: Public event annotations match runtime event kinds

The LuaCATS type annotations for `dapper.SessionEventKind` SHALL include every
event kind accepted by the runtime event constructor and dispatcher. Runtime
event kinds and public annotations MUST NOT drift.

#### Scenario: Breakpoint event kind is typed

- **WHEN** static analysis reads the public `dapper.SessionEventKind`
  annotation
- **THEN** `"breakpoint"` is included in the annotated kind set
- **AND** the annotated kind set matches the runtime kind set used by
  `nvim-dapper.session.events`

