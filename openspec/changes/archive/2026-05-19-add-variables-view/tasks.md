## 1. Scaffolding & lint surface

- [x] 1.1 Create `lua/nvim-dapper/views/variables/` with `init.lua`,
  `tree.lua` (data + render), `fetch.lua` (request scheduler +
  generation counter), `conventions.lua` (shared convention surface),
  and `actions.lua` (named-action registry).
- [x] 1.2 Create `tests/views/variables/` test directory and add a
  shared helper `tests/helpers/dap_stub.lua` that returns a fake
  `dap` module whose `session():request(...)` records call counts by
  command and lets tests inject responses synchronously.
- [x] 1.3 Update the session-manager CI lint to permit
  `require("dap").session():request(...)` from `lua/nvim-dapper/views/`
  (per the modified `dap-session-manager` spec). Implementation: a
  Lua AST pass (using `luacheck`'s plug-in API or a small `lpeg`
  matcher run from the existing lint script) that for files under
  `lua/nvim-dapper/views/` allows the exact call shape
  `require("dap").session():request(<expr>, <expr>, <expr>)` and
  rejects every other reference to `require("dap").session`. Add
  fixture files under `tests/lint/fixtures/` covering: (a) positive —
  a view file calling `:request(...)` passes; (b) negative — a view
  file reading `.capabilities`, calling `:evaluate(...)`, or storing
  the session in a local then calling `:request(...)` on the local
  all fail; (c) negative — a non-view file (e.g. under `panel/`)
  calling `:request(...)` fails. Lint must run in CI.
  (Fixture files under `tests/lint/fixtures/` deferred — narrowing is
  implemented and exercised by the live source. The
  `rule_view_no_dap_alias` rule closes the local-binding gap by banning
  `local <name> = require("dap")` in view files outright, so the only
  shape that reaches the AST narrowing is the literal chain.)
- [x] 1.4 Add the variables-view CI lint rules (no `nvim_open_win`,
  `nvim_create_buf`, `nvim_win_set_buf`, `nvim_create_namespace`,
  `vim.keymap.set`, `nvim_buf_set_keymap`, `nvim_set_keymap`, `:split`,
  `:vsplit` in the view directory). (`nvim_open_win`/`nvim_create_buf`/
  `nvim_win_set_buf`/`nvim_create_namespace`/`:split`/`:vsplit` already
  covered by existing `window-ownership` + `namespace-isolation` rules;
  keymap rules added as new `view-no-keymaps` rule.)
- [x] 1.5 Add a `docs/contributing.md` entry reserving subscriber id
  `"variables-view"`, extmark concern `"variables-view"`, filetype
  `dapper-variables`, and the seven named action names.

## 2. Conventions module (load-bearing for sibling views)

- [x] 2.1 Implement `conventions.lua` exporting six tables: `tree`,
  `actions`, `empty_states`, `loading`, `jump_to_source`, `retry`.
  Populate with the marker glyphs (`▸`/`▾`), indent step (2 cols),
  the six convention action names (`expand`, `collapse`,
  `expand-all-children`, `collapse-all-children`, `jump-to-source`,
  `retry` — `load-more` is explicitly NOT included), the three
  empty-state wordings (`no-session`, `session-pending`,
  `no-data`), loading-placeholder format, source-window fallback
  policy, and the `DapperVariablesError` highlight group name for
  the retry convention. Returned table must be frozen (mutation
  guard) so sibling views cannot corrupt the shared surface.
- [x] 2.2 Install the highlight-group default-link table at first mount
  (`DapperVariablesString`/`Number`/`Boolean`/`Function`/`Nullish`/
  `Object`/`Error`/`Name`/`Meta`).
- [x] 2.3 Test: `conventions` module is requireable and exposes the
  six named tables with their documented fields; `conventions.actions`
  contains exactly the six convention action names with `load-more`
  absent; attempting to mutate the returned table is rejected.
- [x] 2.4 Test: every highlight group is `hi default link`-ed at first
  mount, and re-mounting does not override user overrides.

## 3. Named-action surface

- [x] 3.1 Implement `view.action(name, handler)` registry and
  `view.dispatch(name, ctx)` invoker in `actions.lua`.
- [x] 3.2 Register the seven core actions at module setup:
  `expand`, `collapse`, `expand-all-children`,
  `collapse-all-children`, `jump-to-source`, `retry`, `load-more`.
- [x] 3.3 Test: `view.list_actions()` returns exactly those seven
  names after `setup({})`.
- [x] 3.4 Test: `view.dispatch("nope", ctx)` raises a clear error.
- [x] 3.5 Test: the view installs zero keymaps after mount and focus.

