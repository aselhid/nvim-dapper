## Context

The breakpoints view is structurally different from variables-view
and stack-view in three load-bearing ways:

1. **The list is not adapter-fetched on demand.** Breakpoints are
   *user-armed* configuration that the plugin already knows about
   (the user just toggled them). The session manager is the
   natural source of truth: it can collect them from
   `dap.session()`'s state plus its observation of
   `event_breakpoint` events. Therefore the view issues no DAP
   request to render the list — it pulls from the session manager.
2. **Three named actions are side-effecting against the running
   session.** `toggle-enabled`, `remove`, `edit-condition` each
   call `setBreakpoints` (or `setFunctionBreakpoints` /
   `setExceptionBreakpoints`) on the adapter. Per `project.md`
   §3.2, side-effecting *agent* tools require a confirmation
   flow; *human* tools triggered by explicit user action do not.
   These are human tools. The proposal is explicit so the
   contrast remains visible if an agent surface is later proposed.
3. **The panel view is not the source-buffer sign.** Today users
   are accustomed to seeing breakpoint signs in the gutter of
   source buffers. That is a separate visual concern with its own
   `extmark_pool.concern(...)` namespace and lifecycle. This
   proposal renders the *panel list* only; signs land in a
   separate `add-breakpoints-signs` proposal that will subscribe
   to the same `breakpoint` event kind introduced here.

The session-manager delta in this change is the largest of the
three sibling-view proposals: it adds a new event kind to the
manager's typed event stream (currently exactly ten kinds — see
`dap-session-manager-spec.md`, "Typed event stream"). The delta is
contained: no DAP request orchestration is added; the manager only
observes `dap.listeners` for `event_breakpoint` and the local
`setBreakpoints`/`setFunctionBreakpoints`/`setExceptionBreakpoints`
responses, projects them into its own breakpoint state, and
dispatches a single `breakpoint` event carrying the latest state.

## Goals / Non-Goals

**Goals:**

- A correct, viewport-aware breakpoints list that updates within
  one event-loop tick of any breakpoint mutation, whether the
  mutation originated from a source-buffer keybind, from inside
  this view's actions, or from the adapter itself (e.g.
  verification flipping `verified` after a launch).
- Three human-triggered, side-effecting actions
  (`toggle-enabled`, `remove`, `edit-condition`) that DO NOT show
  a confirmation prompt and DO NOT call any agent surface, with
  the §3.2 distinction recorded explicitly in the spec.
- A single new highlight group, `DapperBreakpointsDisabled`,
  justified explicitly. Disabled / unverified / failed-to-verify
  states are a genuine semantic the existing `DapperVariables*`
  groups cannot carry.
- A clean handoff to the future `add-breakpoints-signs` proposal:
  the new `breakpoint` event carries everything needed to render
  signs without re-deriving state.
- The session-manager delta touches one requirement (typed event
  stream) plus a small new accessor surface; the manager stays a
  pure state/event module.

**Non-Goals:**

- Source-buffer sign rendering. Separate proposal
  (`add-breakpoints-signs`).
- A rich conditional-breakpoint expression editor. `edit-condition`
  uses `vim.ui.input` to prompt for the expression; a richer
  editor (autocomplete, multi-line, treesitter highlighting) is a
  follow-up.
- Setting NEW breakpoints from inside this view. The view operates
  on the armed list. Creation lives in
  `add-debugger-keybinds`'s `:toggle-breakpoint` action invoked
  from a source buffer.
- Data breakpoints. Instruction breakpoints. Address breakpoints.
  `project.md` §4 says no.
- Multi-session breakpoint isolation. Breakpoints in `nvim-dap`
  are global, not per-session. The view follows that.
- Keybinding any of the named actions. `add-debugger-keybinds`
  owns that.

## Decisions

### D1. The session manager owns the breakpoint state

The session manager observes `dap.listeners` for
`event_breakpoint` and the responses of `setBreakpoints`,
`setFunctionBreakpoints`, `setExceptionBreakpoints` (when the
view issues them — the manager's "No DAP request orchestration"
rule means the manager doesn't issue these, but it can observe
their *responses* via `dap.listeners.after.<command>` the same
way it observes any other adapter chatter). New listeners are
registered under the manager's existing `LISTENER_KEY`
(`"nvim-dapper-session-manager"`); no second key is introduced.

For bootstrap and out-of-session state, the manager reads
`require("dap.breakpoints").get()` — the canonical accessor on
the `nvim-dap` side that returns the global breakpoint table
keyed by buffer number. This is always synchronously readable
(no "wait for the first event_breakpoint" fallback is needed).
The manager re-reads `dap.breakpoints` at `session_started`,
at `session_terminated`, and whenever the panel mounts the
breakpoints view with no active session. Function breakpoints
come from `dap.breakpoints`'s function-breakpoint accessor;
exception filters are tracked via the adapter's
`capabilities.exceptionBreakpointFilters` plus the enabled set
the manager maintains as it observes `setExceptionBreakpoints`
responses (since `nvim-dap` does not expose a synchronous
getter for the enabled exception-filter set).

