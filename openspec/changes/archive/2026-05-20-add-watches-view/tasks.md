## 1. Scaffolding & lint surface

- [x] 1.1 Create `lua/nvim-dapper/views/watches/` with
  `init.lua`, `tree.lua` (per-watch row data + render),
  `fetch.lua` (evaluate + variables request scheduler +
  generation counter), `actions.lua` (named-action registry),
  and `persist.lua` (atomic JSON persistence via `vim.uv`).
  The view requires
  `nvim-dapper.views.conventions`; no local
  conventions module is created.
- [x] 1.2 Create `tests/views/watches/`; reuse
  `tests/helpers/dap_stub.lua` for `evaluate` / `variables`
  request stubbing.
- [x] 1.3 Add the watches-view CI lint rules (no
  `nvim_open_win` / `nvim_create_buf` / `nvim_win_set_buf` /
  `nvim_create_namespace` / `:split` / `:vsplit`; no
  `vim.keymap.set` / `nvim_buf_set_keymap` / `nvim_set_keymap`;
  no `DapperWatches*` highlight groups; no local shadowing of
  conventions fields; no `vim.fn.readfile` / `io.open` /
  `io.read` for the watches file).
- [x] 1.4 Add a `docs/contributing.md` entry reserving
  subscriber id `"watches-view"`, extmark concern
  `"watches-view"`, filetype `dapper-watches`, the ten named
  actions, and the persistence file path
  `<stdpath('data')>/nvim-dapper/watches.json`.

## 2. Persistence

- [x] 2.1 Implement `persist.file_path()` returning the path
  `<vim.fn.stdpath('data')>/nvim-dapper/watches.json` and
  `persist._set_path(path)` for test override. All reads and
  writes MUST route through `persist.file_path()`.
- [x] 2.2 Implement `persist.read()` returning the on-disk
  list (empty if missing). Read via `vim.uv.fs_open` +
  `fs_fstat` + `fs_read`. Parse via `vim.json.decode`.
- [x] 2.3 Implement `persist.write(list)` atomically via a
  temp file (`watches.json.tmp` in the same directory) plus
  `vim.uv.fs_rename`. Create the parent directory if missing.
- [x] 2.4 Handle parse errors and version mismatches by
  warning via `vim.notify` and returning an empty list; do
  not delete the corrupt file.
