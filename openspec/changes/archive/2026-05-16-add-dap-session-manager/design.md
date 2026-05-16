## Context

`nvim-dap` exposes session state through a set of mutable listener tables
(`dap.listeners.before.event_*`, `dap.listeners.after.event_*`,
`dap.listeners.before.<request>`, `dap.listeners.after.<request>`), a
`dap.session()` accessor that returns the *focused* session or nil, a
broader session registry (since `nvim-dap` already supports parallel
sessions), and per-session fields including `stopped_thread_id`,
`current_frame`, and `threads[id].stopped`. There is no built-in event
bus, no subscriber-keyed registration primitive, and no normalised "current
frame changed" signal — frame changes happen as a side effect of the
user invoking `dap.up`/`dap.down`, of a `stopped` event arriving, or of
internal stack-trace handling, and none of these emit a listener-visible
notification on the `current_frame` field itself.

`nvim-dap` also supports parallel sessions natively. Starting any
adapter that uses the DAP `startDebugging` request (Java's
`vscode.java.startDebugSession`, `vscode-js-debug` worker threads, and
others) will result in multiple live sessions, with `nvim-dap` focusing
whichever session most recently emitted `stopped`. Any session manager
that assumes singleton sessions will misbehave the first time it
encounters such an adapter — including in our own `vscode-js-debug`
smoke test.

Every Phase 1 view will need to react to the same handful of state
changes. If each view subscribes to `nvim-dap` directly, four failure
modes are inevitable:

1. **Listener leaks.** `nvim-dap` keys listeners by string. A view that
   mounts and unmounts repeatedly (split toggle, tab switch) accumulates
   stale callbacks unless every site cleans up perfectly. Cleanup is per
   *event type*, not per *consumer*, so the bookkeeping is each view's
   problem.
2. **Divergent "current frame" notion.** `dap.session().current_frame`
   is updated by `nvim-dap` but never emits an event. Views that cache
   derived state (the variables view, inline values) drift on
   `dap.up`/`dap.down` unless they poll.
3. **Inconsistent infrastructure-failure handling.** Adapter spawn
   failures and attach failures arrive via several distinct paths (sync
   spawn errors, `event_exited` before `event_initialized`, error
   responses, connection drops). Project.md §3.3 forbids silent failure;
   we need explicit events covering each path.
4. **Silent multi-session confusion.** Two live sessions and one global
   `dap.session()` accessor mean a view that reads "the" frame may read
   it from the wrong session. The manager has to commit to a focus model
   so downstream views never have to.

The session manager exists to absorb all four problems behind one module
that downstream code is *required* to use.

## Goals / Non-Goals

**Goals:**

- One typed event stream covering session lifecycle, run/pause
  transitions, thread/frame focus, focus shifts between parallel
  sessions, output, and infrastructure failure.
- Subscriber-keyed subscriptions whose teardown is atomic per
  `subscriber_id`, so a view can call `unsubscribe(subscriber_id)` once
  on unmount and be guaranteed leak-free.
- Synchronous pull accessors for current focused-session state, so a
  view that mounts mid-session can render its initial frame without
  waiting for the next event.
- Both push and pull for current frame/thread — explicitly committed,
  not a hedge. See decision D2.
- API shape that handles `nvim-dap`'s real multi-session model honestly:
  observe all live sessions, designate one as focused, emit
  `focus_changed` when focus moves between live sessions.
- Test harness that does not require `vscode-js-debug` for unit-level
  coverage but does include one end-to-end smoke test against it,
  including exercising `dap.up`/`dap.down` to cover the frame-change
  hook.

**Non-Goals:**

- DAP request orchestration (`stackTrace`, `scopes`, `variables`,
  `evaluate`). Phase 2.
- The atomic `attach_and_pause_at` primitive. Separate Phase 2 proposal.
- Any UI surface. Buffers, windows, extmarks, signs, highlights, all
  forbidden in this module.
