## MODIFIED Requirements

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

## ADDED Requirements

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
`setExceptionBreakpoints` request itself.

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