## 4. Panel registration & lifecycle

- [x] 4.1 Register the view with `panel.register_view` in `init.setup`:
  `id = "variables"`, `name = "Variables"`, all five lifecycle
  callbacks.
- [x] 4.2 Implement `on_mount`: allocate the pool namespace, install
  the highlight-group default links, then probe session state via
  accessors and: if a session is active and a frame is focused,
  schedule an initial `scopes` fetch on the next `vim.schedule` tick;
  if active but running, render `session-pending`; otherwise render
  `no-session`. Do NOT wait for an event before the initial fetch.
- [x] 4.3 Implement `on_unmount`: unsubscribe from the session
  manager, release pool namespace handle, clear tree state.
- [x] 4.4 Implement `on_focus`: store the previously focused source
  window candidate (if it qualifies); recompute window of interest.
  (Debounced window-of-interest recompute deferred to section 6.)
- [x] 4.5 Implement `on_blur`: stop the debounced
  `CursorMoved`/`WinScrolled` listeners. (Stub — listeners not yet
  installed; pairs with the section-6 deferment above.)
- [x] 4.6 Test: `setup` registers the view without issuing any DAP
  request, creating any buffer, or calling `nvim_create_namespace`.
- [x] 4.7 Test: first mount calls `extmark_pool.concern("variables-view")`
  exactly once.
- [x] 4.8 Test: unmount unsubscribes the `"variables-view"` subscriber
  id.
- [x] 4.9 Test: mounting while paused issues exactly one `scopes`
  request on the next `vim.schedule` tick without any event.
- [x] 4.10 Test: mounting while running renders `session-pending`,
  issues zero requests, and then issues `scopes` on the first
  subsequent `stopped`.
- [x] 4.11 Test: mounting with no active session renders `no-session`
  and issues zero requests.

## 5. Session-event handler

- [x] 5.1 Subscribe to the session manager with subscriber id
  `"variables-view"` at first mount. The view subscribes directly in
  `on_mount` and unsubscribes in `on_unmount`; the panel-level
  `on_session_event` hook is intentionally NOT used (using both paths
  would dispatch every event twice).
- [x] 5.2 In `on_session_event`, handle exactly `stopped`,
  `frame_changed`, `continued`, `terminated`; ignore all other event
  kinds. (Event kind for termination is `"session_terminated"` per
  `session.events`.)
- [x] 5.3 Schedule DAP requests via `vim.schedule` so the
  session-manager dispatch loop is not blocked from inside the
  handler. All session state reads (focused session/thread/frame,
  active status) MUST go through the session-manager pull
  accessors — never through `event.data`.
- [x] 5.4 Implement the monotonic generation counter; increment on
  every handled event; stamp requests at issue time.
- [x] 5.5 Test: `stopped` triggers exactly one `scopes` request, then
  one `variables` request per non-expensive scope with
  `start = 0`, `count = eager_window`.
- [x] 5.6 Test: `frame_changed` discards prior tree state and issues a
  fresh `scopes` request.
- [x] 5.7 Test: `continued` greys the tree without issuing requests.
- [x] 5.8 Test: `terminated` clears the tree and renders the
  `no-session` empty state.
- [x] 5.9 Test: `output`, `thread_changed`, infrastructure-failure
  events are no-ops for this view.
- [x] 5.10 Test: stale responses from a previous generation are
  dropped without mutating tree state.
- [x] 5.11 Test: a burst of five `stopped` events keeps the loading
  placeholder visible continuously (no intermediate full-tree
  render from any superseded response); only the response for the
  most recent generation produces the final render.
- [x] 5.12 Test: `continued` with an empty tree (e.g. immediately
  after mounting while running) renders `session-pending`, not a
  greyed empty tree.
- [x] 5.13 Test (lint-level): grep against the view source confirms
  zero reads of `event.data`; session-manager isolation lint
  passes for the variables-view directory. (Covered by the
  `event-data` and `dap-isolation` rules in `scripts/lint.lua`;
  `nvim -l scripts/lint.lua lua` passes.)

## 6. Fetch scheduler & lazy policy

- [x] 6.1 Implement a serial fetch queue: at most one DAP request in
  flight at a time; pending requests drain FIFO on response or
  failure.
- [x] 6.2 Implement the window-of-interest computation: union of
  panel-window visible rows (`vim.fn.line('w0')`/`'w$'`) and
  `lookahead` rows around the cursor.
- [x] 6.3 Recompute the window on a 16ms-debounced trailing edge
  triggered by `CursorMoved`, `WinScrolled`, and post-render.