- A multi-session *controller* (cross-session breakpoint sync, focus
  policies beyond "follow stopped", broadcast send). The manager
  observes parallel sessions; it does not orchestrate them.
- Replay buffers, persistence, history.

## Decisions

### D1. Event API shape: single typed dispatcher with subscriber-keyed handlers (chosen)

Three options were considered:

1. **Per-event callback lists** (`on_stopped`, `on_continued`, …).
   Rejected. Adds N registration sites per consumer, and consumer
   cleanup must hit every list. Subscriber-teardown ergonomics fail the
   test in the proposal.
2. **`autocmd` patterns** (`User DapperStopped`, etc.). Rejected.
   Autocmds are global, ungrouped subscribers cannot pass typed payloads
   cleanly (everything goes through `vim.v.event` or a side-channel
   table), and `nvim_clear_autocmds` by group works but ties our API to
   Vim autocmd semantics forever. Also leaks event names into the global
   autocmd surface.
3. **Single typed event bus with subscriber-keyed handlers** (chosen).
   `manager.subscribe(subscriber_id, handler)` where `handler(event)`
   receives a tagged union (`event.kind == "stopped" | "continued" |
   …`). One registration site per consumer.
   `manager.unsubscribe(subscriber_id)` removes every handler under
   that key in O(1) lookups.

Rationale: subscriber-teardown is the load-bearing operation. Every view
mounts and unmounts; getting cleanup wrong is the failure mode we are
designing against. Option 3 makes correct cleanup the trivial path.

**Naming note.** `subscriber_id` is deliberately *not* called
"namespace." Project.md §3.5 reserves "namespace" as the term-of-art
for the extmark `ns_pool`. Two unrelated concepts sharing one word
would be a guaranteed source of code-review confusion once UI views
land. This module creates no extmarks, so the only "key" concept it
needs is the subscriber identity used for teardown — hence
`subscriber_id`. Conventional values are short kebab-case strings like
`"variables-view"`, `"inline-values"`, `"investigation-surface"`.

Event payload shape (Lua type sketch):

```lua
---@alias dapper.SessionEventKind
---| "session_started"
---| "session_terminated"
---| "stopped"
---| "continued"
---| "thread_changed"
---| "frame_changed"
---| "focus_changed"
---| "output"
---| "adapter_failed"
---| "attach_failed"

---@class dapper.SessionEvent
---@field kind dapper.SessionEventKind
---@field session_id string
---@field thread_id integer|nil
---@field frame_id integer|nil
---@field previous_session_id string|nil  -- focus_changed only
---@field previous_thread_id integer|nil  -- thread_changed only
---@field reason string|nil               -- stopped reason, terminated reason, output category, failure reason
---@field text string|nil                 -- output text, error message
---@field data table|nil                  -- raw nvim-dap payload, escape hatch only
```

