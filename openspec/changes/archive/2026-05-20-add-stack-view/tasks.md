## 1. Scaffolding & lint surface

- [x] 1.1 Create `lua/nvim-dapper/views/stack/` with `init.lua`,
  `tree.lua` (thread/frame data + render), `fetch.lua` (request
  scheduler + generation counter), and `actions.lua` (named-action
  registry). The view requires
  `nvim-dapper.views.conventions` for the shared
  conventions surface; no local conventions module is created.
- [x] 1.2 Create `tests/views/stack/` test directory; reuse the
  shared `tests/helpers/dap_stub.lua` to stub
  `require("dap").session():request("stackTrace", ...)` with
  injectable responses and call-count counters.
- [x] 1.3 Add the stack-view CI lint rules (no `nvim_open_win`,
  `nvim_create_buf`, `nvim_win_set_buf`, `nvim_create_namespace`,
  `vim.keymap.set`, `nvim_buf_set_keymap`, `nvim_set_keymap`,
  `:split`, `:vsplit` in the view directory; no
  `DapperStack*`-prefixed highlight groups; no local shadowing of
  `tree`/`actions`/`empty_states`/`loading`/`jump_to_source`/`retry`
  conventions fields). Existing window/namespace rules already
  cover the view directory; this task adds the highlight-prefix
  and conventions-shadow rules.
- [x] 1.4 Add a `docs/contributing.md` entry reserving subscriber
  id `"stack-view"`, extmark concern `"stack-view"`, filetype
  `dapper-stack`, and the eight named actions (`expand`,
  `collapse`, `expand-all-children`, `collapse-all-children`,
  `jump-to-source`, `retry`, `load-more`, `jump-to-frame`).

## 2. Session-manager delta: focus_frame and internal after.stackTrace listener

- [x] 2.1 Register an `after.stackTrace` listener on `dap.listeners`
  inside the manager (in `lua/nvim-dapper/session/`) under the
  existing `LISTENER_KEY` (`"nvim-dapper-session-manager"`); do
  not introduce a second listener-key namespace. The listener
  reads the response's `threadId` (from the request args) and the
  returned frame ids, and updates the manager's per-thread known-
  frame table. The listener dispatches no event, issues no DAP
  request, creates no buffer, and calls no `nvim_create_namespace`.
- [x] 2.2 Add `session.focus_frame(frame_id)` to the session manager
  module: validates `frame_id` is non-nil and present in the
  focused thread's known-frame set (populated by the listener in
  2.1); raises otherwise; returns silently if `frame_id` equals
  the current focused frame.
