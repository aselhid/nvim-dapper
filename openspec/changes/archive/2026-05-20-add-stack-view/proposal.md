## Why

The main panel ships with one production view (`variables`). The stack
view is the next Phase 1 view (`project.md` §7): it gives the user the
"where am I?" surface the variables view's "what is here?" surface
depends on, and it is the surface that owns frame focus — the input
to every other view's frame-scoped fetch. `variables-view` already
established the tree/lazy/conventions vocabulary (see its `Reusable
view-author conventions surfaced explicitly` requirement); the stack
view's job is to be the second consumer of that vocabulary so the
shared surface is provably reusable and not accidentally
variables-specific.

## What Changes

- Add a `stack` view module that registers with the main panel via
  `panel.register_view` (`id = "stack"`, `name = "Stack"`) and renders
  the focused session's threads and their stack frames as a
  collapsible, lazy, viewport-aware tree.
- Subscribe to the session manager under subscriber id `"stack-view"`
  for exactly five event kinds: `stopped`, `frame_changed`,
  `thread_changed`, `continued`, `session_terminated` (the canonical
  event-kind name exported by `lua/nvim-dapper/session/events.lua`).
  All other kinds are ignored.
- Require `nvim-dapper.views.conventions` for the
  tree/expand/empty/loading/jump-to-source/retry conventions and the
  shared `DapperVariables*` highlight groups. The stack view does NOT
  redefine these constants and does NOT introduce a parallel
  `DapperStack*` highlight family.
- Register the six universal named actions
  (`expand`, `collapse`, `expand-all-children`,
  `collapse-all-children`, `jump-to-source`, `retry`) plus one
  view-specific action: `jump-to-frame` (focuses a frame in the
  session manager so that downstream views — chiefly `variables` —
  re-fetch for the new frame). Keybindings are explicitly out of
  scope; `add-debugger-keybinds` owns binding.
- **BREAKING (additive) for `dap-session-manager`:** add a `focus_frame(frame_id)`
  mutator and a corresponding `frame_changed` dispatch path so the
  stack view's `jump-to-frame` action has a non-side-effecting way to
  re-focus the variables view. The mutator MUST NOT issue any DAP
  request — frame focus is a UI-level concept owned by the session
  manager (it already tracks the focused frame in `current_frame()`).
  Validation against valid frame ids is sourced from a new
  manager-internal `after.stackTrace` listener that observes
  `stackTrace` responses and projects them into a per-thread
  known-frame set; no caller-side push API is introduced. The
  manager's existing "No UI, no DAP request orchestration" rule
  is unchanged (the listener observes — it does not issue requests).
- Lazy / viewport-aware fetch: lazy `stackTrace` paging via
  `levels`/`startFrame`/`maxLevels`; `eager_window` default 20 frames,
  `page_size` 50; one in-flight request at a time (matches
  variables-view D3 serial-drain).
- Render thread rows as parents above their frames; multi-threaded
  pauses (non-focused threads with their own `stopped`, per the
  session-manager focused-thread model) render as additional
  top-level thread nodes with their frames lazily-fetchable on
  expand. The focused thread is visually distinguished via
  `DapperVariablesMeta`-derived emphasis (no new highlight group).

## Capabilities

### New Capabilities

- `stack-view`: the stack view as a registered consumer of the main
  panel — lazy `stackTrace` paging policy, threads-as-parents render
  shape, frame-source `jump-to-source`, the new `jump-to-frame`
  named action, reuse of the view-conventions module, and
  the standard subscriber-id / extmark-pool / event / CI-lint
  contracts.

### Modified Capabilities

- `dap-session-manager`: add a `focus_frame(frame_id)` UI-level
  mutator and the requirement that calling it dispatches a
  `frame_changed` event with the new frame id; add a manager-
  internal `after.stackTrace` listener (registered under the
  manager's existing `LISTENER_KEY`) that projects observed
  responses into a per-thread known-frame set used solely for
  `focus_frame` validation; no DAP request is issued by the
  manager (the existing "No UI, no DAP request orchestration"
  rule is preserved).

## Coordination with sibling proposals

This proposal ships alongside `add-watches-view` and
`add-breakpoints-view`. This proposal's `dap-session-manager`
delta adds `focus_frame` plus an internal `after.stackTrace`
listener that populates the manager's per-thread known-frame
set; it does NOT change the event-stream kind set, and it
introduces no caller-side push API onto the manager.
`add-breakpoints-view`'s
delta bumps the kind set from 10 to 11 by adding a `breakpoint`
kind. The two deltas modify disjoint requirements but both
touch the `MODIFIED Requirements: Typed event stream` block —
the OpenSpec merge must preserve both sets of edits.
Recommended landing order: this proposal first (no kind-set
change), then `add-watches-view` (no manager delta), then
`add-breakpoints-view` (kind-set bump + new accessors).
`docs/contributing.md` reservations from all three should
follow a single "one subsection per view in panel
registration order" structure to avoid trivial merge
conflicts.

## Impact

- New source tree: `lua/nvim-dapper/views/stack/` and tests under
  `tests/views/stack/`.
- Reserves session-manager subscriber id `"stack-view"` and
  extmark-pool concern name `"stack-view"` (one namespace request,
  `project.md` §3.5).
- Reserves filetype `dapper-stack` (panel per-view-filetype
  convention).
- Modifies the session-manager module to expose `focus_frame(...)`
  and to register an internal `after.stackTrace` listener under the
  manager's existing `LISTENER_KEY`. The listener populates a
  per-thread known-frame set used solely for `focus_frame`
  validation and dispatches no event. The manager's CI lints
  (no DAP requests, no UI work) are unchanged: `focus_frame` only
  updates internal state and dispatches an event, and the listener
  only projects observation data into internal state.
- Out of scope (explicit): cross-thread step-back affordances,
  variable values inline next to frame names, decorated source
  preview floats over frame rows, multi-pane "stack + variables
  side-by-side" layouts (deferred to
  `add-multi-pane-panel-layout`), keybind wiring
  (`add-debugger-keybinds`).
