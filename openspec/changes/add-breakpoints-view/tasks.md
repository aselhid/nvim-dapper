## 1. Scaffolding & lint surface

- [ ] 1.1 Create `lua/nvim-dapper/views/breakpoints/` with
  `init.lua`, `tree.lua` (data + render), `actions.lua` (named-
  action registry), and `preview.lua` (async source-line preview
  cache via `vim.uv`). The view requires
  `nvim-dapper.views.variables.conventions`; no local
  conventions module is created.
- [ ] 1.2 Create `tests/views/breakpoints/`; extend
  `tests/helpers/dap_stub.lua` to drive
  `dap.listeners.after.event_breakpoint` payloads and to record
  `setBreakpoints` / `setFunctionBreakpoints` /
  `setExceptionBreakpoints` requests.
- [ ] 1.3 Add the breakpoints-view CI lint rules (no
  `nvim_open_win` / `nvim_create_buf` / `nvim_win_set_buf` /
  `nvim_create_namespace` / `:split` / `:vsplit`; no
  `vim.keymap.set` / `nvim_buf_set_keymap` / `nvim_set_keymap`;
  no `vim.fn.sign_define` / `sign_place` / `sign_unplace`; no
  cross-buffer extmark writes; no `DapperBreakpoints*` highlight
  groups other than `DapperBreakpointsDisabled`; no local
  shadowing of conventions fields; no synchronous file reads via
  `vim.fn.readfile` / `io.open` / `io.read`).
- [ ] 1.4 Add a `docs/contributing.md` entry reserving
  subscriber id `"breakpoints-view"`, extmark concern
  `"breakpoints-view"`, filetype `dapper-breakpoints`, the nine
  named actions, and the highlight group
  `DapperBreakpointsDisabled`.

## 2. Session-manager delta

- [ ] 2.1 Add the `breakpoint` event kind to the manager's
  typed event stream. Update the kind set in the manager module
  and the corresponding validation in
  "Unknown event kinds are not introduced silently".
- [ ] 2.2 Register a `dap.listeners` subscription inside the
  manager (in `lua/nvim-dapper/session/`) for
  `event_breakpoint` and for the `after` callback of
  `setBreakpoints` / `setFunctionBreakpoints` /
  `setExceptionBreakpoints`. Project observations into the
  manager's breakpoint state tables.
- [ ] 2.3 Implement `current_breakpoints()`,
  `current_function_breakpoints()`, and
  `current_exception_filters()` accessors per the modified
  `dap-session-manager` capability.
- [ ] 2.4 Implement breakpoint-state seeding from
  `require("dap.breakpoints").get()` (the canonical synchronous
  accessor; do NOT use `dap.session():get_breakpoints()`, which
  does not exist). Re-read this table at `session_started`,
  `session_terminated`, and on panel-view mount with no active
  session. Function breakpoints come from
  `dap.breakpoints`'s function-breakpoint accessor; exception
  filters come from `dap.session().capabilities.exceptionBreakpointFilters`
  joined with the enabled set the manager tracks from observed
  `setExceptionBreakpoints` responses.
- [ ] 2.4a Reuse the manager's existing `LISTENER_KEY`
  (`"nvim-dapper-session-manager"`) for the new
  `event_breakpoint` and `after.set*Breakpoints` listeners; do
  not introduce a second listener-key namespace.