- [x] 2.5 Add `watches_view._set_persist_path(path)` test
  hook that forwards to `persist._set_path(path)`; all
  watches-view tests MUST call this in their setup to redirect
  reads/writes to a temp file under the test fixtures
  directory (never the user's real `stdpath('data')`).
- [x] 2.6 Test: missing file → empty list, no error.
- [x] 2.7 Test: valid file → list contents match.
- [x] 2.8 Test: corrupt JSON → warn, empty list, file
  preserved.
- [x] 2.9 Test: `version != 1` → warn, empty list.
- [x] 2.10 Test: `write` produces the temp file first, then
  renames; no in-place truncation.

## 3. Named-action surface

- [x] 3.1 Implement `view.action(name, handler)` registry and
  `view.dispatch(name, ctx)` invoker.
- [x] 3.2 Register the ten actions at module setup: `expand`,
  `collapse`, `expand-all-children`,
  `collapse-all-children`, `jump-to-source`, `retry`,
  `load-more`, `add-watch`, `remove-watch`,
  `edit-watch-expression`.
- [x] 3.3 Test: `view.list_actions()` returns exactly those
  ten names after `setup({})`.
- [x] 3.4 Test: `view.dispatch("nope", ctx)` raises a clear
  error.
- [x] 3.5 Test: the view installs zero keymaps after mount
  and focus.

## 4. Panel registration & lifecycle

- [x] 4.1 Register the view with `panel.register_view`:
  `id = "watches"`, `name = "Watches"`, all five lifecycle
  callbacks.
- [x] 4.2 Implement `on_mount`: allocate the pool namespace;
  read the persisted list via `persist.read()`; probe session
  state; if active+paused, schedule one `evaluate` per watch
  on the next `vim.schedule` tick; if active+running, render
  loading placeholders; if no session, render em-dash values;
  if list is empty + active+paused, render `no-data` with the
  hint.
- [x] 4.3 Implement `on_unmount`: unsubscribe, release
  namespace handle, clear in-memory state.
- [x] 4.4 Implement `on_focus`: store the previously focused
  source window candidate; install the
  `CursorMoved`/`WinScrolled` listeners for the
  window-of-interest recompute.
- [x] 4.5 Implement `on_blur`: detach the listeners.
- [x] 4.6 Test: `setup` registers the view without issuing
  any DAP request, creating any buffer, or calling
  `nvim_create_namespace`.
- [x] 4.7 Test: first mount calls
  `extmark_pool.concern("watches-view")` exactly once.
- [x] 4.8 Test: unmount unsubscribes the `"watches-view"`
  subscriber id.
- [x] 4.9 Test: mounting while paused issues exactly N
  `evaluate` requests (N = watch count) on the next
  `vim.schedule` tick.
- [x] 4.10 Test: mounting while running renders loading
  placeholders and issues zero requests.
- [x] 4.11 Test: mounting with no session renders em-dash
  values.
- [x] 4.12 Test: mounting with empty list + paused renders
  `no-data` + add-watch hint.

## 5. Session-event handler

- [x] 5.1 Subscribe to the session manager with subscriber id
  `"watches-view"` at first mount; unsubscribe at unmount.
- [x] 5.2 In `on_session_event`, handle exactly `stopped`,
  `frame_changed`, `continued`, `session_terminated` (the
  canonical name from `lua/nvim-dapper/session/events.lua`; the
  spec previously used `terminated` in error); ignore others.
- [x] 5.3 Schedule DAP requests via `vim.schedule`; never
  read `event.data`.
- [x] 5.4 Implement the monotonic generation counter; bump
  on every handled event AND on every list mutation
  (add/remove/edit).
- [x] 5.5 Test: `stopped` issues exactly N `evaluate`
  requests with `context = "watch"`,
  `frameId = current_frame()`.
- [x] 5.6 Test: `frame_changed` discards prior child-tree
  state and issues N fresh `evaluate` requests.
- [x] 5.7 Test: `continued` greys all values without DAP
  requests.
- [x] 5.8 Test: `session_terminated` renders em-dash values
  without requests.
- [x] 5.9 Test: `output` / `session_started` /
  `thread_changed` / `focus_changed` /
  `adapter_failed` / `attach_failed` are no-ops.
- [x] 5.10 Test: stale-generation responses are dropped.
- [x] 5.11 Test: a response for an edited watch (whose
  generation bumped after the request) is dropped.
- [x] 5.12 Test (lint-level): grep against the view source
  confirms zero reads of `event.data`; isolation lint passes
  for the watches-view directory.

## 6. Fetch scheduler & lazy policy

- [x] 6.1 Implement a serial fetch queue: at most one DAP
  request in flight at a time; pending requests drain FIFO
  on response or failure.
- [x] 6.2 Implement the window-of-interest computation
  (visible rows + lookahead band) on a
  `debounce_ms`-debounced trailing edge triggered by
  `CursorMoved`, `WinScrolled`, and post-render.
- [x] 6.3 On `evaluate` response with
  `variablesReference > 0`, mark the watch row expandable;
  do NOT auto-fetch children.
- [x] 6.4 On `expand` for an expandable watch row, issue
  exactly one `variables` request with `start = 0`,
  `count = page_size`.
- [x] 6.5 Test: stopped with four watches drains evaluates
  serially (max one in flight).
- [x] 6.6 Test: `evaluate` response with
  `variablesReference = 5` does not auto-fetch children.
- [x] 6.7 Test: `expand` on the row fetches reference 5
  exactly once.
- [x] 6.8 Test: lookahead does not auto-expand watches.

## 7. Paging and lazy-presentation

- [x] 7.1 Implement child-list paging per the variables-view
  contract: append a "Load more (<n> remaining)" row when
  `indexedVariables` is not exhausted (or response is a full
  page with unknown total); `load-more` issues exactly one
  paged `variables` request.
- [x] 7.2 Implement lazy-presentation handling per the
  variables-view contract: render the "(lazy — expand to
  evaluate)" affordance; exclude lazies from
  `eager_window` counts; `expand` evaluates exactly one
  `variables` request.
- [x] 7.3 Test: first page of 100 of 500 children renders
  100 rows + "Load more (400 remaining)" row; no extra
  request.
- [x] 7.4 Test: `load-more` issues exactly one paged
  `variables` request; updates the row.
- [x] 7.5 Test: final page removes the load-more row.
- [x] 7.6 Test: lazy child variable not evaluated until
  `expand`; `expand` issues exactly one `variables`
  request.

## 8. Per-row loading and atomic transitions

- [x] 8.1 Render a per-watch-row loading placeholder while
  its `evaluate` is in flight.
- [x] 8.2 Replace the placeholder with the value-row content
  in a single buffer edit (atomic per row).
- [x] 8.3 Test: with four pending evaluates, the first two
  completed rows show values while the third and fourth
  still show placeholders.
- [x] 8.4 Test: placeholder → value transition is exactly
  one buffer edit per row (asserted via `nvim_buf_attach`
  on_lines counting).

## 9. Tree rendering and type-aware values

- [x] 9.1 Implement the per-watch row data model:
  expression, last evaluate result, expansion flag, child
  tree (variables-view-shaped), per-row generation.
- [x] 9.2 Implement renderer: one row per watch, plus
  expanded children rendered using the variables-view's
  indent/marker/type-coloured-value contracts from the
  conventions module.
