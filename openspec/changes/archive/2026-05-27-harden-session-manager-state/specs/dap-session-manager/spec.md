## ADDED Requirements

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

## MODIFIED Requirements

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