Public accessors:

- `session.current_breakpoints()` — array of source-breakpoint
  records (`{ id, source_path, line, column?, condition?, hit_condition?, log_message?, enabled, verified, message? }`).
- `session.current_function_breakpoints()` — array of
  function-breakpoint records.
- `session.current_exception_filters()` — array of exception-
  filter records (filter id, label, enabled, supports_condition,
  condition).

The new `breakpoint` event payload is intentionally minimal:
`{ kind = "breakpoint", session_id }` — a "something changed,
re-pull" trigger. The view re-reads the accessors on each
`breakpoint` event; the manager does not include diff data in
the payload because the accessor is the source of truth.

**Alternative considered:** put breakpoint state directly on the
view. **Rejected:** breakpoints survive across panel close/open
and across `_reset()` of the view, but they do NOT survive
across `_reset()` of the session manager (which would also have
discarded session state anyway). Putting them on the manager
keeps the "single source of truth" invariant from the existing
spec.

### D2. New highlight group: `DapperBreakpointsDisabled`

The existing `DapperVariablesMeta` (links to `Comment`) is a
reasonable visual stand-in for "disabled," but the semantic is
distinct: a disabled breakpoint is armable, has a condition,
and the user can re-enable it. Conflating it with "meta /
ancillary text" obscures that. Therefore the spec introduces
one new group, default-linked to `Comment` (so the visual is
identical to `DapperVariablesMeta` in the default config), and
documents the semantic split. Users who want disabled to look
different from meta can re-link `DapperBreakpointsDisabled`
without touching `DapperVariablesMeta`.

No other parallel `DapperBreakpoints*` group is introduced.
Verified vs. unverified is rendered via a glyph (`●` vs `○`),
not via a highlight group; failed-to-verify is rendered via
`DapperVariablesError`.

**Alternative considered:** reuse `DapperVariablesMeta` for
disabled. **Rejected:** the meta highlight is used for genuinely-
ancillary text (empty-state lines, source path basenames); using
the same group for a state the user actively manipulates conflates
two semantics and forces both to share a re-link.

### D3. Side-effecting actions are human tools — no confirmation flow

`toggle-enabled`, `remove`, `edit-condition` each call a DAP
`set*Breakpoints` request via
`require("dap").session():request(...)`. These mutations DO
trigger `event_breakpoint`s, which the session manager observes
and re-dispatches as `breakpoint`, which the view consumes to
re-render. There is no confirmation prompt, no preview, no
"are you sure" — per `project.md` §3.2, that gating is for
agent-proposed side-effects, not for human actions. The spec
records the §3.2 reference explicitly in the relevant
requirement.

`edit-condition` uses `vim.ui.input` to prompt for the
expression. Cancelling the prompt is a no-op (the breakpoint is
unchanged). Submitting an empty string is treated as "clear the
condition" (per DAP, `condition = nil` removes the condition).

### D4. The view issues no DAP request for the list itself

On `breakpoint` events and on first mount, the view reads
`session.current_breakpoints()`,
`current_function_breakpoints()`, and
`current_exception_filters()` synchronously and re-renders. No
DAP request is involved. The view's `dap.session():request(...)`
calls are restricted to the three side-effecting actions
(`setBreakpoints` / `setFunctionBreakpoints` /
`setExceptionBreakpoints`).

This is structurally different from variables-view and
stack-view, where the entire data set comes from `dap.session()
:request(...)`. The CI-lint contract (the session-manager
isolation lint, narrowed by `add-variables-view`) permits this
because the call shape is identical: a view making a
`session():request(...)` call. The lint does not care which
command string is used.

### D5. Lazy source-line previews

Each source-breakpoint row renders a single-line preview
extracted from the source buffer at the breakpoint's line.
Reading a file synchronously for every row at mount is unsafe
for users with hundreds of breakpoints. The view therefore
defers preview rendering until the row enters the window of
interest. Once read, the preview is cached in the view's tree
state and re-used across re-renders until the row is removed or
the source buffer's mtime changes.

Reading goes through `vim.uv.fs_open`/`fs_read` (async via the
plenary helper or directly via uv), not `vim.fn.readfile`, to
avoid blocking the editor. If the file cannot be read, the
preview slot renders as a single em-dash.

### D6. Render shape

Top-level rows:

- One row per source file (parent), with its breakpoints as
  children. Source files render expanded by default.
- One "Function breakpoints" parent if any function breakpoints
  exist, with each function breakpoint as a child.
- One "Exception filters" parent if any exception filters exist,
  with each filter as a child.

Source breakpoint children render: enabled-glyph, verified-glyph,
line number, single-line source preview (lazy), and trailing
condition annotation in `DapperVariablesMeta` if a condition or
log-message is set. Logpoints (DAP `log_message != nil`) render
with a distinct affordance (e.g. a `📝` glyph or `[log]` tag in
ASCII for non-graphical setups; per project.md §1 we keep ASCII
fallback). Disabled rows render their primary text via
`DapperBreakpointsDisabled`.