The `data` field is an escape hatch. Consumers MUST NOT read it from
outside the session module; a CI lint enforces this (spec: "Downstream
isolation enforced by CI"). Any field a consumer wants must be promoted
to a named field on the payload.

### D2. Current frame/thread: push events AND pull accessors, both committed

The proposal flagged this as an open question. The answer is *both*,
not a choice.

- **Pull** (`current_frame()`, `current_thread()`) is required because
  views mount mid-session. A variables view opened five minutes after
  the program paused must render *now*, not on the next frame change.
- **Push** (`frame_changed`, `thread_changed` events) is required
  because views must react to `dap.up`/`dap.down` without polling, and
  because Phase 2 agent tools need a hookable point for "the user moved
  focus."

Synchronisation contract: emit the event *after* the internal state has
updated, so any handler calling `current_frame()` synchronously inside
the event sees the new value, not the old one. Test coverage is
mandatory for this — see tasks.md.

**Detection mechanism for `frame_changed` (the load-bearing risk in
this design).** `nvim-dap` does not expose a listener that fires when
`session.current_frame` changes. The mutation happens in three places:
the `stopped` event handler, the `stackTrace` response handler (used by
`dap.up`/`dap.down`), and direct widget interactions. The chosen
strategy:

1. The primary hook is `dap.listeners.after.stackTrace`. After a
   `stackTrace` response is processed, the manager inspects
   `session.current_frame` and emits `frame_changed` if the frame id
   differs from the last observed value for that session.
2. As a backup, the manager also re-checks `session.current_frame`
   immediately *after* dispatching `stopped` and `continued`. This
   catches frame mutations that did not go through `stackTrace` (the
   check runs after dispatch, not before, so the canonical event order
   on a pause is `stopped → frame_changed`, never the reverse).
3. **Initial-pause exception:** the backup check is skipped when there
   is no prior `last_frame_id_seen` for that session. Otherwise the
   first `stopped` would be immediately followed by a redundant
   `frame_changed` carrying the same frame the `stopped` event already
   advertised. The first observed frame is recorded as
   `last_frame_id_seen` at the moment `stopped` is dispatched; later
   `after.stackTrace` invocations compare against it normally.
3. The pinned minimum `nvim-dap` version is recorded in the plugin
   manifest. The smoke test (D6) explicitly drives `dap.up` and
   `dap.down` and asserts `frame_changed` fires with the correct
   `frame_id`. If `nvim-dap` changes its frame-mutation surface,
   the smoke test fails loudly rather than the manager silently
   degrading.

Alternatives considered: polling `session.current_frame` on `CursorMoved`
in stack-buffer windows (rejected — couples manager to UI), wrapping
`dap.up`/`dap.down` (rejected — does not catch widget-driven frame
changes), depending on `event_thread` (rejected — fires on thread set
membership changes, not on frame focus). The chosen approach is the
least-bad of a set of imperfect options and is gated by a smoke test
that will catch upstream drift.

### D3. Subscriber dispatch: synchronous, FIFO, errors isolated per subscriber

Handlers fire synchronously in registration order. A handler that
errors is caught with `pcall`, the error is logged via `vim.notify`
with the `subscriber_id` that owned the handler, and dispatch
continues to the next subscriber.

Rationale: project.md §2.4 requires the editor to remain responsive,
but `nvim-dap` already drives us from the event loop — handlers run on
the main thread. Going async (`vim.schedule`) for dispatch would
reorder events relative to `nvim-dap`'s own listener order and create
races between event arrival and pull-accessor reads. Synchronous
dispatch with per-subscriber isolation is the correct trade-off.

A misbehaving subscriber MUST NOT be able to brick the manager for
everyone else. Hence the `pcall`.

**Enforcing "don't block the main thread".** An earlier draft proposed
a 1 ms wall-clock budget per handler in CI. This was rejected: 1 ms is
below the noise floor of GitHub Actions runners, so the test would
either flake or quietly get raised until it asserted nothing. The
replacement is structural: a CI lint that rejects handler bodies
calling known-blocking primitives (`vim.fn.system`, `vim.fn.systemlist`,
`vim.wait` with non-zero timeout, `io.read`, `io.popen`, blocking
coroutine yields). What we care about is handlers that *block*, not
handlers that take 0.8 vs 1.2 ms. The lint is the load-bearing check;
a generous 50 ms wall-clock sanity check accompanies it as a backstop
for accidental tight loops.

**Known limitation of the lint.** The check is shallow: it inspects the
syntactic body of the function literal passed to `manager.subscribe(...)`,
not the bodies of helper functions the handler may call. A handler
written as `function(event) some_helper(event) end` where
`some_helper` calls `vim.fn.system` will pass the lint. We accept this:
deep call-graph analysis is a meaningful engineering investment for an
attribute (handler synchronicity) that is reviewer-visible at the call
site. The lint catches the easy 80% (handlers that inline the bad call)
and is paired with a contributor-facing convention documented in the
README: "do not call blocking primitives from any function reachable
from a session-manager handler." A future enhancement may upgrade the
lint to a luacheck custom check that walks one level deeper if real
incidents justify it.

### D4. Infrastructure-failure events are first-class

Two events, each with a discriminating `reason` so downstream code can
render concrete remediation:

- `adapter_failed` with `reason ∈ {"spawn_failed", "early_exit",
  "init_timeout"}`.
- `attach_failed` with `reason ∈ {"attach_error_response",
  "connection_closed_pre_init"}`.

**Termination dedupe grace window.** When `event_terminated` and
`event_exited` both fire for the same session, they often arrive
back-to-back (millisecond apart) but occasionally with a real lag
depending on adapter behaviour. The manager dispatches exactly one
`session_terminated` per session: when the first arrives, it schedules
dispatch with `vim.defer_fn(_, 50)` (50 ms); if the second arrives
inside that window, it folds in and the dispatched event carries
`reason = "exited+terminated"`. If only one arrives, dispatch fires at
the deadline with `reason = "exited"` or `"terminated"` accordingly.
50 ms is chosen as the smallest window that empirically captures the
common back-to-back case without introducing user-visible UI lag on
session end. If a real adapter is observed to lag past 50 ms, raise
the constant — do not introduce a second `session_terminated` event.

Detection strategy:

- `spawn_failed`: hook `dap.listeners.before.attach` and
  `dap.listeners.before.launch` to mark "we are now expecting an
  adapter." If the spawn call (`vim.system` / `vim.fn.jobstart`) inside
  `nvim-dap` fails synchronously, `nvim-dap` logs via `utils.notify`
  and never reaches `event_initialized`. The manager detects this via
  the `init_timeout` path below; if it can additionally observe the
  failure path (e.g. via the adapter spawn callback if `nvim-dap`
  exposes one in the pinned version), it emits `spawn_failed`
  immediately rather than waiting for the timeout. Otherwise the
  spawn failure surfaces as `init_timeout` and the `text` describes
  the likely cause.
- `early_exit`: `dap.listeners.after.event_exited` fires before
  `event_initialized`. Manager checks an internal "initialized" flag
  for the session and emits `adapter_failed` rather than
  `session_terminated`.
- `init_timeout`: started by `before.attach` / `before.launch`,
  cancelled by `after.event_initialized`. Duration is taken from
  `nvim-dap`'s own `initialize_timeout_sec` (defaults to 4) plus a
  500 ms grace margin, so we do not race with `nvim-dap`'s own
  warning. **Accepted trade-off:** the user will see both `nvim-dap`'s
  own timeout warning *and* the manager's `adapter_failed` event with
  `reason = "init_timeout"`. We accept the duplication rather than
  suppress upstream — the two messages are distinguishable (the
  manager's carries the `session_id` and our diagnostic text), and
  swallowing `nvim-dap`'s notify channel would be a bigger surface
  cost than tolerating one extra notification per failure.
- `attach_error_response`: hook `dap.listeners.after.attach`. If the
  response carries an error, emit `attach_failed`.
- `connection_closed_pre_init`: `dap.listeners.after.disconnect` fires
  before `event_initialized`. Same flag check as `early_exit`.

Both events carry `text` (human-readable cause) and `data` (raw
response or exit info). Consumers in the UI render this concretely
with remediation hints; downstream proposals (e.g.
`add-investigation-surface`) gate confident claims on these never
having fired in the current session, per project.md §3.8.

### D5. Multi-session: observe all, designate one as focused

`nvim-dap` already supports parallel sessions and shifts focus on
`stopped`. The manager mirrors this exactly:

- Internal state: `sessions: table<session_id, dapper.SessionEntry>`
  keyed by session id, plus `focused_session_id: string | nil`.
- New session detection: hook `dap.listeners.before.attach` /
  `before.launch` and `after.event_initialized` to add entries. The
  manager handles parent-spawned child sessions (via `startDebugging`)
  identically to top-level sessions.
- Focus policy: the session most recently emitting `stopped` becomes
  focused. On focus shift between live sessions, emit `focus_changed`
  with `previous_session_id` set. On focused-session termination, if
  another live session exists, emit `focus_changed` naming it; if
  not, `current_session()` returns nil.
- Pull accessors return focused-session state. The event stream
  carries `session_id` on every payload so consumers that want
  non-focused-session events can match on that field.

The previous draft of this decision had a `"displaced"` termination
reason emitted whenever a new session started while another was
active. That was wrong: it lies about termination (the displaced
session was not terminated, just bookkeeping-dropped) and would fire
spuriously the first time a real user debugged anything that spawns
child sessions, including our own smoke test target. Replaced with
honest multi-session observation.

What is still deferred to a future proposal: a multi-session
*controller* (broadcast-on-step, cross-session breakpoint state,
focus policy alternatives like "stay on parent unless explicitly
switched"). The manager observes; a controller would orchestrate.

### D6. Test harness: mock adapter for unit, vscode-js-debug for one smoke test, with `dap.up`/`dap.down` coverage

Two layers:

1. **Mock adapter harness.** A pure-Lua fixture that constructs
   `nvim-dap` `Session`-shaped objects in-memory and drives their
   listener tables synthetically. Unit tests cover every event, every
   transition, the subscriber-key teardown contract, the synchronisation
   contract from D2, the focus-shift logic from D5, and each
   infrastructure-failure path from D4. These tests run in CI without
   spawning Node.
2. **`vscode-js-debug` smoke test.** One integration test launches a
   trivial Node script under `vscode-js-debug`, sets a breakpoint,
   hits it, calls `dap.up` and `dap.down`, asserts the session manager
   emitted `session_started` → `stopped` → `frame_changed` (dap.up) →
   `frame_changed` (dap.down) → `continued` → `session_terminated` in
   order with correct `thread_id` and `frame_id`. The initial pause
   does NOT emit a `frame_changed` (per D2's initial-pause exception);
   `stopped` already carries the frame id. The canary for any change
   to the `nvim-dap`-facing surface; the `dap.up`/`dap.down` step is
   what catches drift in the frame-detection strategy from D2.

Skipping either layer is rejected. The mock catches logic regressions
fast; the smoke catches "we wrote against a `nvim-dap` API that
doesn't exist anymore" regressions before downstream views bleed.

### D7. Module layout

```
lua/nvim-dapper/session/
  init.lua          -- public API: subscribe, unsubscribe, current_*, is_*
  manager.lua       -- internal state machine, listener installation
  events.lua        -- event kind constants, payload constructors
  types.lua         -- LuaCATS annotations, no runtime
tests/session/
  mock_adapter.lua  -- D6 layer 1 fixture
  manager_spec.lua  -- unit tests
  smoke_spec.lua    -- D6 layer 2 (skipped if vscode-js-debug missing
                    --  locally with a visible warning; CI runs it
                    --  unconditionally and fails on missing dep)
```

`init.lua` is the only file downstream code imports. `manager.lua`,
`events.lua`, and `types.lua` are private.

### D8. Thread focus model: sticky focus within the focused session

The proposal originally treated thread state as derived from `continued`
handling, with focus implicitly "the most recently stopped thread." That
created two problems on review: (a) the existing "Continued event clears
paused state" scenario was internally inconsistent (`is_paused() = false`
vs. `current_thread()` returning another stopped thread cannot both be
true under any single coherent model), and (b) no rule existed for
thread death, simultaneous multi-thread stop, or step-on-multithread
flicker.

This decision commits explicitly to **Model C: sticky focus**.

**Definition.** The *focused thread* of the focused session is the
conceptual subject of the current pause for downstream views (variables,
watches, inline values). Exactly zero or one thread is focused at any
time. `current_thread()` returns the focused thread id (or nil if no
thread has ever been focused, or focus was explicitly cleared). The
focused thread persists across `continued` and across `stopped` events
that fire on other threads — focus only moves when the current focus
becomes untenable.

**`is_paused()` semantics.** `is_paused()` returns true iff the focused
thread exists *and* is currently stopped. So during a step on the
focused thread (continued briefly, then stopped again), `is_paused()`
transitions false → true while `current_thread()` stays constant.
Views key UI affordances on `is_paused()`: variables view clears its
contents while running, restores them on the next stopped.

**Transition rules.**

| Trigger | Focus change | Events dispatched (in order) |
|---|---|---|
| First `stopped` for the session, naming thread `T` | Focus becomes `T` | `stopped(T)` only (no separate `thread_changed`) |
| `stopped` naming the focused thread `T` | None | `stopped(T)` |
| `stopped` naming non-focused thread `U`, focused thread `T` is still stopped | None (`T` stays focused) | `stopped(U)` only — views can render "thread U also paused" via the event payload |
| `stopped` naming non-focused thread `U`, focused thread `T` is no longer stopped | Focus moves to `U` | `stopped(U)`, then `thread_changed(thread_id=U, previous_thread_id=T)`, then `frame_changed(U's top frame)` |
| `continued` for focused thread `T` | None (focus is sticky) | `continued(T)` only |
| `continued` for non-focused thread | None | `continued(thread_id=that thread)` |
| `event_thread reason="exited"` for focused thread `T`, another thread `V` of this session is currently stopped | Focus moves to `V` | `thread_changed(thread_id=V, previous_thread_id=T)`, then `frame_changed(V's top frame)` |
| `event_thread reason="exited"` for focused thread `T`, no other thread of this session is stopped | Focus becomes nil | `thread_changed(thread_id=nil, previous_thread_id=T)` |
| `event_thread reason="exited"` for non-focused thread | None | None (informational only; no event in our kind set) |
| Session terminated | Focus becomes nil | `session_terminated` (subsumes thread clearing — no separate `thread_changed`) |

**Ordering invariant.** When a transition causes both `thread_changed`
and `frame_changed`, `thread_changed` is dispatched first. Rationale:
`frame_changed` consumers may have cached `(thread_id, frame_id)`
tuples and need to know the thread context changed *before*
reinterpreting frame state. Same synchronisation rule as D2: state is
updated before dispatch, so `current_thread()` inside the
`thread_changed` handler returns the new value.

**Step-on-multithread is the load-bearing case.** A user investigating
thread T on a multithreaded program that has thread V also stopped
expects: pressing "step" continues T, T runs briefly, T stops again,
focus is still T. Under sticky focus this is automatic — no flicker,
no transient refocus to V. Under the rejected Model A (auto-refocus on
continued), focus would briefly flip to V then back to T, and the
variables view would render two intermediate states. Sticky focus is
the only model that handles this case correctly without additional
hysteresis.

**Thread-id validation is the adapter's job.** The manager does NOT
validate thread ids against `event_thread reason="started"` payloads.
`event_thread reason="started"` is informational; not all adapters emit
it consistently (`vscode-js-debug` is unreliable). The adapter's
`stopped`, `continued`, and `event_thread reason="exited"` payloads are
treated as authoritative for thread liveness. If `stopped` arrives for
a thread the manager has never seen before, the manager accepts it.

**Reserved future hook (not implemented in this proposal).** A
forthcoming Phase 1 stack/threads view will need to push focus to a
user-selected thread (the user clicks thread V in a list and expects
focus to shift to V even though T is also stopped). The natural
extension is a public `manager.set_focused_thread(session_id, thread_id)`
that emits `thread_changed` and `frame_changed`. The current proposal
does not implement this — it is documented here so the future view's
proposal can land without re-litigating focus semantics.

**Deterministic refocus on focused-thread death.** Rule says "another
thread V of this session is currently stopped" — when *multiple* others
are stopped, we pick the lowest-numbered stopped thread id.
Deterministic, simple, no timestamp tracking required, matches what a
user reading thread lists would expect ("the first one in the list").
Future user-driven thread-pick can override.

## Risks / Trade-offs

- **Risk: event-stream shape locks downstream.** If we get the payload
  shape wrong, every later view pays the migration cost.
  → Mitigation: D1 commits to a tagged union with named fields and an
  explicit `data` escape hatch fenced off by CI lint. Downstream
  consumers are forbidden from reading `data`. Any addition to the
  kind enum is additive (existing consumers ignore unknown kinds
  gracefully — covered by a test).

- **Risk: frame-change detection (D2) depends on a hook that
  `nvim-dap` does not officially document for this purpose.** Hooking
  `after.stackTrace` is the least-bad option and may break on a
  future `nvim-dap` release.
  → Mitigation: smoke test (D6 layer 2) explicitly drives
  `dap.up`/`dap.down` and asserts `frame_changed` fires. Pinned
  minimum `nvim-dap` version, documented upgrade procedure. If the
  hook breaks, the smoke test fails before any downstream view does.

- **Risk: synchronous dispatch (D3) runs handler logic on `nvim-dap`'s
  thread.** A slow handler stalls subsequent handlers and the editor.
  → Mitigation: structural CI lint forbids blocking primitives in
  handler bodies (D3). A 50 ms wall-clock backstop catches accidental
  tight loops. The lint is the load-bearing check.

- **Risk: `nvim-dap` internals shift between releases.** The manager
  hooks listener tables and reads session fields (`stopped_thread_id`,
  `current_frame`, `threads`).
  → Mitigation: D6 layer 2 is the canary. Pinned minimum version.
  The listener tables are explicitly supported public API (per
  `:help dap-listeners`); the field reads are the riskier surface and
  are covered by smoke-test assertions, not just unit tests.

- **Risk: focus policy in D5 may not match every adapter's intent.**
  Some users debugging client+server may want focus to stay on the
  driver unless explicitly switched.
  → Mitigation: this is matching `nvim-dap`'s own behaviour, so we
  inherit whatever consensus the upstream community has converged on.
  A future multi-session controller proposal can introduce
  per-session focus pinning if a real use case appears.

- **Trade-off: no replay buffer.** A view mounting mid-session sees
  current state via pull accessors but not the *history* of events.
  This is intentional — replay is unbounded growth, and project.md
  §3.4 forbids unbounded structures. Views needing history must
  request it from the Phase 2 tool surface, which is bounded per call.

## Migration Plan

Not applicable — this is the first capability in the project. There
is no prior session-state code to migrate from. After landing:

- Phase 1 view proposals (`add-main-panel`, `add-variables-view`,
  etc.) reference this capability in their proposals and depend on it
  in their tasks.
- A CI lint rejects any later code that imports `dap.listeners.*` or
  reads `event.data` directly from outside the session module (spec:
  "Downstream isolation enforced by CI").

## Open Questions

None blocking. The proposal's three open questions are resolved:

- **Event API shape:** D1 (typed dispatcher with subscriber-keyed
  handlers).
- **`current_frame()` shape and detection:** D2 (push *and* pull, with
  a synchronisation contract; primary hook `after.stackTrace` plus
  backup checks on `stopped`/`continued`; smoke-tested via
  `dap.up`/`dap.down`).
- **Testing:** D6 (mock harness + one `vscode-js-debug` smoke test
  including `dap.up`/`dap.down`, both required).

Deferred to follow-up proposals (named so they are not lost):

- `attach_and_pause_at` atomic primitive — its own Phase 2 proposal.
- Multi-session *controller* (focus pinning, broadcast policies,
  cross-session breakpoint sync) — its own proposal once a real
  use case appears. The current manager handles observation only.
- Bounded event history for the agent tool surface — owned by the
  Phase 2 tool registry proposal, not this one.
