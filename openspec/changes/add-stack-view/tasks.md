## 1. Scaffolding & lint surface

- [ ] 1.1 Create `lua/nvim-dapper/views/stack/` with `init.lua`,
  `tree.lua` (thread/frame data + render), `fetch.lua` (request
  scheduler + generation counter), and `actions.lua` (named-action
  registry). The view requires
  `nvim-dapper.views.variables.conventions` for the shared
  conventions surface; no local conventions module is created.
- [ ] 1.2 Create `tests/views/stack/` test directory; reuse the
  shared `tests/helpers/dap_stub.lua` to stub
  `require("dap").session():request("stackTrace", ...)` with
  injectable responses and call-count counters.
- [ ] 1.3 Add the stack-view CI lint rules (no `nvim_open_win`,
  `nvim_create_buf`, `nvim_win_set_buf`, `nvim_create_namespace`,
  `vim.keymap.set`, `nvim_buf_set_keymap`, `nvim_set_keymap`,
  `:split`, `:vsplit` in the view directory; no
  `DapperStack*`-prefixed highlight groups; no local shadowing of
  `tree`/`actions`/`empty_states`/`loading`/`jump_to_source`/`retry`
  conventions fields). Existing window/namespace rules already
  cover the view directory; this task adds the highlight-prefix
  and conventions-shadow rules.
- [ ] 1.4 Add a `docs/contributing.md` entry reserving subscriber
  id `"stack-view"`, extmark concern `"stack-view"`, filetype
  `dapper-stack`, and the eight named actions (`expand`,
  `collapse`, `expand-all-children`, `collapse-all-children`,
  `jump-to-source`, `retry`, `load-more`, `jump-to-frame`).

## 2. Session-manager delta: focus_frame and observe_frames

- [ ] 2.1 Add `session.observe_frames(thread_id, frame_ids)` to the
  session manager module: replaces the per-thread known frame set;
  emits no event; performs no DAP request, buffer, or namespace
  work.
- [ ] 2.2 Add `session.focus_frame(frame_id)` to the session manager
  module: validates `frame_id` is non-nil and present in the
  focused thread's most recently observed frame set (raises
  otherwise); returns silently if `frame_id` equals the current
  focused frame.