- [x] 2.3 In `focus_frame`, mutate the manager's focused-frame
  state BEFORE dispatching (per the existing "Push and pull are
  synchronised" requirement).
- [x] 2.4 In `focus_frame`, dispatch exactly one `frame_changed`
  event whose `session_id` matches `current_session()`, `thread_id`
  matches `current_thread()`, and `frame_id` is the supplied value.
- [x] 2.5 Clear the per-thread known-frame entry when the manager
  dispatches `thread_changed` away from that thread (so a stale
  set cannot satisfy a `focus_frame` validation against the wrong
  thread). Clear ALL known-frame entries on `session_terminated`
  for the focused session.
- [x] 2.6 Test: a `stackTrace` response observed by the listener
  populates the known-frame set for its `threadId`; no event is
  dispatched as a side-effect.
- [x] 2.7 Test: `focus_frame` mutates state, dispatches exactly one
  `frame_changed`, and a handler reading `current_frame()`
  synchronously sees the new value.
- [x] 2.8 Test: `focus_frame` with an unobserved id raises and
  emits no event.
- [x] 2.9 Test: `focus_frame(nil)` raises and emits no event.
- [x] 2.10 Test: `focus_frame` on the already-focused frame is a
  no-op.
- [x] 2.11 Test: `thread_changed` clears the previous thread's
  known-frame set (a subsequent `focus_frame` against a previously
  valid id for that thread raises).
- [x] 2.12 Test: `session_terminated` clears every per-thread
  known-frame set the manager held for that session.
- [x] 2.13 Test: the listener and `focus_frame` together issue zero
  DAP requests, create zero buffers, and call
  `nvim_create_namespace` zero times.

## 3. Named-action surface

- [x] 3.1 Implement `view.action(name, handler)` registry and
  `view.dispatch(name, ctx)` invoker in `actions.lua`.
- [x] 3.2 Register the eight actions at module setup: `expand`,
  `collapse`, `expand-all-children`, `collapse-all-children`,
  `jump-to-source`, `retry`, `load-more`, `jump-to-frame`.
- [x] 3.3 Test: `view.list_actions()` returns exactly those eight
  names after `setup({})`.
- [x] 3.4 Test: `view.dispatch("nope", ctx)` raises a clear error.
- [x] 3.5 Test: the view installs zero keymaps after mount and
  focus.

## 4. Panel registration & lifecycle

- [x] 4.1 Register the view with `panel.register_view` in
  `init.setup`: `id = "stack"`, `name = "Stack"`, all five
  lifecycle callbacks.
- [x] 4.2 Implement `on_mount`: allocate the pool namespace, then
  probe session state via accessors and: if a session is active
  with a paused focused thread, schedule an initial `stackTrace`
  fetch on the next `vim.schedule` tick; if active but running,
  render `session-pending`; otherwise render `no-session`.
- [x] 4.3 Implement `on_unmount`: unsubscribe from the session
  manager, release pool namespace handle, clear tree state.
- [x] 4.4 Implement `on_focus`: store the previously focused source
  window candidate (if it qualifies); install the
  `CursorMoved`/`WinScrolled` debounced listeners for the
  window-of-interest recompute.
- [x] 4.5 Implement `on_blur`: detach the
  `CursorMoved`/`WinScrolled` listeners.
- [x] 4.6 Test: `setup` registers the view without issuing any DAP
  request, creating any buffer, or calling
  `nvim_create_namespace`.
- [x] 4.7 Test: first mount calls
  `extmark_pool.concern("stack-view")` exactly once.
- [x] 4.8 Test: unmount unsubscribes the `"stack-view"` subscriber
  id.
- [x] 4.9 Test: mounting while paused issues exactly one
  `stackTrace` request on the next `vim.schedule` tick.
- [x] 4.10 Test: mounting while running renders `session-pending`,
  issues zero requests, and issues `stackTrace` on the first
  subsequent `stopped`.
- [x] 4.11 Test: mounting with no active session renders
  `no-session` and issues zero requests.

## 5. Session-event handler

- [x] 5.1 Subscribe to the session manager with subscriber id
  `"stack-view"` at first mount; unsubscribe at unmount.
- [x] 5.2 In `on_session_event`, handle exactly `stopped`,
  `frame_changed`, `thread_changed`, `continued`,
  `session_terminated` (the canonical name in
  `lua/nvim-dapper/session/events.lua`; the spec previously used
  `terminated` in error); ignore all other event kinds.
- [x] 5.3 Schedule DAP requests via `vim.schedule`. All session
  state reads (focused session/thread/frame, active status) MUST
  go through the session-manager pull accessors — never through
  `event.data`.
- [x] 5.4 Implement the monotonic generation counter; increment on
  every handled event; stamp requests at issue time; drop
  stale-generation responses.
- [x] 5.5 Test: `stopped` for the focused thread triggers exactly
  one `stackTrace` request with `startFrame = 0`,
  `levels = eager_window`.
- [x] 5.6 Test: `stopped` for a non-focused thread renders a
  collapsed thread row and issues zero `stackTrace` requests.
- [x] 5.7 Test: `thread_changed` re-fetches for the new focused
  thread; the previous thread's row collapses.
- [x] 5.8 Test: `frame_changed` to an in-page frame re-emphasises
  without refetching (zero `stackTrace` requests issued).
- [x] 5.8a Test: `frame_changed` to a frame beyond the rendered
  page issues zero `stackTrace` requests AND drops focused-frame
  emphasis from rendered rows.
- [x] 5.9 Test: `continued` greys the tree without issuing
  requests.
- [x] 5.10 Test: `session_terminated` clears the tree and renders
  the `no-session` empty state.
- [x] 5.11 Test: `output`, `session_started`, `focus_changed`,
  `adapter_failed`, `attach_failed` are no-ops for this view.
- [x] 5.12 Test: stale responses from a previous generation are
  dropped without mutating tree state.
- [x] 5.13 Test: a burst of five `stopped` events keeps the loading
  placeholder visible continuously; only the response for the most
  recent generation produces the final render.
- [x] 5.14 Test (lint-level): grep against the view source confirms
  zero reads of `event.data`; session-manager isolation lint
  passes for the stack-view directory.

## 6. Fetch scheduler & lazy policy

- [x] 6.1 Implement a serial fetch queue: at most one
  `stackTrace` request in flight at a time; pending requests drain
  FIFO on response or failure.
- [x] 6.2 Implement the window-of-interest computation: union of
  panel-window visible rows and `lookahead` rows around the cursor.
- [x] 6.3 Recompute the window on a `debounce_ms`-debounced
  trailing edge triggered by `CursorMoved`, `WinScrolled`, and
  post-render.
- [x] 6.4 Test: collapsed thread rows are not auto-fetched on
  `stopped`.
- [x] 6.5 Test: `expand` on a collapsed thread row issues exactly
  one `stackTrace` request for it.
- [x] 6.6 Test: lookahead does not auto-expand thread rows (no
  request issued when a collapsed thread row enters the window).
- [x] 6.7 Test: with two thread expansions triggered in rapid
  succession, at most one `stackTrace` request is in flight at any
  time.

## 7. Paging for deep stacks

- [x] 7.1 On a `stackTrace` response that does not exhaust the
  thread's `totalFrames` (or returns a full page when unknown),
  append a synthetic "Load more (<n> remaining)" row.
- [x] 7.2 Implement the `load-more` action: issue one `stackTrace`
  request with `startFrame = <next offset>`,
  `levels = page_size`; append results in order; update the
  load-more row; remove it when the final page completes.
- [x] 7.3 Test: first page of 20 of 200 frames renders 20 rows plus
  one "Load more (180 remaining)" row; no extra request.
- [x] 7.4 Test: `load-more` issues exactly one paged `stackTrace`
  request; the row updates correctly.
- [x] 7.5 Test: final page removes the load-more row.
- [x] 7.6 Test: `totalFrames` absent and response is a full page
  renders an optimistic "Load more (?)" row.

## 8. Tree rendering

- [x] 8.1 Implement the tree-data model: per-thread frame list,
  per-thread expansion flag, per-thread "is focused" flag,
  per-thread observed frame ids.
- [x] 8.2 Implement the renderer: one row per visible thread, one
  row per visible frame, with `▸`/`▾` markers from
  `conventions.tree` and indent step from `conventions.tree`.
  Frame rows render `name`, `source.path` (basename), and `line`
  using `DapperVariablesName` and `DapperVariablesMeta`.
- [x] 8.3 Implement focused-frame extmark emphasis using
  `DapperVariablesMeta` (e.g. a small `►` glyph in the sign-area
  or a leading-column extmark). No new highlight group.
- [x] 8.4 Implement empty-state rendering for `no-session`,
  `session-pending`, `no-data` per
  `conventions.empty_states` (the stack-view-specific wordings
  live in `docs/contributing.md`).
- [x] 8.5 Implement loading-placeholder rendering replaced
  atomically on response.
- [x] 8.6 Implement error-row rendering with
  `DapperVariablesError` for failed `stackTrace` requests; expose
  `retry` from the row.
- [x] 8.7 The view does NOT push observed frame ids into the
  session manager. The manager's own `after.stackTrace` listener
  (task 2.1) populates the known-frame set used by `focus_frame`
  validation, so the view's only responsibility around frame ids
  is to render them. (Documented here as a non-task to make the
  contrast with the prior `observe_frames` push design explicit.)
- [x] 8.8 Test: thread and frame rows render with the documented
  indent step (2 cols) and markers (`▸`/`▾`).
- [x] 8.9 Test: focused frame row is visually distinguished via an
  extmark in the view's pool namespace (no new highlight group).
- [x] 8.10 Test: each of the three empty-state lines uses the
  documented wording and the `DapperVariablesMeta` highlight
  group.
- [x] 8.11 Test: loading placeholder → response transition is a
  single buffer edit.
- [x] 8.12 Test: failed `stackTrace` request renders an error row;
  `retry` re-issues the request.
- [x] 8.13 Test: stack view emits no extmark using
  `DapperVariablesString`/`Number`/`Boolean`/`Function`/`Nullish`/
  `Object` (variable-value groups not applicable).
- [x] 8.14 Test: after each `stackTrace` response observed by the
  manager's internal `after.stackTrace` listener (task 2.1), a
  subsequent `session.focus_frame(F)` for any returned frame id `F`
  of the focused thread succeeds without raising; a
  `session.focus_frame(99)` for an unreturned id raises. (The
  view itself makes no call into the manager to populate the set;
  this test exercises the listener path.)

## 9. Expansion-state preservation

- [x] 9.1 Capture the set of expanded thread ids before each
  re-render.
- [x] 9.2 On `stopped` and `thread_changed`, restore expansion by
  thread id; the focused thread is always expanded after
  restoration. Threads no longer observed are silently dropped.
- [x] 9.3 Test: step within a function preserves non-focused-thread
  expansion.
- [x] 9.4 Test: `thread_changed` collapses the previously focused
  thread's row and expands the new focused thread's row.

## 10. Jump-to-source and jump-to-frame

- [x] 10.1 Track the previously focused source window via
  `on_focus`/`on_blur`; validate before reuse (still valid, same
  tabpage, non-panel).
- [x] 10.2 Implement `jump-to-source` for frame rows using
  `StackFrame.source.path`, `line`, optional `column`. Fall back
  to the first non-panel window in the tabpage if the stored
  candidate is invalid; open a new horizontal split above the
  panel if no non-panel window exists.
- [x] 10.3 Implement `jump-to-frame`: call
  `session.focus_frame(frame_id)` first, then invoke the
  jump-to-source flow for the same row. If the row is not a
  frame row, OR is a frame row on a non-focused thread,
  `vim.notify` at info level and no-op (do NOT call
  `session.focus_frame` — the focused-thread check happens before
  the call, not by catching the manager's validation error).
- [x] 10.4 If the row has no source location, `jump-to-source`
  `vim.notify`s at info level and no-ops.
- [x] 10.5 Test: `jump-to-source` targets the previously focused
  source window.
- [x] 10.6 Test: stored window closed → falls back to first
  non-panel window.
- [x] 10.7 Test: no source location → info notify, focus
  unchanged.
- [x] 10.8 Test: `jump-to-frame` on a frame row calls
  `session.focus_frame(F)` exactly once AND opens the source
  location, with no confirmation prompt.
- [x] 10.9 Test: `jump-to-frame` on a non-frame row notifies and
  does NOT call `session.focus_frame`.
- [x] 10.10 Test: `jump-to-frame` on a frame row of a non-focused
  thread notifies, does NOT call `session.focus_frame`, and leaves
  the active window unchanged.

## 11. Configuration & reset hook

- [x] 11.1 Implement `setup(opts)` with options `eager_window`,
  `page_size`, `lookahead`, `debounce_ms`; validate each at
  setup; reject unknown keys; replace config atomically on
  repeated `setup`.
- [x] 11.2 Implement `_reset()` per the spec: clear fetch state
  and generation counter, unsubscribe, release pool namespace,
  clear internal tables.
- [x] 11.3 Test: defaults `eager_window=20`, `page_size=50`,
  `lookahead=16`, `debounce_ms=16`.
- [x] 11.4 Test: invalid `eager_window = 0` rejected with a clear
  error.
- [x] 11.5 Test: unknown option key rejected.
- [x] 11.6 Test: repeated `setup` does not double-register with
  the panel.
- [x] 11.7 Test: `_reset()` clears subscription, tree, and
  generation counter; the canonical cycle leaves
  `panel.list_views()` containing `"stack"` exactly once.
- [x] 11.8 Test: `stack_view.setup({})` invoked after only
  `stack_view._reset()` (without `panel._reset()`) raises the
  panel's standard duplicate-id error.

## 12. End-to-end & §3.4 enforcement

- [x] 12.1 Plenary integration test: full lifecycle —
  `session_started` → `stopped` on thread T with 200 frames →
  page once → `stopped` on a different (non-focused) thread U
  while T still stopped → expand U → `frame_changed` to a
  different frame of T via `session.focus_frame` →
  `thread_changed` to U → `continued` → `session_terminated`. Request
  counts asserted at every milestone; non-focused threads produce
  zero auto-fetch.
- [x] 12.2 Document the §3.4 enforcement pattern for stack-view in
  `docs/contributing.md`, cross-referencing the variables-view
  canonical example.
