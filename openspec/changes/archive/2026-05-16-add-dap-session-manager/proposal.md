## Why

Every Phase 1 view (main panel, variables, stack, breakpoints, watches, REPL,
inline values) and the Phase 2 agent tool registry needs to know one thing:
*what is the debugger doing right now?* Today the only answer is to attach
listeners directly to `nvim-dap` from each view. That route guarantees three
problems: listener leaks across mount/unmount cycles, ad-hoc duplication of
"is the session paused?" logic, and silent divergence between views about
which thread/frame is "current."

The session manager is the single source of truth for live session state and
the single subscription point for state changes. It is the load-bearing
plumbing for every Phase 1 view — without it, the rules in project.md §3.4
(lazy fetching), §3.3 (no silent failure), and §5 (the four UI primitives
share one source of truth) cannot be enforced consistently.

## What Changes

- Introduce a thin Lua wrapper over `nvim-dap` that normalises session
  lifecycle into one typed event stream: `session_started`,
  `session_terminated`, `stopped`, `continued`, `thread_changed`,
  `frame_changed`, `focus_changed`, `output`, `adapter_failed`,
  `attach_failed`.
- Provide a keyed subscribe/unsubscribe API. Subscribers register under a
  `subscriber_id` (an arbitrary caller-chosen string, e.g. `"variables-view"`);
  teardown is atomic per `subscriber_id`. This is the primitive that makes
  view mount/unmount listener-leak-free. Note: `subscriber_id` is *not* an
  extmark namespace in the §3.5 sense — this module creates no extmarks.
- Provide synchronous pull accessors for current state: `current_session()`,
  `current_thread()`, `current_frame()`, `is_paused()`, `is_running()`. Frame
  and thread changes also emit events (push + pull are both committed — see
  design.md).
- Track all live `nvim-dap` sessions with one designated as *focused* (mirroring
  `nvim-dap`'s own behaviour, which already supports parallel sessions and
  shifts focus on `stopped`). The accessor pair returns focused-session state;
  the event stream carries `session_id` on every payload so consumers that
  care about non-focused sessions can disambiguate. A separate `focus_changed`
  event fires when focus shifts without termination (e.g. a child session
  spawned via `startDebugging` taking focus on its first `stopped`).
- Surface infrastructure-failure events (`adapter_failed`, `attach_failed`)
  rather than swallowing them into a generic "didn't start" state, in line
  with project.md §3.3.

**Non-goals (explicitly out of scope, called out so reviewers can verify):**

- No DAP request orchestration (e.g. `stackTrace`, `scopes`, `variables`
  requests). Phase 2.
- No `attach_and_pause_at` atomic primitive. Separate Phase 2 proposal.
- No UI: no buffers, windows, extmarks, namespaces, signs.
- No wrapping of `nvim-dap-ui` or `nvim-dap-view`.
- No breakpoint state tracking, REPL plumbing, event-replay buffer, or
  persistence.
- No pre-fetching of stack/scopes/variables on `stopped`. The event is
  emitted; consumers fetch lazily per project.md §3.4.
- No active management of non-focused sessions. The manager observes them,
  tags events with their `session_id`, and otherwise leaves them alone. A
  richer multi-session controller (per-session focus, broadcast policies,
  cross-session breakpoint state) is its own future proposal.

## Capabilities

### New Capabilities

- `dap-session-manager`: normalised session lifecycle, typed event stream,
  subscriber-keyed subscriptions, observable focused-session state,
  infrastructure-failure surfacing.

### Modified Capabilities

<!-- None. This is the first capability in the project. -->

## Impact

- **New module:** `lua/nvim-dapper/session/` (manager, events, types).
- **New tests:** `tests/session/` — unit tests against a mock DAP adapter
  harness that injects events into `nvim-dap`'s listener tables; integration
  smoke test against `vscode-js-debug` resolved in design.md, including a
  step that exercises `dap.up`/`dap.down` so the `frame_changed` detection
  path is covered end-to-end.
- **Dependency surface:** read-only consumer of `nvim-dap`'s
  `listeners.before.<event_or_request>` and `listeners.after.<event_or_request>`
  tables (the supported public extension API per `:help dap-listeners`) plus
  the session registry. No monkey-patching of `nvim-dap` internals; listener-
  table registration is the only mechanism the manager uses to observe
  `nvim-dap`. A pinned minimum `nvim-dap` version is documented and the smoke
  test is the canary for upstream changes.
- **Downstream:** every later Phase 1 capability (`add-main-panel`,
  `add-variables-view`, `add-stack-view`, `add-inline-virtual-text-values`)
  and the Phase 2 agent tool registry consume this module. They MUST NOT
  reach into `nvim-dap` directly for session state. A CI lint enforces this.
- **Risk:** if the event-stream shape is wrong, every downstream view pays
  the migration cost. Mitigation in design.md (event API shape resolved
  before implementation, `data` escape hatch fenced off by CI lint).
