## MODIFIED Requirements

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