### D7. Expansion-state preservation

Source-file parents preserve expansion across `breakpoint`
events by source path (a stable key). Function-breakpoint and
exception-filter parents preserve their single boolean
expansion state across events. There is no per-breakpoint
expansion (breakpoints are leaves).

### D8. Bootstrap timing and session_id semantics

At `session_started`, breakpoints may already be armed (the
user toggled them before the session launched). The manager
seeds its breakpoint state by reading
`require("dap.breakpoints").get()` synchronously. This is the
canonical accessor and is always available — there is no
"empty-array window" between `session_started` and a first
observed event.

The manager dispatches a `breakpoint` event after seeding.
That event's `session_id` is the just-started session's id.

For the **no-session** case (panel opened with no active
session, or after `session_terminated`), the manager-level
breakpoint state is still readable via `dap.breakpoints` —
`nvim-dap` keeps the global breakpoint list across the
session boundary. The view renders those rows but disables
the three side-effecting actions with an info notify ("no
active session — start a debug session to modify
breakpoints"). Mutations require a session.

When the manager dispatches `breakpoint` events in the
no-session window — for example, the user toggles a
source-buffer breakpoint via `nvim-dap`'s keymap with no
session running — the event's `session_id` is set to the
sentinel `vim.NIL`. Consumers MUST treat `vim.NIL` as "no
active session" (not as a missing field). The existing
typed-event-stream invariant "Every payload MUST carry a
`session_id` field" is preserved: the field is always
present; its value is `vim.NIL` only when no session is
focused.

## Risks / Trade-offs

- **[Risk — most important] The session-manager delta is the
  largest cross-spec change of any sibling-view proposal.** Adding
  an event kind to the typed event stream propagates to every
  caller of the manager (the spec's "Unknown event kinds are not
  introduced silently" requirement means even ignoring the kind
  requires explicit acknowledgement). → **Mitigation:** the
  manager's existing isolation rules already ignore-by-default any
  event a view doesn't subscribe to (variables-view and stack-view
  ignore unknown kinds in their `on_session_event`). The new kind
  introduces no compatibility break for those views — they will
  simply not act on `breakpoint`. The spec adds a scenario asserting
  exactly that.

- **[Risk] `nvim-dap` may not expose a synchronous getter for the
  current breakpoint set.** → **Mitigation:** the bootstrap-from-
  first-`event_breakpoint` fallback (D8) handles this. The spec
  documents the brief empty-state window between `session_started`
  and the first observed breakpoint event as a known limitation,
  not a correctness issue.

- **[Risk] Side-effecting actions without confirmation could
  surprise users who expect a prompt for `remove`.** → **Mitigation:**
  the action is invoked via an explicit keybind on a specific row
  the user is looking at — there is no batch-remove or "remove all"
  in this proposal. The `breakpoint` event the manager dispatches
  after the request lets the user immediately see the change. If
  user feedback shows confusion, a follow-up proposal can add an
  opt-in confirmation policy via `setup({ confirm_destructive = true })`.

- **[Risk] Lazy source-line previews read files asynchronously;
  during the read window the row shows a placeholder.** →
  **Mitigation:** the placeholder is the same `DapperVariablesMeta`
  loading-line shape variables-view uses; the read completes in
  one event-loop tick for filesystems with a hot cache. The spec
  requires atomic placeholder-to-content replacement so no flicker
  is visible.

- **[Risk] `edit-condition` via `vim.ui.input` is a single-line
  prompt — users with multi-line conditions are stuck.** →
  **Mitigation:** acceptable Phase 1 limitation; documented in
  the spec. Multi-line / autocomplete editor is a follow-up
  proposal.

- **[Risk] Tests for the new event kind require driving
  `dap.listeners.after.event_breakpoint` from the stub.** →
  **Mitigation:** the shared `dap_stub.lua` already simulates
  listener firing; tests extend it to drive `event_breakpoint`
  payloads and assert the manager dispatches `breakpoint`.

- **[Risk] Path-keyed expansion preservation can drift when a
  user renames or moves a source file mid-session.** → **Mitigation:**
  documented limitation; if the source path changes, the previous
  expansion is silently dropped (matching variables-view's "Path
  no longer present is silently dropped" scenario).

## Open Questions

- **How should logpoints render?** v1 commits to a `[log]` tag
  prefix in the row's primary text plus the log expression in
  `DapperVariablesMeta`. A glyph-based render is a follow-up.
- **Should exception filters with `supports_condition = true`
  expose `edit-condition`?** v1 commits to yes (uniform action
  surface across breakpoint kinds), with the action falling
  back to a notify if the filter does not support a condition.
- **Should the view auto-jump-to-source when a row's
  `verified` flips false (i.e. the adapter rejected the
  breakpoint)?** v1 commits to no — the user can invoke
  `jump-to-source` manually. Auto-jump on verification failure
  could surprise users who are working in a different file.