- [ ] 2.5 Dispatch the `breakpoint` event after every state
  mutation (event_breakpoint observation, set*Breakpoints
  response, session_started seeding, session_terminated re-sync,
  and out-of-session keymap-driven mutations observed via
  re-read of `dap.breakpoints`). The event carries no diff
  data; `session_id` is the focused session's id when one
  exists, or the sentinel `vim.NIL` when no session is focused
  (preserving the typed-event-stream "Every payload MUST carry
  a `session_id` field" invariant).
- [ ] 2.6 Test: `event_breakpoint` for id 7 with
  `verified = true` updates state and dispatches one
  `breakpoint` event; a handler reading `current_breakpoints()`
  synchronously inside the event sees the new state.
- [ ] 2.7 Test: an observed `setBreakpoints` response for
  `a.ts` replaces the tracked source breakpoints for that path
  and dispatches one `breakpoint` event.
- [ ] 2.8 Test: accessors reflect `dap.breakpoints.get()` state
  synchronously at `session_started` (no empty-array window —
  the sync accessor is always available).
- [ ] 2.8a Test: `breakpoint` event dispatched outside any
  active session (no focused session) has `session_id ==
  vim.NIL`; the breakpoints view treats this as "no session"
  and re-reads accessors normally.
- [ ] 2.9 Test: the manager issues no DAP request, creates no
  buffer, and calls no `nvim_create_namespace` while tracking
  breakpoints.
- [ ] 2.10 Test: `session_terminated` re-syncs accessors and
  dispatches a `breakpoint` event reflecting post-termination
  state.

## 3. Named-action surface

- [ ] 3.1 Implement `view.action(name, handler)` registry and
  `view.dispatch(name, ctx)` invoker.
- [ ] 3.2 Register the nine actions at module setup: `expand`,
  `collapse`, `expand-all-children`, `collapse-all-children`,
  `jump-to-source`, `retry`, `toggle-enabled`, `remove`,
  `edit-condition`.
- [ ] 3.3 Test: `view.list_actions()` returns exactly those
  nine names after `setup({})`.
- [ ] 3.4 Test: `view.dispatch("nope", ctx)` raises a clear
  error.
- [ ] 3.5 Test: the view installs zero keymaps after mount and
  focus.

## 4. Panel registration & lifecycle

- [ ] 4.1 Register the view with `panel.register_view`:
  `id = "breakpoints"`, `name = "Breakpoints"`, all five
  lifecycle callbacks.
- [ ] 4.2 Implement `on_mount`: allocate the pool namespace,
  install the `DapperBreakpointsDisabled` default-link, then
  read the three accessors and render. No DAP request issued.
- [ ] 4.3 Implement `on_unmount`: unsubscribe from the session
  manager, release pool namespace handle, clear preview cache
  and expansion sets.
- [ ] 4.4 Implement `on_focus`: store the previously focused
  source window candidate; install the
  `CursorMoved`/`WinScrolled` debounced listeners for the
  window-of-interest recompute that drives preview reads.
- [ ] 4.5 Implement `on_blur`: detach the
  `CursorMoved`/`WinScrolled` listeners.
- [ ] 4.6 Test: `setup` registers the view without issuing any
  DAP request, creating any buffer, or calling
  `nvim_create_namespace`.
- [ ] 4.7 Test: first mount calls
  `extmark_pool.concern("breakpoints-view")` exactly once.
- [ ] 4.8 Test: unmount unsubscribes the `"breakpoints-view"`
  subscriber id.
- [ ] 4.9 Test: mounting with breakpoints already armed
  renders them without any DAP request.
- [ ] 4.10 Test: mounting with no breakpoints renders the
  `no-data` empty state.

## 5. Session-event handler

- [ ] 5.1 Subscribe to the session manager with subscriber id
  `"breakpoints-view"` at first mount; unsubscribe at unmount.
- [ ] 5.2 In `on_session_event`, handle exactly
  `session_started`, `breakpoint`, `session_terminated` (the
  canonical name from `lua/nvim-dapper/session/events.lua`; the
  spec previously used `terminated` in error); ignore all
  other event kinds.
- [ ] 5.3 Schedule re-renders via `vim.schedule`. All state
  reads MUST go through the new session-manager accessors —
  never through `event.data`.
- [ ] 5.4 Implement the monotonic generation counter; increment
  on every handled event; stamp side-effecting requests at
  issue time; drop stale-generation responses.
- [ ] 5.5 Test: `breakpoint` triggers a re-render with no DAP
  request issued.
- [ ] 5.6 Test: `session_started` triggers a re-render; if the
  bootstrap is empty, the view renders `no-data`.
- [ ] 5.7 Test: `session_terminated` re-renders from accessors
  (which may still report armed breakpoints); subsequent
  invocation of any side-effecting action notifies-and-no-ops.
- [ ] 5.8 Test: `stopped`, `continued`, `frame_changed`,
  `thread_changed`, `output`, `focus_changed`,
  `adapter_failed`, `attach_failed` are no-ops for this view.
- [ ] 5.9 Test: a stale `setBreakpoints` response from a
  previous generation is dropped without mutating view state.
- [ ] 5.10 Test (lint-level): grep against the view source
  confirms zero reads of `event.data`; session-manager
  isolation lint passes for the breakpoints-view directory.

## 6. Lazy source-line previews

- [ ] 6.1 Implement async preview reads via `vim.uv.fs_open` +
  `fs_read` + `fs_close` (callback-style). No synchronous reads.
- [ ] 6.2 Cache reads in a `path -> { mtime, lines }` table;
  invalidate when the file's mtime changes between reads.
- [ ] 6.3 Compute the window of interest (visible rows +
  lookahead band around the cursor) on a `debounce_ms`-debounced
  trailing edge triggered by `CursorMoved`, `WinScrolled`, and
  post-render.
- [ ] 6.4 Trigger preview reads only for rows in the window of
  interest; render unread rows with a placeholder until the read
  resolves.
- [ ] 6.5 Render unreadable files as a single em-dash (`—`) in
  `DapperVariablesMeta`.
- [ ] 6.6 Test: 100 breakpoints across 20 files with only the
  first 20 rows in the window issue at most 20 distinct
  `fs_open` calls.
- [ ] 6.7 Test: cache survives re-renders when the underlying
  file is unchanged.
- [ ] 6.8 Test: an unreadable file renders `—` without raising.

## 7. Render shape

- [ ] 7.1 Group source breakpoints by source path; render one
  parent per path with breakpoints as children.
- [ ] 7.2 Render exactly one "Function breakpoints" parent if
  any function breakpoints exist; one "Exception filters"
  parent if any exception filters exist.
- [ ] 7.3 Render source-breakpoint child rows with: enabled
  glyph (`●`/`○`), verified glyph (`✓`/`✗`/blank), line
  number, lazy source-line preview, trailing
  `condition`/`hit_condition`/`log_message` annotation in
  `DapperVariablesMeta`, `[log]` prefix for logpoints.
- [ ] 7.4 Render disabled rows' primary text in
  `DapperBreakpointsDisabled`.
- [ ] 7.5 Render failed-to-verify rows' `message` in
  `DapperVariablesError`.
- [ ] 7.6 Render function-breakpoint and exception-filter rows
  per the spec.
- [ ] 7.7 Honour `show_disabled = false` by omitting disabled
  rows entirely from the render.
- [ ] 7.8 Test: source breakpoints group by file; counts match.
- [ ] 7.9 Test: function breakpoints render under exactly one
  parent.
- [ ] 7.10 Test: disabled row uses `DapperBreakpointsDisabled`;
  enabled row does not.
- [ ] 7.11 Test: logpoint renders `[log]` prefix in
  `DapperVariablesMeta`.
- [ ] 7.12 Test: failed-to-verify row renders `message` in
  `DapperVariablesError` with the `✗` glyph.
- [ ] 7.13 Test: `show_disabled = false` omits disabled rows.

## 8. Expansion-state preservation

- [ ] 8.1 Capture expansion state of source-file parents
  (keyed by source path) and the function-breakpoint and
  exception-filter parents (each a single boolean) before each
  re-render.
- [ ] 8.2 Restore expansion after re-render; silently drop
  entries for source paths no longer present.
- [ ] 8.3 Test: collapsed `a.ts` parent stays collapsed across
  a `breakpoint` event that adds a new breakpoint to `a.ts`.
- [ ] 8.4 Test: a previously expanded source path with no
  remaining breakpoints is silently dropped on re-render.

## 9. Side-effecting actions

- [ ] 9.0 Implement a serial drain for side-effecting requests:
  one `set*Breakpoints` in flight at a time across all three
  actions; subsequent invocations queue FIFO and dispatch only
  after the in-flight response (or failure) is observed.
- [ ] 9.1 Implement `toggle-enabled`: read the row at the
  cursor; flip its `enabled` flag; build the corresponding
  `set*Breakpoints` arguments preserving every other field;
  enqueue the request; on failure render an in-tree error
  annotation exposing `retry`.
- [ ] 9.2 Implement `remove`: read the row at the cursor;
  build `set*Breakpoints` arguments with that row excluded;
  issue the request; on failure render error + retry.
- [ ] 9.3 Implement `edit-condition`: prompt via
  `vim.ui.input` for the new expression; on submit, build
  `set*Breakpoints` arguments with the new `condition` (or
  `nil` for empty input); on cancel, no-op. On failure render
  error + retry.
- [ ] 9.4 When no session is active, the three actions
  notify-and-no-op via `vim.notify` at info level.
- [ ] 9.5 None of the three actions presents a confirmation
  prompt before issuing the request. Record the §3.2
  human-vs-agent distinction in the action handlers'
  docstrings.
- [ ] 9.6 Test: `toggle-enabled` issues exactly one
  `setBreakpoints` request with the updated flag and unchanged
  surrounding fields.
- [ ] 9.7 Test: `remove` issues exactly one `setBreakpoints`
  request with the row excluded.
- [ ] 9.8 Test: `edit-condition` with a non-empty submit
  issues exactly one `setBreakpoints` request with the new
  condition; with empty submit clears the condition; on
  cancel issues zero requests.
- [ ] 9.9 Test: with no active session, each action notifies
  at info level and issues zero requests.
- [ ] 9.10 Test: none of the three actions invokes
  `vim.ui.select`; only `edit-condition` invokes
  `vim.ui.input`, and only to collect the expression text.
- [ ] 9.11 Test: a failed `setBreakpoints` request renders an
  error annotation on the row; `retry` re-issues the request.
- [ ] 9.12 Test: rapid `toggle-enabled` on two rows produces at
  most one in-flight `setBreakpoints` request; the second
  request is dispatched only after the first response (or
  failure) is observed; the final rendered state reflects both
  toggles (driven by the manager's `breakpoint` events).

## 10. Jump-to-source

- [ ] 10.1 Track the previously focused source window via
  `on_focus`/`on_blur`; validate before reuse.
- [ ] 10.2 Implement `jump-to-source` for source-breakpoint
  and function-breakpoint rows (resolved source). Fall back to
  the first non-panel window if the candidate is invalid.
- [ ] 10.3 If the row has no source location (parent rows,
  exception filters, empty-state lines), `vim.notify` at info
  level and no-op.
- [ ] 10.4 Test: jump targets the previously focused source
  window.
- [ ] 10.5 Test: candidate closed → fallback to first
  non-panel window.
- [ ] 10.6 Test: parent row / exception filter / empty-state
  line → info notify, no jump.

## 11. Configuration & reset hook

- [ ] 11.1 Implement `setup(opts)` with options
  `show_disabled`, `lookahead`, `debounce_ms`; validate at
  setup; reject unknown keys; replace atomically on repeated
  `setup`.
- [ ] 11.2 Implement `_reset()` per the spec.
- [ ] 11.3 Test: defaults — `show_disabled=true`,
  `lookahead=16`, `debounce_ms=16`.
- [ ] 11.4 Test: invalid `debounce_ms=-1` rejected.
- [ ] 11.5 Test: unknown option key rejected.
- [ ] 11.6 Test: repeated `setup` does not double-register.
- [ ] 11.7 Test: `_reset()` clears subscription, expansion
  sets, preview cache, generation counter.
- [ ] 11.8 Test: setup after view-only reset raises duplicate-
  id error from the panel.

## 12. End-to-end & §3.4 enforcement

- [ ] 12.1 Plenary integration test: full lifecycle —
  `session_started` (seed empty) → `breakpoint` events from
  `event_breakpoint` arrivals adding two source breakpoints in
  `a.ts` + one function breakpoint → user invokes
  `toggle-enabled` on one row → user invokes `edit-condition`
  with a new expression → user invokes `remove` on another row
  → adapter fires `event_breakpoint` with `verified = false` +
  message → `session_terminated`. Request counts asserted at every
  milestone: zero list-fetch DAP requests; one
  `setBreakpoints` per side-effecting action; zero confirmation
  prompts.
- [ ] 12.2 Document the breakpoints-view §3.4 pattern in
  `docs/contributing.md`: "side-effecting human actions, no
  confirmation flow, list-via-accessors not via DAP request."