- [x] 9.3 Implement empty-state rendering for `no-session`,
  `session-pending`, `no-data` per
  `conventions.empty_states` (watches-view-specific wordings
  in `docs/contributing.md`).
- [x] 9.4 Implement error-row rendering with
  `DapperVariablesError`; expose `retry` from the row.
- [x] 9.5 Test: typed values render with the documented
  `DapperVariables*` groups (string/number/boolean/etc).
- [x] 9.6 Test: no `DapperWatches*` group is defined or
  used anywhere in the view source.
- [x] 9.7 Test: failed `evaluate` renders error row + retry
  re-issues the request.
- [x] 9.8 Test: failed `variables` (child fetch) renders
  error child + retry.

## 10. Side-effecting list-mutation actions

- [x] 10.1 Implement `add-watch`: read optional
  `ctx.prefill`; call `vim.ui.input`; on submit append to
  list, persist, bump generation, render, issue one
  `evaluate` if paused (capturing `frameId = current_frame()`
  at issue time, after the generation bump). Empty / cancel
  are no-ops.
- [x] 10.2 Implement `remove-watch`: remove the row at the
  cursor; persist; bump generation; re-render. No DAP
  request.
- [x] 10.3 Implement `edit-watch-expression`: call
  `vim.ui.input` pre-filled with current expression; on
  submit replace, discard child-tree state, persist, bump
  generation, issue one `evaluate` if paused. Empty /
  cancel are no-ops.
- [x] 10.4 None of the three actions presents a
  confirmation prompt; record §3.2 distinction in
  docstrings.
- [x] 10.5 Test: `add-watch` with non-empty submit appends,
  persists, and issues one `evaluate` if paused.
- [x] 10.6 Test: `add-watch` with empty/cancel is a no-op
  (list and file unchanged, no DAP request).
- [x] 10.7 Test: `remove-watch` removes and persists with
  zero DAP requests.
- [x] 10.8 Test: `edit-watch-expression` replaces, persists,
  discards prior child-tree, issues one `evaluate` if paused.
- [x] 10.9 Test: no action invokes `vim.ui.select`; only
  `add-watch` and `edit-watch-expression` invoke
  `vim.ui.input`, and only to collect expression text.

## 11. Jump-to-source

- [x] 11.1 Track the previously focused source window via
  `on_focus`/`on_blur`; validate before reuse.
- [x] 11.2 For child variable rows under a watch, delegate
  to the variables-view jump-to-source contract: extract
  `source` + line/column from the node; target the validated
  candidate; fall back to the first non-panel window.
- [x] 11.3 For top-level watch rows, `vim.notify` at info
  level and no-op.
- [x] 11.4 Test: jump on a child variable row targets the
  previously focused source window.
- [x] 11.5 Test: jump on a top-level watch row notifies and
  does not change focus.

## 12. Configuration & reset hook

- [x] 12.1 Implement `setup(opts)` with options
  `eager_window`, `page_size`, `lookahead`, `debounce_ms`,
  `clear_on_terminate`; validate at setup; reject unknown
  keys; replace atomically on repeated `setup`. Repeated
  `setup` MUST NOT re-read the watches file.
- [x] 12.2 Implement `_reset()` per the spec: clear fetch
  state, generation counter, in-memory list, child-tree
  state, expansion sets, source-window candidate.
  `_reset()` MUST NOT delete the on-disk file.
- [x] 12.3 Test: defaults — `eager_window=32`,
  `page_size=100`, `lookahead=16`, `debounce_ms=16`,
  `clear_on_terminate=false`.
- [x] 12.4 Test: invalid `eager_window = 0` rejected.
- [x] 12.5 Test: unknown option key rejected.
- [x] 12.6 Test: repeated `setup` does not double-register;
  does not re-read the file.
- [x] 12.7 Test: `_reset()` preserves the on-disk file; the
  next `setup({})` re-reads it.
- [x] 12.8 Test: setup after view-only reset raises
  duplicate-id error from the panel.

## 13. End-to-end & §3.4 enforcement

- [x] 13.1 Plenary integration test: full lifecycle —
  `setup({})` reads a persisted list of 3 watches →
  `session_started` (no requests) → `stopped` (3
  `evaluate`s) → expand one watch with
  `variablesReference > 0` (1 `variables`) → page through a
  500-element array (1 `variables` per `load-more`) →
  `frame_changed` (3 fresh `evaluate`s, child tree
  discarded) → user invokes `add-watch` with non-empty
  expression (1 more `evaluate`) → user invokes
  `edit-watch-expression` (1 more `evaluate`, child tree
  discarded) → user invokes `remove-watch` (zero requests) →
  `continued` (greyed) → `session_terminated` (em-dash). Request
  counts asserted at every milestone.
- [x] 13.2 Document the watches-view §3.4 pattern in
  `docs/contributing.md` cross-referencing the
  variables-view canonical example.
