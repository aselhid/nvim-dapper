## 1. Module skeleton

- [x] 1.1 Create directory layout `lua/nvim-dapper/session/` with empty
      `init.lua`, `manager.lua`, `events.lua`, `types.lua` (per design D7)
- [x] 1.2 Add LuaCATS annotations in `types.lua` for `dapper.SessionEvent`
      (with fields `kind`, `session_id`, `thread_id`, `frame_id`,
      `previous_session_id`, `previous_thread_id`, `reason`, `text`,
      `data` per design D1), `dapper.SessionEventKind`, `dapper.Frame`,
      `dapper.Thread`, `dapper.SessionId`, `dapper.SessionEntry`
- [x] 1.3 Define event-kind string constants in `events.lua` and the
      payload constructor `events.make(kind, fields)` that validates the
      kind against the constant set (per spec "Typed event stream"). Kind
      set: `session_started`, `session_terminated`, `stopped`, `continued`,
      `thread_changed`, `frame_changed`, `focus_changed`, `output`,
      `adapter_failed`, `attach_failed`
- [x] 1.4 Wire `init.lua` to re-export only the public API: `subscribe`,
      `unsubscribe`, `current_session`, `current_thread`, `current_frame`,
      `is_paused`, `is_running` — nothing else
- [x] 1.5 Declare `nvim-dap` as a required dependency in plugin docs and
      pin a minimum version known to expose the listener hooks this
      module relies on (`after.stackTrace`, `after.event_exited`,
      `after.event_terminated`, `after.disconnect`, `after.attach`,
      `before.attach`, `before.launch`). Document the pinned version in
      the README and reference it in the smoke test's failure message
      so upgrade-induced breakage is easy to diagnose (per design D6
      risk note)

## 2. Internal state machine

- [x] 2.1 Implement private state in `manager.lua`:
      `sessions: table<session_id, dapper.SessionEntry>` (each entry
      holds `focused_thread_id` (sticky, per design D8), `frame_id`,
      `last_frame_id_seen`, `stopped_threads: set<thread_id>` (the
      thread-liveness map for stopped/continued bookkeeping),
      `initialized` flag, `terminated_paths` set),
      `focused_session_id`, `subscribers` (table keyed by
      `subscriber_id` → list of handlers)
- [x] 2.2 Implement `current_session()`, `current_thread()`,
      `current_frame()`, `is_paused()`, `is_running()` reading from
      the focused session's entry. `current_thread()` returns the
      sticky `focused_thread_id`. `is_paused()` returns true iff
      `focused_thread_id` is non-nil AND
      `stopped_threads[focused_thread_id]` is true. `current_frame()`
      returns nil whenever `is_paused()` is false (per design D8 and
      spec "Synchronous pull accessors")
- [x] 2.3 Implement `subscribe(subscriber_id, handler)` and
      `unsubscribe(subscriber_id)` with atomic per-`subscriber_id`
      teardown (per spec "Subscriber-keyed subscriptions"). Both
      functions accept the `subscriber_id` as a non-empty string and
      MUST validate that — empty strings or non-string types are a
      programmer error
- [x] 2.4 Implement `dispatch(event)` that updates internal state FIRST,
      then iterates subscribers in registration order, wrapping each
      handler in `pcall` and routing errors through `vim.notify` with
      the owning `subscriber_id` (per design D2 + D3)