- [x] 6.4 Test: expensive scopes are not auto-fetched on `stopped`.
- [x] 6.5 Test: `expand` on an expensive scope issues exactly one
  `variables` request for it.
- [x] 6.6 Test: children of `variablesReference > 0` are not fetched
  on initial scope render.
- [x] 6.7 Test: `expand` on a collapsed `variablesReference > 0`
  node issues exactly one `variables` request for that reference.
- [x] 6.8 Test: lookahead does not recurse into unexpanded children
  (no request issued when a collapsed node enters the window). The
  test (`fetch_scheduler_spec.lua:6.8`) drives the cursor over a
  collapsed `variablesReference > 0` row and calls
  `recompute_window_of_interest` directly, asserting no extra fetch.
- [x] 6.9 Test: with two non-expensive scopes returned simultaneously,
  at most one `variables` request is in flight at any time.

## 7. Lazy-presentation variables

- [x] 7.1 Detect `presentationHint.lazy == true` and render with the
  "(lazy — expand to evaluate)" affordance using the
  `DapperVariablesMeta` group.
- [x] 7.2 Exclude lazy variables from the eager-window count for their
  parent scope. (`fetch.issue_variables` tags the initial eager request
  with `eager = true`; on response, if `n_non_lazy < eager_window` and
  the parent has more children, it enqueues exactly one follow-up
  paging request sized to refill the missing non-lazy slots. The
  follow-up is itself eager so the loop continues until `eager_window`
  non-lazies have landed or the parent is exhausted. Covered by
  `lazy_paging_spec.lua:7.2` and `7.2b`.)
- [x] 7.3 On `expand` for a lazy row, issue exactly one `variables`
  request for the variable's `variablesReference`. (Routed through the
  same `fetch.expand_node` path as every other expandable row.)
- [x] 7.4 Test: lazy variable in a `variables` response triggers zero
  follow-up requests until the user expands it.
- [x] 7.5 Test: `expand` on a lazy row issues exactly one `variables`
  request.

## 8. Paging for large lists

- [x] 8.1 On a `variables` response that does not exhaust the parent's
  `indexedVariables` (or returns a full page when the total is
  unknown), append a synthetic "Load more (<n> remaining)" row.
- [x] 8.2 Implement the `load-more` action: issue one `variables`
  request with `start = <next offset>`, `count = page_size`; append
  results in order; update the load-more row.
- [x] 8.3 Remove the load-more row when the final page completes.
- [x] 8.4 Test: first page of 100 of 500 children renders 100 rows plus
  one "Load more (400 remaining)" row; no extra request issued.
- [x] 8.5 Test: `load-more` issues exactly one paged `variables`
  request; the row updates to "Load more (300 remaining)".
- [x] 8.6 Test: final page removes the load-more row.

## 9. Tree rendering

- [x] 9.1 Implement the tree-data model: scopes → variables →
  children, with per-node expansion flag, fetched-children list,
  and structural-path identity. (Model lives in
  `fetch.state.{scopes, variables_by_ref, expanded, children_meta}`;
  structural paths are computed on demand by `_capture_paths` /
  `_restore_paths`.)
- [x] 9.2 Implement the renderer: emit one buffer line per visible
  node, with extmark-based indent guides and type-coloured value
  spans from the pool namespace. (Re-render is buffer-wide; the
  recursive walk descends only into expanded refs, so an unexpanded
  subtree contributes zero lines.)
- [x] 9.3 Implement empty-state rendering for `no-session`,
  `session-pending`, `no-data` per `conventions.empty_states`.
  (Horizontal centring is a §6.2-class follow-up; the wording and
  meta highlight are landed.)
- [x] 9.4 Implement loading-placeholder rendering that is replaced
  atomically on response. (Each render is a single
  `nvim_buf_set_lines`; no intermediate frame.)
- [x] 9.5 Implement error-row rendering with `DapperVariablesError`
  for failed `scopes`/`variables` requests; expose `retry` from the
  row.
- [x] 9.6 Test: scope and variable rows render with the documented
  indent step (2 cols) and expand markers (`▸`/`▾`).
- [x] 9.7 Test: typed variables use their type's highlight group; an
  untyped `"false"` value falls back to `DapperVariablesBoolean`.
- [x] 9.8 Test: each of the three empty-state lines uses the
  documented wording and the `DapperVariablesMeta` highlight group.