- [ ] 2.3 In `focus_frame`, mutate the manager's focused-frame
  state BEFORE dispatching (per the existing "Push and pull are
  synchronised" requirement).
- [ ] 2.4 In `focus_frame`, dispatch exactly one `frame_changed`
  event whose `session_id` matches `current_session()`, `thread_id`
  matches `current_thread()`, and `frame_id` is the supplied value.
- [ ] 2.5 Test: `focus_frame` mutates state, dispatches exactly one
  `frame_changed`, and a handler reading `current_frame()`
  synchronously sees the new value.
- [ ] 2.6 Test: `focus_frame` with an unobserved id raises and
  emits no event.
- [ ] 2.7 Test: `focus_frame(nil)` raises and emits no event.
- [ ] 2.8 Test: `focus_frame` on the already-focused frame is a
  no-op.
- [ ] 2.9 Test: neither function issues any DAP request, creates a
  buffer, or calls `nvim_create_namespace`.
- [ ] 2.10 Test: `observe_frames(T, ids)` replaces the prior known
  set for thread T; no event is dispatched.

## 3. Named-action surface

- [ ] 3.1 Implement `view.action(name, handler)` registry and
  `view.dispatch(name, ctx)` invoker in `actions.lua`.
- [ ] 3.2 Register the eight actions at module setup: `expand`,
  `collapse`, `expand-all-children`, `collapse-all-children`,
  `jump-to-source`, `retry`, `load-more`, `jump-to-frame`.
- [ ] 3.3 Test: `view.list_actions()` returns exactly those eight
  names after `setup({})`.
- [ ] 3.4 Test: `view.dispatch("nope", ctx)` raises a clear error.
- [ ] 3.5 Test: the view installs zero keymaps after mount and
  focus.

## 4. Panel registration & lifecycle

- [ ] 4.1 Register the view with `panel.register_view` in
  `init.setup`: `id = "stack"`, `name = "Stack"`, all five
  lifecycle callbacks.
- [ ] 4.2 Implement `on_mount`: allocate the pool namespace, then
  probe session state via accessors and: if a session is active
  with a paused focused thread, schedule an initial `stackTrace`
  fetch on the next `vim.schedule` tick; if active but running,
  render `session-pending`; otherwise render `no-session`.
- [ ] 4.3 Implement `on_unmount`: unsubscribe from the session
  manager, release pool namespace handle, clear tree state.
- [ ] 4.4 Implement `on_focus`: store the previously focused source
  window candidate (if it qualifies); install the
  `CursorMoved`/`WinScrolled` debounced listeners for the
  window-of-interest recompute.
- [ ] 4.5 Implement `on_blur`: detach the
  `CursorMoved`/`WinScrolled` listeners.
- [ ] 4.6 Test: `setup` registers the view without issuing any DAP
  request, creating any buffer, or calling
  `nvim_create_namespace`.
- [ ] 4.7 Test: first mount calls
  `extmark_pool.concern("stack-view")` exactly once.
- [ ] 4.8 Test: unmount unsubscribes the `"stack-view"` subscriber
  id.
- [ ] 4.9 Test: mounting while paused issues exactly one
  `stackTrace` request on the next `vim.schedule` tick.
- [ ] 4.10 Test: mounting while running renders `session-pending`,
  issues zero requests, and issues `stackTrace` on the first
  subsequent `stopped`.
- [ ] 4.11 Test: mounting with no active session renders
  `no-session` and issues zero requests.

## 5. Session-event handler

- [ ] 5.1 Subscribe to the session manager with subscriber id
  `"stack-view"` at first mount; unsubscribe at unmount.
- [ ] 5.2 In `on_session_event`, handle exactly `stopped`,
  `frame_changed`, `thread_changed`, `continued`,
  `session_terminated` (the canonical name in
  `lua/nvim-dapper/session/events.lua`; the spec previously used
  `terminated` in error); ignore all other event kinds.
- [ ] 5.3 Schedule DAP requests via `vim.schedule`. All session
  state reads (focused session/thread/frame, active status) MUST
  go through the session-manager pull accessors — never through
  `event.data`.
- [ ] 5.4 Implement the monotonic generation counter; increment on
  every handled event; stamp requests at issue time; drop
  stale-generation responses.
- [ ] 5.5 Test: `stopped` for the focused thread triggers exactly
  one `stackTrace` request with `startFrame = 0`,
  `levels = eager_window`.
- [ ] 5.6 Test: `stopped` for a non-focused thread renders a
  collapsed thread row and issues zero `stackTrace` requests.
- [ ] 5.7 Test: `thread_changed` re-fetches for the new focused
  thread; the previous thread's row collapses.
- [ ] 5.8 Test: `frame_changed` to an in-page frame re-emphasises
  without refetching (zero `stackTrace` requests issued).
- [ ] 5.8a Test: `frame_changed` to a frame beyond the rendered
  page issues zero `stackTrace` requests AND drops focused-frame
  emphasis from rendered rows.
- [ ] 5.9 Test: `continued` greys the tree without issuing
  requests.
- [ ] 5.10 Test: `session_terminated` clears the tree and renders
  the `no-session` empty state.
- [ ] 5.11 Test: `output`, `session_started`, `focus_changed`,
  `adapter_failed`, `attach_failed` are no-ops for this view.
- [ ] 5.12 Test: stale responses from a previous generation are
  dropped without mutating tree state.
- [ ] 5.13 Test: a burst of five `stopped` events keeps the loading
  placeholder visible continuously; only the response for the most
  recent generation produces the final render.
- [ ] 5.14 Test (lint-level): grep against the view source confirms
  zero reads of `event.data`; session-manager isolation lint
  passes for the stack-view directory.

## 6. Fetch scheduler & lazy policy

- [ ] 6.1 Implement a serial fetch queue: at most one
  `stackTrace` request in flight at a time; pending requests drain
  FIFO on response or failure.
- [ ] 6.2 Implement the window-of-interest computation: union of
  panel-window visible rows and `lookahead` rows around the cursor.
- [ ] 6.3 Recompute the window on a `debounce_ms`-debounced
  trailing edge triggered by `CursorMoved`, `WinScrolled`, and
  post-render.
- [ ] 6.4 Test: collapsed thread rows are not auto-fetched on
  `stopped`.
- [ ] 6.5 Test: `expand` on a collapsed thread row issues exactly
  one `stackTrace` request for it.
- [ ] 6.6 Test: lookahead does not auto-expand thread rows (no
  request issued when a collapsed thread row enters the window).
- [ ] 6.7 Test: with two thread expansions triggered in rapid
  succession, at most one `stackTrace` request is in flight at any
  time.

## 7. Paging for deep stacks

- [ ] 7.1 On a `stackTrace` response that does not exhaust the
  thread's `totalFrames` (or returns a full page when unknown),
  append a synthetic "Load more (<n> remaining)" row.
- [ ] 7.2 Implement the `load-more` action: issue one `stackTrace`
  request with `startFrame = <next offset>`,
  `levels = page_size`; append results in order; update the
  load-more row; remove it when the final page completes.
- [ ] 7.3 Test: first page of 20 of 200 frames renders 20 rows plus
  one "Load more (180 remaining)" row; no extra request.
- [ ] 7.4 Test: `load-more` issues exactly one paged `stackTrace`
  request; the row updates correctly.
- [ ] 7.5 Test: final page removes the load-more row.
- [ ] 7.6 Test: `totalFrames` absent and response is a full page
  renders an optimistic "Load more (?)" row.

## 8. Tree rendering

- [ ] 8.1 Implement the tree-data model: per-thread frame list,
  per-thread expansion flag, per-thread "is focused" flag,
  per-thread observed frame ids.
- [ ] 8.2 Implement the renderer: one row per visible thread, one
  row per visible frame, with `▸`/`▾` markers from
  `conventions.tree` and indent step from `conventions.tree`.
  Frame rows render `name`, `source.path` (basename), and `line`
  using `DapperVariablesName` and `DapperVariablesMeta`.
- [ ] 8.3 Implement focused-frame extmark emphasis using
  `DapperVariablesMeta` (e.g. a small `►` glyph in the sign-area
  or a leading-column extmark). No new highlight group.
- [ ] 8.4 Implement empty-state rendering for `no-session`,
  `session-pending`, `no-data` per
  `conventions.empty_states` (the stack-view-specific wordings
  live in `docs/contributing.md`).
- [ ] 8.5 Implement loading-placeholder rendering replaced
  atomically on response.
- [ ] 8.6 Implement error-row rendering with
  `DapperVariablesError` for failed `stackTrace` requests; expose
  `retry` from the row.
- [ ] 8.7 After every successful `stackTrace` response, call
  `session.observe_frames(thread_id, frame_ids)` so
  `focus_frame` knows which ids are valid.
- [ ] 8.8 Test: thread and frame rows render with the documented
  indent step (2 cols) and markers (`▸`/`▾`).
- [ ] 8.9 Test: focused frame row is visually distinguished via an
  extmark in the view's pool namespace (no new highlight group).
- [ ] 8.10 Test: each of the three empty-state lines uses the
  documented wording and the `DapperVariablesMeta` highlight
  group.
- [ ] 8.11 Test: loading placeholder → response transition is a
  single buffer edit.
- [ ] 8.12 Test: failed `stackTrace` request renders an error row;
  `retry` re-issues the request.
- [ ] 8.13 Test: stack view emits no extmark using
  `DapperVariablesString`/`Number`/`Boolean`/`Function`/`Nullish`/
  `Object` (variable-value groups not applicable).
- [ ] 8.14 Test: after each `stackTrace` response,
  `session.observe_frames` is called exactly once with the
  response's thread id and the full list of returned frame ids.

## 9. Expansion-state preservation

- [ ] 9.1 Capture the set of expanded thread ids before each
  re-render.
- [ ] 9.2 On `stopped` and `thread_changed`, restore expansion by
  thread id; the focused thread is always expanded after
  restoration. Threads no longer observed are silently dropped.
- [ ] 9.3 Test: step within a function preserves non-focused-thread
  expansion.
- [ ] 9.4 Test: `thread_changed` collapses the previously focused
  thread's row and expands the new focused thread's row.

## 10. Jump-to-source and jump-to-frame

- [ ] 10.1 Track the previously focused source window via
  `on_focus`/`on_blur`; validate before reuse (still valid, same
  tabpage, non-panel).
- [ ] 10.2 Implement `jump-to-source` for frame rows using
  `StackFrame.source.path`, `line`, optional `column`. Fall back
  to the first non-panel window in the tabpage if the stored
  candidate is invalid; open a new horizontal split above the
  panel if no non-panel window exists.
- [ ] 10.3 Implement `jump-to-frame`: call
  `session.focus_frame(frame_id)` first, then invoke the
  jump-to-source flow for the same row. If the row is not a
  frame row, OR is a frame row on a non-focused thread,
  `vim.notify` at info level and no-op (do NOT call
  `session.focus_frame` — the focused-thread check happens before
  the call, not by catching the manager's validation error).
- [ ] 10.4 If the row has no source location, `jump-to-source`
  `vim.notify`s at info level and no-ops.
- [ ] 10.5 Test: `jump-to-source` targets the previously focused
  source window.
- [ ] 10.6 Test: stored window closed → falls back to first
  non-panel window.
- [ ] 10.7 Test: no source location → info notify, focus
  unchanged.
- [ ] 10.8 Test: `jump-to-frame` on a frame row calls
  `session.focus_frame(F)` exactly once AND opens the source
  location, with no confirmation prompt.
- [ ] 10.9 Test: `jump-to-frame` on a non-frame row notifies and
  does NOT call `session.focus_frame`.
- [ ] 10.10 Test: `jump-to-frame` on a frame row of a non-focused
  thread notifies, does NOT call `session.focus_frame`, and leaves
  the active window unchanged.

## 11. Configuration & reset hook

- [ ] 11.1 Implement `setup(opts)` with options `eager_window`,
  `page_size`, `lookahead`, `debounce_ms`; validate each at
  setup; reject unknown keys; replace config atomically on
  repeated `setup`.
- [ ] 11.2 Implement `_reset()` per the spec: clear fetch state
  and generation counter, unsubscribe, release pool namespace,
  clear internal tables.
- [ ] 11.3 Test: defaults `eager_window=20`, `page_size=50`,
  `lookahead=16`, `debounce_ms=16`.
- [ ] 11.4 Test: invalid `eager_window = 0` rejected with a clear
  error.
- [ ] 11.5 Test: unknown option key rejected.
- [ ] 11.6 Test: repeated `setup` does not double-register with
  the panel.
- [ ] 11.7 Test: `_reset()` clears subscription, tree, and
  generation counter; the canonical cycle leaves
  `panel.list_views()` containing `"stack"` exactly once.
- [ ] 11.8 Test: `stack_view.setup({})` invoked after only
  `stack_view._reset()` (without `panel._reset()`) raises the
  panel's standard duplicate-id error.

## 12. End-to-end & §3.4 enforcement

- [ ] 12.1 Plenary integration test: full lifecycle —
  `session_started` → `stopped` on thread T with 200 frames →
  page once → `stopped` on a different (non-focused) thread U
  while T still stopped → expand U → `frame_changed` to a
  different frame of T via `session.focus_frame` →
  `thread_changed` to U → `continued` → `session_terminated`. Request
  counts asserted at every milestone; non-focused threads produce
  zero auto-fetch.
- [ ] 12.2 Document the §3.4 enforcement pattern for stack-view in
  `docs/contributing.md`, cross-referencing the variables-view
  canonical example.
