## ADDED Requirements

### Requirement: Exception filter mutations are session-local

The breakpoints view SHALL apply exception-filter `toggle-enabled` and
`edit-condition` actions only to the active debug session hierarchy. The view
MUST use `nvim-dap` session exception-breakpoint helpers for this mutation and
MUST NOT write to `dap.defaults`, adapter defaults, Dapper configuration, or
any persistent store. If the active session has child target sessions, the view
SHALL apply the same enabled-filter set to every exception-capable session in
that active root/child hierarchy.

The view SHALL keep rendering exception filters from
`session.current_exception_filters()` and SHALL treat the session manager's
observed `breakpoint` event as the source of truth for whether the adapter
accepted the new exception-filter state.

#### Scenario: Enabling uncaught exceptions is session-local
- **WHEN** the user invokes `toggle-enabled` on the exception-filter row whose
  `filter_id` is `"uncaught"`
- **THEN** the view calls the active session's exception-breakpoint helper with
  `"uncaught"` included in the enabled filters
- **AND** the view does not mutate `require("dap").defaults`
- **AND** the view does not write any Dapper configuration or persistence file

#### Scenario: Enabling exceptions arms pwa-chrome child targets
- **GIVEN** the active `nvim-dap` session is a `pwa-chrome` root session
- **AND** the root session has a child target session that supports exception
  breakpoints
- **WHEN** the user invokes `toggle-enabled` on the exception-filter row whose
  `filter_id` is `"all"`
- **THEN** the view calls the root session's exception-breakpoint helper
- **AND** the view calls the child target session's exception-breakpoint helper
  with `"all"` included in the enabled filters

#### Scenario: Exception filter state updates after observed response
- **WHEN** the active session accepts a `setExceptionBreakpoints` request for
  an enabled exception filter
- **THEN** the session manager observes the response and dispatches a
  `breakpoint` event
- **AND** the breakpoints view re-pulls
  `session.current_exception_filters()` for the rendered enabled state

#### Scenario: Helper failure drains request queue
- **WHEN** the active session's exception-breakpoint helper raises an error or
  reports a request error
- **THEN** the view completes the in-flight side-effecting queue item
- **AND** later queued breakpoint mutations can still be dispatched
- **AND** the rendered exception-filter enabled state is not updated unless the
  session manager later observes a successful `setExceptionBreakpoints`
  response

## MODIFIED Requirements

### Requirement: Side-effecting requests drain serially

The view SHALL drain its side-effecting breakpoint mutations
(`setBreakpoints` / `setFunctionBreakpoints` /
session-local exception-breakpoint helper mutations) one at a time. At most one
such mutation MUST be in flight at any time; subsequent mutations issued by
rapid keypresses MUST be queued and dispatched only after the in-flight
mutation's response (or failure) is observed. For an exception-filter mutation
that fans out to multiple target sessions, the fan-out is one logical in-flight
mutation and the queue advances only after every targeted helper callback has
fired. The view MUST NOT issue parallel
breakpoint replacement mutations, because each mutation is a wholesale
replacement of the breakpoint set for its scope, and overlapping mutations
would race against each other.

This requirement is independent of the stale-response rule: queuing prevents
concurrent mutations from being issued; the generation counter only controls
how responses are interpreted after they arrive.

#### Scenario: Two toggle-enabled invocations in rapid succession drain serially
- **WHEN** the user invokes `toggle-enabled` on row R1, then
  immediately invokes `toggle-enabled` on row R2 before R1's
  `setBreakpoints` response has arrived
- **THEN** at most one `setBreakpoints` request is in flight at
  any time
- **AND** R2's request is dispatched only after R1's response
  (or failure) is observed
- **AND** the eventual rendered state reflects both toggles
  (driven by the manager's `breakpoint` events from each
  response observation)

#### Scenario: Exception filter mutation waits behind source breakpoint mutation
- **WHEN** a source-breakpoint mutation is in flight
- **AND** the user invokes `toggle-enabled` on an exception-filter row
- **THEN** the exception-breakpoint helper is not called until the source
  mutation response or failure completes the in-flight queue item

### Requirement: View issues no DAP request for the list itself

The view SHALL NOT issue `stackTrace`, `scopes`, `variables`, `evaluate`,
`threads`, or any other DAP read-shaped request for the breakpoint list. The
view's only legitimate DAP mutation paths are the side-effecting actions:
raw `require("dap").session():request(...)` calls for `setBreakpoints` and
`setFunctionBreakpoints`, plus active session hierarchy exception-breakpoint
helpers for exception-filter `toggle-enabled` and `edit-condition`.

#### Scenario: View issues zero list-fetch DAP requests
- **WHEN** the view is mounted, receives a sequence of
  `breakpoint` events, and re-renders
- **THEN** the count of DAP requests with command in
  `{ "stackTrace", "scopes", "variables", "evaluate",
  "threads" }` issued by the view is zero