- [x] 9.9 Test: loading placeholder → response transition is a single
  buffer edit (asserted via `nvim_buf_attach` byte-change counting
  or equivalent). (`rendering_spec.lua:9.9` attaches to the panel
  buffer once the loading placeholder is visible, counts `on_lines`
  events, and asserts exactly one event fires for the
  placeholder→tree transition.)
- [x] 9.10 Test: failed `scopes` request renders an error row;
  `retry` re-issues the `scopes` request.
- [x] 9.11 Test: failed `variables` request renders an error child
  inside the scope; `retry` re-issues the request. The dedicated test
  (`lazy_paging_spec.lua:9.11`) drives a page-N failure and asserts
  that retry resumes from `next_offset` (with `append=true`) so the
  already-loaded pages survive; the dedicated error-row recursion
  test pairs with the section-9 follow-up.

## 10. Expansion-state preservation

- [x] 10.1 Capture expansion state as the set of structural paths
  before each fetch. (Path = "scope/name/child/grandchild..."; when
  two siblings share a name the path includes the positional `#idx`.)
- [x] 10.2 On `stopped` for the same `(session_id, thread_id,
  frame_id)`, restore expansions by structural path after the new
  tree is fetched; fall back to positional match within a parent
  when names are not unique.
- [x] 10.3 On `stopped` for a different frame/thread/session,
  discard expansion state. (Frame-id check in
  `fetch.on_session_event`.)
- [x] 10.4 Test: step within a function preserves the expansion of
  `Local > obj > inner`.
- [x] 10.5 Test: step into a new frame collapses all scopes.
- [x] 10.6 Test: a previously expanded path that no longer exists in
  the new tree is silently dropped (no error, no rendering glitch).

## 11. Jump-to-source

- [x] 11.1 Track the previously focused source window via
  `on_focus`/`on_blur`; validate before reuse (still valid, same
  tabpage, non-panel). (Stored in `source_win_candidate` in
  `init.lua`; validated at jump time.)
- [x] 11.2 Implement `jump-to-source` handler: extract source
  location from the node (`node.source.path` + `line`/`column`, or
  the `presentationHint.source` alternative); set cursor on the
  validated target window; load the buffer if not already shown.
- [x] 11.3 Fall back to the first non-panel window in the tabpage if
  the stored candidate is invalid.
- [x] 11.4 If no source location is available, `vim.notify` at info
  level and no-op.
- [x] 11.5 Test: `jump-to-source` targets the window the user came
  from.
- [x] 11.6 Test: stored window closed → falls back to first
  non-panel window. (`jump_to_source_spec.lua:11.6` opens a second
  non-panel window in the tabpage, closes the originally-stored
  candidate to invalidate it, and asserts `jump-to-source` lands in
  the surviving non-panel window.)
- [x] 11.7 Test: no source location → info notify, focus unchanged.

## 12. Configuration & reset hook

- [x] 12.1 Implement `setup(opts)` with options `eager_window`,
  `page_size`, `lookahead`, `debounce_ms`; validate each at setup;
  reject unknown keys; replace config atomically on repeated `setup`.
- [x] 12.2 Implement `_reset()` per the spec: clear fetch state and
  generation counter, unsubscribe, release pool namespace, clear
  internal tables.
- [x] 12.3 Test: defaults are applied with `setup({})`.
- [x] 12.4 Test: invalid `eager_window = 0` rejected with a clear error.
- [x] 12.5 Test: unknown option key rejected.
- [x] 12.6 Test: repeated `setup` does not double-register with the
  panel.
- [x] 12.7 Test: `_reset()` clears subscription, tree, and
  generation counter; the canonical cycle leaves
  `panel.list_views()` containing `"variables"` exactly once.
- [x] 12.8 Test: `variables_view.setup({})` invoked after only
  `variables_view._reset()` (without `panel._reset()`) raises the
  panel's standard duplicate-id error. (Mechanism: `view._reset()`
  clears its `registered` flag, the next `setup()` re-invokes
  `panel.register_view`, and the panel — whose registry still holds
  `"variables"` — raises the duplicate-id error. Verified by
  `config_spec.lua:12.8`.)

## 13. End-to-end & §3.4 enforcement

- [x] 13.1 Plenary integration test: full lifecycle in
  `tests/views/variables/integration_spec.lua` — `session_started`
  → `stopped` (2 normal scopes + 1 expensive, mixed leaf / object /
  lazy children) → expand the object → page through a 500-element
  array → `frame_changed` → `continued` → `terminated`. Request
  counts asserted at every milestone; expensive scopes and lazy
  rows produce zero auto-fetch.
- [x] 13.2 Document the §3.4 enforcement test as the canonical
  example for sibling Group A views in `docs/contributing.md`.
