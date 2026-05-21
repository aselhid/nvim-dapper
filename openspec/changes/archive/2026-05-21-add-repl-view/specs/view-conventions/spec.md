## ADDED Requirements

### Requirement: Single-in-flight DAP request queue

The conventions module SHALL publish a `fetch_policy` field that
documents the **single-in-flight DAP request queue** contract every
panel view that issues DAP requests against the focused session
follows: at most one DAP request from a given view is in flight at
a time, and additional requests issued while a request is in flight
are enqueued and drained in submission order. The queue spans every
DAP command kind the view issues (e.g. `evaluate`, `variables`),
not per-command — a `variables` fetch and an `evaluate` from the
same view do NOT run concurrently.

Per-view DAP-request quotas (one `evaluate` per submission, one
`variables` per `expand`, one `variables` per `load-more`) are
defined by each view's own §3.4-compliance requirements and are
unaffected by this contract; this requirement covers only the
cross-kind concurrency cap.

#### Scenario: fetch_policy exposes the documented constant

- **WHEN** a consumer reads `conventions.fetch_policy`
- **THEN** the returned table contains a `max_in_flight = 1` field
- **AND** the table contains a `cross_command_serialised = true`
  documentation flag indicating the cap is enforced across all DAP
  commands the consuming view issues, not per-command

### Requirement: Stale-response rejection via generation counter

The conventions module SHALL publish a `staleness` field that
documents the **generation-counter staleness contract** every panel
view that issues DAP requests follows. Each consuming view
maintains a monotonic generation counter, bumps it on a view-
specific taxonomy of session and user events (each view's spec
enumerates its own bump-event set), and captures the current
generation when issuing a request. The response handler MUST drop
the response if the captured generation is strictly less than the
current generation at the time the response arrives.

Views MAY layer additional per-request identity tokens (e.g. a
per-entry id for views with a finite entry set) on top of the
generation check; the conventions contract is the *floor* — the
generation check MUST always apply, but a view may drop responses
for additional reasons.

The bump-event taxonomy is intentionally NOT part of this
convention: a view that mounts only paused-state data subscribes
to different events than one with an editable input line. Each
view's spec enumerates the events that bump its generation; this
convention only requires the mechanism.

#### Scenario: staleness exposes the documented contract

- **WHEN** a consumer reads `conventions.staleness`
- **THEN** the returned table contains a `mechanism =
  "generation-counter"` field
- **AND** the table contains a `drop_when = "captured_gen <
  current_gen"` field naming the floor drop condition
- **AND** the table contains a `taxonomy_owner = "view"`
  documentation flag indicating each view enumerates its own
  bump-event set

### Requirement: Terminate-time transcript-retention convention

The conventions module SHALL publish a `clear_on_terminate` field
that documents the convention for whether a view that accumulates
session-derived rendered state across the session lifetime (e.g. a
transcript, an event log) clears that state on `session_terminated`
or retains it.

Views with such state SHALL accept a boolean `clear_on_terminate`
option in their `setup({})` configuration. The default is `false`
(retain rendered state on termination; the user can still inspect
the last session's output after the adapter detaches). When set to
`true`, the view clears its rendered state on `session_terminated`
and renders the conventional `no-session` empty state.

Views without across-session rendered state (variables, stack,
breakpoints — these re-render from current adapter state each
pause) MUST NOT expose `clear_on_terminate`; the option is
meaningless for them.

#### Scenario: clear_on_terminate exposes the documented convention

- **WHEN** a consumer reads `conventions.clear_on_terminate`
- **THEN** the returned table contains a `default = false` field
- **AND** the table contains an `applies_to = "views with
  across-session rendered state"` documentation field

### Requirement: Editable-region TextChanged guard convention

The conventions module SHALL publish an `editable_region` field
that documents the **TextChanged guard pattern** views with a
user-editable region inside an otherwise read-only buffer follow.
Views with an editable region SHALL keep `modifiable = true` on
the buffer and SHALL guard the read-only region with a buffer-
local `TextChanged` + `TextChangedI` autocmd that compares the
buffer's non-editable lines against the view's authoritative
internal state and re-renders the buffer from state on the next
`vim.schedule` tick when they diverge.

The guard MUST short-circuit re-entry: when the guard's own
re-render emits buffer mutations that re-fire `TextChanged`, the
handler MUST set a `reverting = true` flag (or equivalent) to
short-circuit the recursive fire. The guard MUST NOT use
`nomodifiable` to enforce the read-only invariant — the editable
region must remain user-editable.

Views WITHOUT an editable region (variables, stack, breakpoints,
watches) MUST instead use `modifiable = false` on the scratch
buffer; the guard pattern applies only when a portion of the
buffer is user-editable by design.

#### Scenario: editable_region exposes the documented convention

- **WHEN** a consumer reads `conventions.editable_region`
- **THEN** the returned table contains a `mechanism =
  "TextChanged-guard"` field
- **AND** the table contains a `modifiable = true` field
  documenting the buffer-option contract
- **AND** the table contains a `recursion_guard = "reverting-flag"`
  field naming the re-entry protection mechanism
- **AND** the table contains a `schedule_via = "vim.schedule"`
  field documenting that the revert is deferred to the next
  scheduler tick