- [x] 2.5 Add a guard in `dispatch` that rejects unknown event kinds
      with a logged error and no dispatch (per spec scenario "Unknown
      event kinds are not introduced silently")
- [x] 2.6 Implement focus-shift logic: when `stopped` is about to be
      dispatched for a session other than the currently focused one,
      update `focused_session_id` first, then dispatch `stopped`, then
      dispatch `focus_changed` with `previous_session_id` set (per spec
      "Focus shifts on stopped in another session"). On focused-session
      termination with another live session remaining, dispatch
      `session_terminated`, then update `focused_session_id` to the
      remaining session, then dispatch `focus_changed` (per spec "Focus
      shifts on termination of the focused session")

## 3. nvim-dap listener installation

- [x] 3.1 Install listeners on `dap.listeners.after.event_initialized`
      (mark session initialized, emit `session_started` if not already
      emitted for this session id), `event_terminated` (record
      `terminated_paths.terminated = true`, dedupe with
      `event_exited`), `event_exited` (record
      `terminated_paths.exited = true` plus exit code, dedupe with
      `event_terminated`), `event_stopped` (emit `stopped`),
      `event_continued` (emit `continued`), `event_thread` (handled
      per design D8 — `reason = "started"` is informational and
      ignored; `reason = "exited"` for the focused thread triggers
      sticky-focus refocus per task 3.4b; `reason = "exited"` for
      non-focused threads updates `stopped_threads` only and emits
      no events), `event_output` (emit `output`). The dedupe rule: when the first
      of `event_terminated`/`event_exited` arrives, schedule the
      `session_terminated` dispatch via `vim.defer_fn(_, 50)` (50 ms,
      per design D4). If the second event arrives inside the window,
      fold its data into the pending dispatch and set
      `reason = "exited+terminated"`. If only one arrives, fire at the
      deadline with `reason = "exited"` or `"terminated"`. Cancel the
      timer if the manager is torn down before it fires (per spec
      "Termination is idempotent across exited and terminated")
- [x] 3.2 Hook `dap.listeners.after.disconnect` to detect session
      termination paths missed by `event_terminated`/`event_exited`,
      feeding into the same dedupe path from 3.1
- [x] 3.3 Implement `frame_changed` detection per design D2: primary
      hook is `dap.listeners.after.stackTrace`. On each invocation,
      read `session.current_frame` from the originating session, compare
      its `id` to that session's `last_frame_id_seen`, and emit
      `frame_changed` if it differs. As a backup, perform the same
      check immediately *after* dispatching `stopped` and `continued`
      (NOT before — canonical order is `stopped → frame_changed`).
      Skip the backup check on the very first observation for a session
      (when `last_frame_id_seen` is nil): the `stopped` event already
      carries the frame id, and a redundant `frame_changed` for it
      would only confuse downstream views. Record the new frame id as
      `last_frame_id_seen` at the moment `stopped` is dispatched (per
      spec scenario "Initial pause does not emit a redundant
      frame_changed"). The chosen minimum `nvim-dap` version (per task
      1.5) is the version against which this hook strategy has been
      verified; record the verified commit hash in a comment at the
      hook site so future readers know what was tested
- [x] 3.4 Implement `stopped` handling per design D8 (sticky focus).
      For the originating session: add the stopping thread id to
      `stopped_threads`. If `focused_thread_id` is nil → set
      `focused_thread_id` to the stopping thread, record its
      `frame_id` and `last_frame_id_seen`, dispatch `stopped` only
      (no separate `thread_changed`). If the stopping thread IS the
      focused thread → record `frame_id`, dispatch `stopped` only. If
      the stopping thread is NOT focused AND the focused thread is
      still in `stopped_threads` → dispatch `stopped` only (focus
      stays). If the stopping thread is NOT focused AND the focused
      thread is NOT in `stopped_threads` → set `focused_thread_id` to
      the stopping thread, record `frame_id` and `last_frame_id_seen`,
      then dispatch in order: `stopped`, `thread_changed`
      (`previous_thread_id` = old focus), `frame_changed` (per spec
      "Focused thread tracking")
- [x] 3.4a Implement `continued`-state update per design D8 (sticky
      focus). Remove the continued thread id from `stopped_threads`.
      If the continued thread IS the focused thread → clear
      `frame_id` and `last_frame_id_seen` for that session, but DO
      NOT change `focused_thread_id` (focus is sticky). Dispatch
      `continued` only. `current_thread()` continues to return the
      same id; `is_paused()` becomes false synchronously inside the
      event; `current_frame()` returns nil. If the continued thread
      is NOT the focused thread → dispatch `continued` only; no state
      change to `focused_thread_id`, `frame_id`, or
      `last_frame_id_seen` (per spec scenario "Continued event for
      the focused thread is dispatched with sticky focus" and
      "Step-on-multithread does not flicker focus")
- [x] 3.4b Implement `event_thread reason="exited"` handling per
      design D8. Remove the dying thread from `stopped_threads`. If
      the dying thread is NOT the focused thread → no events
      dispatched (per spec "Non-focused thread death is silent"). If
      the dying thread IS the focused thread:
      - if `stopped_threads` is non-empty → set `focused_thread_id`
        to `min(stopped_threads)` (deterministic refocus per design
        D8), record the new thread's `frame_id` and
        `last_frame_id_seen` (read from the session's per-thread
        frame state if available; otherwise leave nil and let the
        next `after.stackTrace` populate it), then dispatch
        `thread_changed` (`previous_thread_id` = dead thread), then
        `frame_changed` if a non-nil frame was recorded;
      - if `stopped_threads` is empty → set `focused_thread_id` to
        nil, clear `frame_id` and `last_frame_id_seen`, dispatch
        `thread_changed` with `thread_id = nil` and
        `previous_thread_id` = dead thread (per spec "Focused
        thread death with another stopped thread" and "Focused
        thread death with no other stopped thread")
- [x] 3.5 Implement `adapter_failed` detection covering each `reason`
      from design D4:
      - `spawn_failed`: if `nvim-dap` exposes a synchronous spawn-
        failure callback in the pinned version, hook it; otherwise the
        spawn failure surfaces via `init_timeout` and the `text`
        describes the likely cause
      - `early_exit`: `after.event_exited` arrives before
        `after.event_initialized` (check session entry's `initialized`
        flag)
      - `init_timeout`: start timer on `before.attach`/`before.launch`,
        cancel on `after.event_initialized`, fire on expiry; duration
        from `nvim-dap`'s `initialize_timeout_sec` plus 500 ms grace so
        the manager's warning does not race with `nvim-dap`'s own
- [x] 3.6 Implement `attach_failed` detection covering each `reason`
      from design D4:
      - `attach_error_response`: hook `dap.listeners.after.attach`;
        if the response payload carries an error, emit
      - `connection_closed_pre_init`: `after.disconnect` fires before
        `after.event_initialized` (check `initialized` flag)
- [x] 3.7 Populate `session_id` on every emitted event by reading the
      session identity that `nvim-dap` exposes on the session object.
      For listeners that receive `(session, body)` arguments, derive
      `session_id` from `session`; for timer-driven failure paths,
      track the expected session id from `before.attach`/`before.launch`
      (per spec "Session identity and focus tracking")
- [x] 3.8 Implement child-session observation: when a new session
      starts (detected via `before.attach`/`before.launch` followed by
      `after.event_initialized`) while another is still active, add
      an entry to `sessions` and emit `session_started` for the new
      session id. Do NOT emit `session_terminated` for any existing
      session. Focus only shifts on `stopped` (per spec "Child session
      via startDebugging is observed, not displaced")

## 4. Mock adapter test harness (D6 layer 1)

- [x] 4.1 Create `tests/session/mock_adapter.lua` that constructs
      `nvim-dap` `Session`-shaped tables in memory (multiple, keyed by
      synthetic session id) and exposes helpers to synthetically fire
      each `event_*` listener and `request` response listener
      (specifically `stackTrace`, `attach`, `disconnect`)
- [x] 4.2 Provide harness helpers: `start_session(id)`,
      `init_session(id)`, `stop_at(id, thread, frame)`,
      `continue(id, thread)`, `thread_started(id, thread)` (emits
      `event_thread reason="started"`), `thread_exited(id, thread)`
      (emits `event_thread reason="exited"`), `move_frame(id, frame)`
      (simulates `dap.up`/`dap.down` by mutating
      `session.current_frame` then firing the `stackTrace` listener),
      `terminate(id, reason)`, `exit(id, code)`, `disconnect(id)`,
      `output(id, category, text)`, `adapter_spawn_fail(text)`,
      `attach_error_response(id, text)`,
      `start_child_session(parent_id, child_id)`. The harness MUST
      track per-thread stopped state so that `continue`/`thread_exited`
      reflect a coherent `threads[id].stopped` map for the manager to
      read
- [x] 4.3 Add a helper that records every dispatched event in order so
      tests can assert sequences, and a helper that resets manager
      state between tests so leak detection across tests is reliable

## 5. Unit tests (`tests/session/manager_spec.lua`)

- [x] 5.1 Test session lifecycle ordering: `session_started` →
      `stopped` → `continued` → `session_terminated` (spec scenario
      "Session lifecycle events fire in order"). Assert no
      `frame_changed` event is dispatched between `stopped` and
      `continued` if no `dap.up`/`dap.down` and no further
      `after.stackTrace` invocation occurs (per spec scenario
      "Initial pause does not emit a redundant frame_changed")
- [x] 5.2 Test `stopped` event payload carries `thread_id`, `frame_id`,
      and a non-nil `reason`
- [x] 5.3 Test `output` event payload carries `text` and `reason`
      (category)
- [x] 5.4 Test mid-session pull: simulate `stopped`, then read
      `is_paused()` and `current_frame()` — must reflect the stopped
      state
- [x] 5.5 Test "no active session" pull: accessors return nil/false
      when no session is running
- [x] 5.6 Test push+pull synchronisation (D2): handler subscribed to
      `frame_changed` calls `current_frame()` synchronously and
      observes the new frame
- [x] 5.7 Test push+pull synchronisation: handler subscribed to
      `session_terminated` observes `current_session()` reflecting
      either nil (if no other live session) or the next focused
      session id (if focus shifted) — both branches covered
- [x] 5.8 Test `continued` for focused thread (sticky focus): handler
      subscribed to `continued` synchronously observes
      `is_paused() == false` and `current_frame() == nil`, but
      `current_thread()` continues to return the previously-focused
      thread id (per spec scenario "Continued event for the focused
      thread is dispatched with sticky focus")
- [x] 5.9 Test step-on-multithread does not flicker focus: with
      threads `T` (focused, stopped) and `V` (also stopped), simulate
      `continue(T)` then `stop_at(T, frame)`. Assert event sequence is
      exactly `continued(T)`, `stopped(T)` — NO `thread_changed`
      between or after — and `current_thread()` returns `T`
      throughout (per spec scenario "Step-on-multithread does not
      flicker focus")
- [x] 5.9a Test stopped on non-focused thread while focused still
      stopped: with threads `T` (focused, stopped) and `U` (running),
      simulate `stop_at(U, frame_u)`. Assert exactly one event fires
      (`stopped` with `thread_id = U`), no `thread_changed`, and
      `current_thread()` still returns `T` (per spec scenario
      "Stopped on a non-focused thread while focused thread still
      stopped")
- [x] 5.9b Test stopped on non-focused thread after focused continued:
      with `T` focused and stopped, simulate `continue(T)` (focus
      stays sticky on `T`, `is_paused()` becomes false), then
      `stop_at(U, frame_u)`. Assert event sequence is `continued(T)`,
      `stopped(U)`, `thread_changed(thread_id=U,
      previous_thread_id=T)`, `frame_changed(frame_u)`. Inside the
      `thread_changed` handler, `current_thread()` returns `U` (per
      spec scenario "Stopped on a non-focused thread while focused
      thread is no longer stopped")
- [x] 5.9c Test focused-thread death with another stopped: with `T`
      focused (stopped) and `V` also stopped, simulate
      `thread_exited(T)`. Assert event sequence is
      `thread_changed(thread_id=V, previous_thread_id=T)` then
      `frame_changed(V's frame)`. `current_thread()` returns `V`.
      Verify `thread_changed` strictly precedes `frame_changed` (per
      spec scenarios "Focused thread death with another stopped
      thread" and "thread_changed precedes frame_changed when both
      fire")
- [x] 5.9d Test focused-thread death with no other stopped: with only
      `T` focused (stopped), simulate `thread_exited(T)`. Assert
      `thread_changed(thread_id=nil, previous_thread_id=T)` is
      dispatched, no `frame_changed` fires, `current_thread()` returns
      nil (per spec scenario "Focused thread death with no other
      stopped thread")
- [x] 5.9e Test non-focused thread death is silent: with `T` focused
      and `V` running, simulate `thread_exited(V)`. Assert no
      `thread_changed` and no `frame_changed` fire (per spec
      scenario "Non-focused thread death is silent")
- [x] 5.9f Test deterministic refocus: with `T` focused (stopped) and
      threads `5` and `2` both stopped, simulate `thread_exited(T)`.
      Assert focus moves to thread `2` (lowest-numbered stopped
      thread), per spec scenario "Deterministic refocus on multiple
      stopped candidates"
- [x] 5.9g Test stopped on unannounced thread is accepted: simulate
      `stop_at(99, frame)` without any prior `thread_started(99)`.
      Assert `stopped` is dispatched normally and thread `99` is
      treated as live (per spec scenario "Manager accepts stopped for
      an unannounced thread")
- [x] 5.9h Test first stopped sets focus without separate
      thread_changed: empty session state, simulate
      `stop_at(T, frame)`. Assert exactly `stopped(T)` is dispatched;
      no `thread_changed` event fires for the initial focus
      acquisition (per spec scenario "First stopped sets focused
      thread without separate thread_changed")
- [x] 5.10 Test subscriber-key teardown: subscribe two handlers under
      one `subscriber_id`, unsubscribe it, fire event — neither runs
- [x] 5.11 Test cross-subscriber isolation: unsubscribing one
      `subscriber_id` leaves handlers under other ids intact
- [x] 5.12 Test mount/unmount cycle: subscribe + unsubscribe 100×
      under the same `subscriber_id`, then one event invokes the
      latest handler exactly once (no leaks)
- [x] 5.13 Test per-subscriber error isolation: erroring handler does
      not block the next; logged error mentions the owning
      `subscriber_id`
- [x] 5.13a Test mid-dispatch subscribe: handler invoked during a
      `stopped` dispatch calls `subscribe("late-joiner", h)`; assert
      `h` is NOT called for the in-flight `stopped` event but IS
      called for the next dispatched event (per spec scenario
      "Handler subscribed during dispatch is not invoked for the
      in-flight event")
- [x] 5.13b Test mid-dispatch unsubscribe-self: handler under
      `subscriber_id = "one-shot"` calls `unsubscribe("one-shot")`
      during its own invocation; remaining handlers for the in-flight
      event still run; the same handler is not invoked again on the
      next event (per spec scenario "Handler unsubscribes itself
      during dispatch")
- [x] 5.14 Test unknown event kinds are rejected (programmer error
      path)
- [x] 5.15 Test `adapter_failed` reasons individually: simulate
      `spawn_failed` (if hookable in pinned version), `early_exit`
      (exit before init), `init_timeout` (no init within deadline) —
      each emits `adapter_failed` with the correct `reason`; no
      `session_started` is emitted in any case
- [x] 5.16 Test `attach_failed` reasons individually:
      `attach_error_response` and `connection_closed_pre_init` —
      each emits `attach_failed` with the correct `reason`
- [x] 5.17 Test termination dedupe (50 ms window per design D4):
      simulate `event_exited` then `event_terminated` for the same
      session within 50 ms — exactly one `session_terminated` event is
      emitted with `reason = "exited+terminated"`. Repeat with the
      events reversed. Repeat with only one arriving and the timer
      expiring — `reason` is `"exited"` or `"terminated"` respectively.
      Use the harness's deterministic timer-stub rather than real
      wall-clock waits so the test is fast and stable
      (per spec "Termination is idempotent")
- [x] 5.18 Test child-session observation: start parent session,
      simulate `startDebugging` producing a child session, assert
      `session_started` is emitted for the child with the child's
      session id, no `session_terminated` for the parent (per spec
      "Child session via startDebugging is observed, not displaced")
- [x] 5.19 Test focus shift on `stopped`: with two live sessions A
      (focused) and B, simulate `stopped` on B. Assert event order:
      `stopped` (with `session_id = B`), then `focus_changed` (with
      `session_id = B`, `previous_session_id = A`). After dispatch,
      `current_session()` returns B
- [x] 5.20 Test focus shift on termination of focused session: with
      two live sessions A (focused) and B, terminate A. Assert event
      order: `session_terminated` (`session_id = A`), then
      `focus_changed` (`session_id = B`, `previous_session_id = A`).
      `current_session()` returns B
- [x] 5.21 Test no focus shift on `stopped` in the already-focused
      session: no `focus_changed` event fires
- [x] 5.22 Test `frame_changed` on `dap.up`/`dap.down`: drive the
      harness's `move_frame` (which mutates `current_frame` and fires
      the `after.stackTrace` listener), assert `frame_changed` fires
      with the new `frame_id`. Repeat with a no-op `stackTrace` firing
      that does not change the frame — no `frame_changed` is emitted.
      Additionally test the initial-pause exception: simulate `stopped`
      followed by an `after.stackTrace` callback for the same frame id
      that `stopped` carried — exactly one frame-related event fires
      (the `stopped`), not two
- [x] 5.23 Test that the manager creates zero buffers, windows, and
      `nvim_create_namespace` calls during a full lifecycle. Implement
      by snapshotting `nvim_list_bufs()` length and stubbing
      `vim.api.nvim_create_namespace` to count calls (spec scenario
      "No buffer creation")
- [x] 5.24 Test that `stopped` does not trigger any DAP request (no
      `stackTrace`, `scopes`, `variables`) — verify by asserting the
      mock session's `request` method is never called by the manager
- [x] 5.25 Wall-clock backstop: each handler completes under 50 ms
      under the mock harness in CI (per design D3). This is a sanity
      backstop, not a precision check; the structural lint (task 7.4)
      is the load-bearing enforcement

## 6. vscode-js-debug smoke test (D6 layer 2)

- [x] 6.1 Add `tests/session/smoke_spec.lua` that launches a trivial
      Node script via `vscode-js-debug`
- [x] 6.2 Set a breakpoint, wait for `stopped`. Then drive `dap.up()`
      and `dap.down()` and assert that `frame_changed` events fire
      with the correct `frame_id` matching `dap.session().current_frame.id`
      after each call. Then continue and terminate. Assert the
      dispatched event sequence is exactly `session_started` →
      `stopped` → `frame_changed` (dap.up) → `frame_changed` (dap.down)
      → `continued` → `session_terminated`, with non-nil `thread_id`
      and `frame_id` on `stopped`. Explicitly assert that NO
      `frame_changed` event fires between `session_started` and the
      first `dap.up()` (per spec scenario "Initial pause does not
      emit a redundant frame_changed" and design D2)
- [x] 6.3 Locally: skip with a visible warning if `vscode-js-debug` is
      not installed. CI: run unconditionally, fail on missing
      dependency. The failure message names the pinned `nvim-dap`
      version this test was last verified against (per task 1.5) so
      upgrade-induced regressions are immediately diagnosable

## 7. CI enforcement

- [x] 7.1 Add a CI step that scans for `dap.listeners` and `dap.session`
      references under `lua/nvim-dapper/` (excluding
      `lua/nvim-dapper/session/`) and fails on any match.
      Implementation note: a naive `grep -rE 'dap\.listeners|dap\.session'`
      will false-positive on inline comments mentioning the rule and
      on docstrings. Strip comments before matching, or implement as a
      luacheck custom rule; if starting with grep, exclude lines
      beginning with `--`. Document the mechanism in
      `docs/contributing.md` (per spec "Downstream isolation enforced
      by CI")
- [x] 7.2 Add a CI step that scans for reads of `event.data` (the
      escape-hatch field) in any file under `lua/nvim-dapper/`
      outside `lua/nvim-dapper/session/`. Same comment-handling
      caveat as 7.1; same recommended path (luacheck custom rule once
      false positives appear)
- [x] 7.3 Add a CI step that runs the unit tests under plenary
- [x] 7.4 Add a CI step that scans handler subscriptions (calls to
      `manager.subscribe(...)`) and, for each handler-body function
      literal, rejects any of: `vim.fn.system`, `vim.fn.systemlist`,
      `vim.wait` with a non-zero timeout argument, `io.read`,
      `io.popen`. Implementation note: this lint is intentionally
      shallow — it inspects only the syntactic body of the literal,
      not helper functions called from it (per design D3 known
      limitation). Document this in `docs/contributing.md` along with
      the contributor convention "do not call blocking primitives
      from any function reachable from a session-manager handler"
      (per spec "Handlers must not block the main thread")
- [x] 7.5 Add a CI step that runs the `vscode-js-debug` smoke test
      (per task 6.3)

## 8. Documentation and downstream contract

- [x] 8.1 Document the public API in `lua/nvim-dapper/session/init.lua`
      with LuaCATS — every exported function annotated, every event
      kind enumerated, the focus model explained, the `data` field
      flagged as escape-hatch-only
- [x] 8.2 Add a section to the project README (or create
      `docs/session-manager.md` if README does not exist yet)
      describing: what the manager is, how to subscribe, the event
      payload shape, the focus model and `focus_changed` semantics,
      and the rules that downstream code MUST NOT touch
      `dap.listeners.*` directly or read `event.data` (both CI-
      enforced per tasks 7.1 and 7.2)
- [x] 8.3 Add a contributor-facing note that future Phase 1 view
      proposals depend on this capability and reference its spec by
      name. Include a short worked example: a view subscribing on
      mount, unsubscribing on unmount, and using pull accessors for
      initial render

## 9. Acceptance gates

- [x] 9.1 All unit tests pass under plenary
- [x] 9.2 The `vscode-js-debug` smoke test passes in CI, including
      the `dap.up`/`dap.down` `frame_changed` assertions
- [x] 9.3 CI lints from §7 all pass: no `dap.listeners`/`dap.session`
      references outside the session module, no `event.data` reads
      outside the session module, no blocking primitives in handler
      bodies
- [x] 9.4 Manual review against project.md §3.3 (no silent failure —
      every failure path emits an event with a specific `reason`),
      §3.4 (no eager fetching — `stopped` triggers zero DAP requests),
      §5 (no UI primitives introduced) — all pass
