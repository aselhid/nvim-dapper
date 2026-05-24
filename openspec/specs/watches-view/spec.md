# watches-view Specification

## Purpose
TBD - created by archiving change add-watches-view. Update Purpose after archive.
## Requirements
### Requirement: Registration with the main panel

The watches view SHALL register itself with the main panel via
`panel.register_view` with `id = "watches"`, `name = "Watches"`,
and a `render` function. It MUST also supply `on_mount`,
`on_unmount`, `on_focus`, `on_blur`, and `on_session_event`
lifecycle callbacks. Registration MUST happen at view-module
setup time, before the user opens the panel, but MUST NOT
trigger any DAP request, buffer creation, or namespace
allocation until the panel first mounts the view.

#### Scenario: View module setup registers exactly one view
- **WHEN** `require("nvim-dapper.views.watches").setup({})` is
  invoked once
- **THEN** `panel.list_views()` contains `"watches"` exactly
  once

#### Scenario: View id is reserved
- **WHEN** a third-party module attempts
  `panel.register_view({ id = "watches", ... })` after this
  view's setup
- **THEN** `register_view` raises the standard duplicate-id
  error
- **AND** the watches view's registration is unchanged

#### Scenario: Module setup performs no DAP or buffer work
- **WHEN** `require("nvim-dapper.views.watches").setup({})` is
  invoked
- **THEN** no DAP request is issued
- **AND** no buffer is created
- **AND** the extmark pool has not yet been asked for a
  namespace

### Requirement: Subscriber id reservation

The watches view SHALL hold the session-manager subscriber id
`"watches-view"` for its exclusive use. The view MUST subscribe
at its first `on_mount` (not at module setup) and MUST
unsubscribe at `on_unmount`. Re-mount after `on_unmount` MUST
re-subscribe.

#### Scenario: First mount subscribes
- **WHEN** the view is mounted for the first time
- **THEN** the session manager holds exactly one subscription
  under `subscriber_id = "watches-view"`

#### Scenario: Unmount unsubscribes
- **WHEN** the view's `on_unmount` is invoked
- **THEN** the session manager holds zero subscriptions under
  `subscriber_id = "watches-view"`

### Requirement: Single namespace from the extmark pool

The view SHALL request exactly one extmark namespace from the
central pool with concern name `"watches-view"` at first mount,
and SHALL use that single namespace for every extmark it emits
(indent guides, expand/collapse markers, type-coloured value
spans, error pills, paging affordances). The view MUST NOT
call `vim.api.nvim_create_namespace` directly.

#### Scenario: First mount requests one namespace
- **WHEN** the view is mounted for the first time
- **THEN** `extmark_pool.concern("watches-view")` has been
  called exactly once

#### Scenario: Module audit shows no direct namespace creation
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/watches/`
- **THEN** no file in that directory calls
  `vim.api.nvim_create_namespace`

### Requirement: Reuses view-conventions module

The view SHALL obtain tree/expand/empty-state/loading/jump-to-source/
retry constants by requiring
`nvim-dapper.views.conventions` and SHALL NOT
redefine any of the fields published by that module. The view
SHALL reuse the variables-view-published highlight groups —
including the full type-aware family
(`DapperVariables{String,Number,Boolean,Function,Nullish,Object,
Error,Name,Meta}`) — and SHALL NOT introduce a parallel
`DapperWatches*` family.

#### Scenario: View source requires the conventions module
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/watches/`
- **THEN** at least one file requires
  `"nvim-dapper.views.conventions"`

#### Scenario: View does not redefine convention fields
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/watches/`
- **THEN** no file in that directory contains a local
  definition of `tree`, `actions`, `empty_states`, `loading`,
  `jump_to_source`, or `retry` shaped to shadow the
  conventions module's tables
- **AND** no file in that directory introduces a highlight
  group whose name begins with `DapperWatches`

### Requirement: Session state is read via accessors, not event payload

The view SHALL obtain all live session state — focused session
id, focused thread id, focused frame id, active/paused status —
exclusively through the session manager's pull accessors. The
view MUST NOT read the `data` field of any
`dapper.SessionEvent` it receives.

#### Scenario: Stopped handler reads focused frame via accessor
- **WHEN** the view receives a `stopped` event from the
  panel's re-dispatch
- **THEN** the handler reads the focused frame id via
  `session.current_frame()`
- **AND** the handler does not read `event.data`

#### Scenario: View source files pass the event-data CI lint
- **WHEN** the session-manager isolation lint runs against
  `lua/nvim-dapper/views/watches/`
- **THEN** no file reads the `data` field of a session event
- **AND** the lint passes

### Requirement: Watch list is persisted to disk

The view SHALL persist the watch list as a JSON file at
`<vim.fn.stdpath('data')>/nvim-dapper/watches.json` with the
schema `{"version": 1, "watches": [<string>, ...]}`. The view
MUST read this file once at first `setup({})` (or treat a
missing file as an empty list) and MUST rewrite the file
atomically (write-to-temp + rename) on every mutation of the
list. The directory MUST be created on first write if it does
not exist.

The persistence path SHALL be sourced from a single
module-local function `persist.file_path()` rather than
inlined at every call site, so tests can dependency-inject a
temporary path. The view MUST expose a `_set_persist_path(path)`
test hook (alongside `_reset()`) that redirects all reads and
writes to the supplied path; tests MUST use this hook to avoid
polluting the user's real `stdpath('data')` directory.

A corrupt file or a `version` other than `1` MUST be reported
via `vim.notify` at warn level, and the in-memory list MUST
start empty for the current session. The corrupt file MUST NOT
be deleted; the user can repair it manually.

#### Scenario: First setup with missing file starts empty
- **WHEN** the watches file does not exist and `setup({})` is
  invoked
- **THEN** the in-memory watch list is empty
- **AND** no error is raised

#### Scenario: Add-watch persists the new list atomically
- **WHEN** the user invokes `add-watch` with expression `e`
  and submits via the `vim.ui.input` prompt
- **THEN** the in-memory list contains `e` as the last entry
- **AND** the on-disk file is rewritten with the updated list
- **AND** the rewrite is performed via a temp file plus
  `vim.uv.fs_rename` (no in-place truncation)

#### Scenario: Corrupt file warns and starts empty
- **WHEN** the file exists but is not valid JSON when
  `setup({})` is invoked
- **THEN** the in-memory list is empty
- **AND** `vim.notify` fires at warn level identifying the
  parse failure
- **AND** the corrupt file is unchanged on disk

#### Scenario: Version mismatch warns and starts empty
- **WHEN** the file exists, parses, but `version != 1`
- **THEN** the in-memory list is empty
- **AND** `vim.notify` fires at warn level identifying the
  version mismatch

### Requirement: First-mount initial render and conditional fetch

The view SHALL, on first mount (and on re-mount after unmount),
render the persisted watch list synchronously and probe session
state via accessors. If the session is active with a focused
frame, the view MUST issue one `evaluate` request per watch on
the next `vim.schedule` tick. If the session is active but
running, the view MUST render each watch row with a loading
placeholder and wait for the next `stopped`. If no session is
active, the view MUST render each watch row with an em-dash
value placeholder (the expression is visible; the value is
unavailable).

If the watch list is empty AND the session is active AND
paused, the view MUST render the `no-data` empty state with a
hint pointing to the `add-watch` action.

#### Scenario: Mounted while paused with non-empty list evaluates each
- **WHEN** the persisted list has three watches and a session
  is active and paused at mount time
- **THEN** the view issues exactly three `evaluate` requests
  on the next `vim.schedule` tick after `on_mount` returns
- **AND** each request has `context = "watch"` and
  `frameId = current_frame()`

#### Scenario: Mounted while running renders loading placeholders
- **WHEN** a session is active but the focused thread is
  running at mount time and the list has watches
- **THEN** each watch row renders with the expression visible
  and a loading placeholder for the value
- **AND** zero DAP requests are issued

#### Scenario: Mounted with no session renders em-dash values
- **WHEN** no session is active at mount time and the list
  has watches
- **THEN** each watch row renders with the expression visible
  and a single em-dash (`—`) value in `DapperVariablesMeta`

#### Scenario: Mounted with empty list and active+paused session renders no-data
- **WHEN** the list is empty, a session is active and paused
- **THEN** the view renders the `no-data` empty state plus a
  hint pointing to `add-watch`

### Requirement: Subscribes to a minimal event set

The view's `on_session_event` handler SHALL act on exactly four
event kinds: `stopped`, `frame_changed`, `continued`, and
`session_terminated` (the canonical name exported by
`lua/nvim-dapper/session/events.lua`; never `terminated`). All
other event kinds MUST be ignored. The handler MUST NOT issue a
DAP request directly inside the handler; instead it MUST enqueue
work on `vim.schedule`.

#### Scenario: Stopped triggers one evaluate per watch
- **WHEN** the session manager dispatches `stopped` for the
  focused frame
- **THEN** the view enqueues one `evaluate` request per watch
- **AND** each request has `context = "watch"` and
  `frameId = current_frame()`

#### Scenario: Frame_changed re-evaluates for the new frame
- **WHEN** the session manager dispatches `frame_changed`
  with a new `frame_id`
- **THEN** the view discards each watch's prior child-tree
  state (if any)
- **AND** issues one fresh `evaluate` request per watch with
  the new `frameId`

#### Scenario: Continued greys all values
- **WHEN** the session manager dispatches `continued`
- **THEN** the view marks each value as stale and re-renders
  with values rendered in `DapperVariablesMeta`
- **AND** issues no DAP requests until the next `stopped`

#### Scenario: Session_terminated clears values
- **WHEN** the session manager dispatches `session_terminated`
- **THEN** each watch row re-renders with the expression
  visible and an em-dash value
- **AND** no DAP requests are issued

#### Scenario: Other event kinds are ignored
- **WHEN** the session manager dispatches `output`,
  `session_started`, `thread_changed`, `focus_changed`,
  `adapter_failed`, or `attach_failed`
- **THEN** the view issues no DAP request
- **AND** the rendered buffer is unchanged

#### Scenario: Handler does not block the dispatch loop
- **WHEN** `on_session_event` is invoked
- **THEN** the handler returns before any DAP request is
  issued
- **AND** any DAP request is issued from a subsequent
  `vim.schedule` callback

### Requirement: Lazy and viewport-aware fetch policy

On `stopped` or `frame_changed`, the view SHALL issue exactly
one `evaluate` request per watch with `context = "watch"` and
`frameId = current_frame()`. `context` is fixed to `"watch"`
(the DAP-reserved value, which lets adapters specialise — e.g.
suppressing side effects); other `evaluate` contexts (`repl`,
`hover`, `clipboard`) are out of scope for this view in v1.
Watches MUST be evaluated in list order, drained serially (at
most one DAP request in flight at a time, per the variables-view
"Lazy and viewport-aware fetch policy" requirement). The view
MUST NOT issue parallel `evaluate` requests.

For each watch whose `evaluate` response includes
`variablesReference > 0`, the row SHALL become expandable.
Children MUST NOT be fetched on the `evaluate` response.
Children of such a row MUST be fetched only when the `expand`
named action fires for that row, in which case the view issues
exactly one `variables` request with the watch's
`variablesReference`, `start = 0`, `count = page_size` —
identical in shape to the variables-view's
"Lazy and viewport-aware fetch policy" requirement.

The view SHALL maintain the variables-view's window-of-interest
computation (visible rows ∪ lookahead band) on a debounced
trailing-edge schedule. The window does NOT cause unexpanded
watch children to auto-fetch — the §3.4 "what is visible plus
small lookahead, defer the rest" contract is honoured by
deferring child fetches to explicit `expand`.

#### Scenario: Stopped issues one evaluate per watch
- **WHEN** the list contains four watches and the session
  manager dispatches `stopped`
- **THEN** the count of `evaluate` requests issued is exactly 4
- **AND** each request has `context = "watch"` and
  `frameId = current_frame()`

#### Scenario: Evaluate requests drain serially
- **WHEN** two consecutive `stopped` events arrive while four
  `evaluate` requests are pending
- **THEN** at most one DAP request is in flight at any time
- **AND** subsequent requests are issued only after the
  current one completes (or fails)

#### Scenario: variablesReference > 0 response is not auto-expanded
- **WHEN** a watch's `evaluate` response includes
  `variablesReference = 5`
- **THEN** the watch row renders as a collapsed expandable
  node
- **AND** the view issues zero `variables` requests for
  reference 5 in response to the evaluate

#### Scenario: Expand on a collapsed watch fetches children
- **WHEN** the user invokes `expand` on a collapsed watch row
  whose evaluate result had `variablesReference = 5`
- **THEN** the view issues exactly one `variables` request
  with `variablesReference = 5`, `start = 0`,
  `count = page_size`

#### Scenario: Lookahead does not recurse into unexpanded watches
- **WHEN** the cursor moves such that a collapsed expandable
  watch enters the window of interest
- **THEN** the view issues no `variables` request for that
  watch's reference

### Requirement: Paged fetching for large child lists

The view SHALL page the children of expanded watches per the
variables-view "Paged fetching for large lists" requirement:
when a `variables` response for an expanded child does not
exhaust the parent's `indexedVariables` (or returns a full
page when the total is unknown), the view MUST append a
synthetic "Load more (<n> remaining)" affordance row below the
last fetched child. Activating `load-more` MUST issue exactly
one additional `variables` request with `start = <next
offset>` and `count = page_size`. The view MUST NOT
auto-fetch subsequent pages on scroll past the load-more row.

#### Scenario: First page completes and more remain
- **WHEN** the user expands a watch whose evaluate produced a
  reference with `indexedVariables = 500` and the first
  `variables` response returns 100 elements
- **THEN** a "Load more (400 remaining)" row renders below the
  100 fetched children
- **AND** no additional `variables` request has been issued

#### Scenario: Load-more action fetches the next page
- **WHEN** the user invokes `load-more` on a load-more row
  whose parent has 400 children remaining starting at offset
  100
- **THEN** the view issues exactly one `variables` request
  with `start = 100` and `count = page_size`
- **AND** on response the 100 new children render in order
  after the existing children
- **AND** the load-more row updates to "Load more (300
  remaining)"

#### Scenario: Final page replaces the load-more row
- **WHEN** the user invokes `load-more` and the response
  exhausts the remaining children
- **THEN** the load-more row is removed

### Requirement: Lazy-presentation variables are not auto-evaluated

Within an expanded watch's child tree, the view SHALL render any
variable with `presentationHint.lazy == true` per the
variables-view "Lazy-presentation variables are not
auto-evaluated" requirement: a distinct
"(lazy — expand to evaluate)" affordance is rendered, the
variable is excluded from the `eager_window` count for its
parent, and evaluation occurs only on `expand`.

#### Scenario: Lazy child variable is not evaluated on parent fetch
- **WHEN** a `variables` response for an expanded watch
  includes a child with `presentationHint.lazy = true` and
  `variablesReference = 9`
- **THEN** the view issues no `variables` request for
  reference 9
- **AND** the child row renders with the "lazy — expand to
  evaluate" affordance

#### Scenario: Expand on a lazy child evaluates it
- **WHEN** the user invokes `expand` on a lazy child row
- **THEN** exactly one `variables` request is issued for the
  variable's `variablesReference`

### Requirement: Per-row loading placeholder

The view SHALL render a per-watch-row loading placeholder
(rather than a single view-wide placeholder) while a watch's
`evaluate` is in flight. Replacement of the placeholder by the
final value-row content MUST be atomic for that row (a single
buffer edit replaces the row).

#### Scenario: Loading placeholder is per-row
- **WHEN** four watches are pending `evaluate` and the first
  two complete before the third
- **THEN** the first two rows render their values
- **AND** the third and fourth rows still render the
  per-row loading placeholder
- **AND** no view-wide loading state is visible

#### Scenario: Placeholder-to-value transition is atomic per row
- **WHEN** a watch's `evaluate` response arrives and the
  loading placeholder is visible for that row
- **THEN** the row is updated in a single buffer edit such
  that no intermediate frame shows both the placeholder and
  partial value

### Requirement: Failure rendering is in-tree, never silent

The view SHALL render every failed DAP request (`evaluate`,
`variables`, `setVariable` is out of scope) as a visible error
row at the corresponding tree position, using
`DapperVariablesError` with a short error message and a
`retry` affordance. The view MUST NOT silently omit a failing
watch from the list.

#### Scenario: Evaluate failure renders an error row for the watch
- **WHEN** an `evaluate` request for a watch fails with an
  adapter error
- **THEN** the watch row renders with the expression visible
  and the value column showing the failure message in
  `DapperVariablesError`
- **AND** invoking `retry` on the row re-issues the
  `evaluate` request

#### Scenario: Variables failure on expanded watch renders an error child
- **WHEN** an `expand`-driven `variables` request fails
- **THEN** the watch row renders expanded with a single
  error row as its only child
- **AND** invoking `retry` on the row re-issues the
  `variables` request

### Requirement: Stale-response rejection via generation counter

The view SHALL maintain a monotonic generation counter. The
counter MUST be incremented whenever a `stopped`,
`frame_changed`, `continued`, or `session_terminated` event
arrives, and whenever a watch is added, removed, or edited.
Every DAP request the view issues MUST capture the current
generation at issue time, and its response handler MUST drop
the response if the counter has advanced since issue.

#### Scenario: Response from a previous stop is ignored
- **WHEN** the view has issued an `evaluate` request at
  generation 3, then a new `stopped` event arrives advancing
  the generation to 4
- **AND** the generation-3 response arrives after the
  generation-4 advance
- **THEN** the response is dropped without mutating tree state

#### Scenario: Response for an edited watch is dropped
- **WHEN** the view has issued an `evaluate` request for
  watch index 2 at generation 5, then the user edits watch
  index 2's expression, advancing the generation to 6
- **AND** the generation-5 response arrives after the edit
- **THEN** the response is dropped (its content does not
  appear in the rendered row)

### Requirement: Type-aware value rendering uses the variables-view groups

The view SHALL render each watch's value (and each child
variable's value) using the variables-view type-aware
highlight family per the variables-view "Type-aware value
rendering with default-linked highlights" requirement:

- `DapperVariablesString`, `DapperVariablesNumber`,
  `DapperVariablesBoolean`, `DapperVariablesFunction`,
  `DapperVariablesNullish`, `DapperVariablesObject`,
  `DapperVariablesError`, `DapperVariablesName`,
  `DapperVariablesMeta`.

The view MUST NOT define new `DapperWatches*` groups or any
parallel type-aware family.

#### Scenario: Typed value uses the variables-view group
- **WHEN** a watch's `evaluate` response has `type = "string"`
  and `result = "hello"`
- **THEN** the value span renders with
  `DapperVariablesString`

#### Scenario: No DapperWatches* groups are defined
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/watches/`
- **THEN** no file defines or `hi default link`-s a group
  whose name begins with `DapperWatches`

### Requirement: Named-action surface

The view module SHALL expose `view.action(name, handler)` and
`view.dispatch(name, ctx)`. The following actions MUST be
registered by the view at module setup:

- `expand` — expand the expandable row at the cursor (watch
  or child variable).
- `collapse` — collapse the row at the cursor.
- `expand-all-children` — expand the row at the cursor and
  all its already-fetched children.
- `collapse-all-children` — collapse the row and its
  descendants.
- `jump-to-source` — open the source location for the child
  variable row at the cursor (watch top-level rows
  notify-and-no-op).
- `retry` — re-issue the failed request associated with the
  row at the cursor.
- `load-more` — issue the next page for the load-more row at
  the cursor.
- `add-watch` — prompt via `vim.ui.input` (optionally
  pre-filled via `ctx.prefill`) for a new expression and
  append it to the list.
- `remove-watch` — remove the top-level watch at the cursor,
  or remove `ctx.index` when an explicit index is supplied.
  The action MUST no-op when the cursor row is not a
  top-level watch row.
- `edit-watch-expression` — prompt via `vim.ui.input`
  pre-filled with the current expression; replace on submit;
  no-op on cancel.

The view MUST NOT install any keymaps for these actions.
Invoking `view.dispatch(name)` for an unregistered name MUST
raise a clear error naming the missing action.

The three list-mutation actions are human tools per
`project.md` §3.2. They MUST NOT show a confirmation prompt;
the `vim.ui.input` prompt for `add-watch` and
`edit-watch-expression` is used only to collect the
expression text, not to confirm the action. Empty submits for
`add-watch` and `edit-watch-expression` are no-ops; cancel is
a no-op.

#### Scenario: Module setup registers the ten actions
- **WHEN** the view module is loaded and `setup({})` is
  invoked
- **THEN** `view.list_actions()` returns a table containing
  exactly the names `"expand"`, `"collapse"`,
  `"expand-all-children"`, `"collapse-all-children"`,
  `"jump-to-source"`, `"retry"`, `"load-more"`,
  `"add-watch"`, `"remove-watch"`,
  `"edit-watch-expression"`

#### Scenario: View installs no keymaps
- **WHEN** the view is mounted and `on_focus` returns
- **THEN** the view's buffer has no buffer-local keymaps
  installed by the view module

#### Scenario: Dispatch on unknown action raises
- **WHEN** `view.dispatch("nope", ctx)` is invoked
- **THEN** the call raises an error identifying the unknown
  action

#### Scenario: List-mutation actions show no confirmation prompt
- **WHEN** the user invokes `remove-watch` on a row
- **THEN** the view does not call `vim.ui.select` or any
  other confirmation surface before removing the watch
- **AND** the action is identified in the spec as a *human*
  side-effecting tool per `project.md` §3.2

#### Scenario: add-watch with empty submit is a no-op
- **WHEN** the user invokes `add-watch` and submits an empty
  string at the `vim.ui.input` prompt
- **THEN** the in-memory list is unchanged
- **AND** the on-disk file is not rewritten

#### Scenario: add-watch with cancel is a no-op
- **WHEN** the user invokes `add-watch` and cancels the
  `vim.ui.input` prompt
- **THEN** the in-memory list is unchanged
- **AND** the on-disk file is not rewritten

#### Scenario: add-watch with non-empty submit appends and re-evaluates
- **WHEN** the user invokes `add-watch` with expression `e`
  and a session is paused
- **THEN** `e` is appended to the in-memory list
- **AND** the on-disk file is rewritten atomically
- **AND** exactly one `evaluate` request is issued for `e`
  with `context = "watch"` and `frameId = current_frame()`
  captured at issue time (not at response time)
- **AND** the generation counter is bumped before the request
  is issued (so a subsequent step that arrives between issue
  and response advances the generation and the response is
  dropped per the stale-response rule)

#### Scenario: edit-watch-expression replaces and re-evaluates
- **WHEN** the user invokes `edit-watch-expression` on the
  watch at index 1, submits a new expression `e2`, and a
  session is paused
- **THEN** the watch at index 1 becomes `e2`
- **AND** any prior child-tree state for that index is
  discarded
- **AND** exactly one `evaluate` request is issued for `e2`

#### Scenario: remove-watch removes and persists by explicit index
- **WHEN** the user invokes `remove-watch` with `ctx.index`
  set to watch index 2 (out of three)
- **THEN** the in-memory list has two entries
- **AND** the on-disk file is rewritten atomically
- **AND** no DAP request is issued

#### Scenario: remove-watch removes and persists from cursor watch row
- **WHEN** the watches view has three watches and the cursor
  is on the second top-level watch row
- **AND** the user invokes `remove-watch` through the view
  keymap dispatch path with only `ctx.win`
- **THEN** the second watch is removed from the in-memory list
- **AND** the on-disk file is rewritten atomically
- **AND** no DAP request is issued

#### Scenario: remove-watch no-ops on child variable row
- **WHEN** the cursor is on a child variable row inside an
  expanded watch
- **AND** the user invokes `remove-watch` through the view
  keymap dispatch path with only `ctx.win`
- **THEN** the in-memory watch list is unchanged
- **AND** the on-disk file is not rewritten
- **AND** no DAP request is issued

### Requirement: Jump-to-source defers to variables-view for child rows; no-ops on watch rows

The view SHALL track the previously focused source window per
the view-conventions module's `jump_to_source` field
and policy, but candidates and fallback windows MUST be eligible
editing source windows. Dapper-owned panel/view windows, including
the console view, MUST NOT be selected as jump targets. For child
rows inside an expanded watch (the variable-tree layer),
`jump-to-source` SHALL follow the variables-view contract for that
node verbatim. For top-level watch rows (the user-typed
expression), `jump-to-source` MUST `vim.notify` at info level
naming the row and MUST NOT change window focus or buffer.

#### Scenario: Jump on a child variable row targets the source window
- **WHEN** the user is in source window W, enters the panel,
  navigates to a child variable row with a source location,
  and invokes `jump-to-source`
- **THEN** the cursor moves to W
- **AND** W displays a buffer at the variable's source
  location

#### Scenario: Console window is not a child-row fallback jump target
- **WHEN** the stored source window has been closed since the user
  entered the panel
- **AND** the current tabpage contains a console view window before an editing
  source window in window order
- **AND** the cursor is on a child variable row with a source location
- **THEN** `jump-to-source` targets the editing source window
- **AND** the console view window remains on the console buffer

#### Scenario: Jump on a top-level watch row notifies and no-ops
- **WHEN** the cursor is on a top-level watch row and the
  user invokes `jump-to-source`
- **THEN** a `vim.notify` at info level fires identifying the
  row
- **AND** the active window is unchanged

### Requirement: Configuration shape and validation

The view's `setup` function SHALL accept the following
options, each with a sensible default and each rejected with a
clear error at setup time if the supplied value violates the
constraint:

- `eager_window` (integer ≥ 1, default 32) — applies **only to
  the child variable list** of an expanded watch (mirroring the
  variables-view default). Per-watch top-level `evaluate`
  requests are NOT capped by `eager_window`: a `stopped` always
  evaluates every watch (one `evaluate` per watch, drained
  serially). Users with very long watch lists who want fewer
  requests must remove watches; there is no v1 option to evaluate
  only the visible window of watch rows.
- `page_size` (integer ≥ 1, default 100)
- `lookahead` (integer ≥ 0, default 16)
- `debounce_ms` (integer ≥ 0, default 16)
- `clear_on_terminate` (boolean, default `false`) — when
  `true`, values are cleared on `session_terminated`; when
  `false`, the last value is greyed via
  `DapperVariablesMeta` but still visible.

Unknown option keys MUST raise an error at setup naming the
unknown key. Calling `setup` a second time MUST atomically
replace the configuration (no partial-update merge surprises)
and MUST NOT re-register the view with the panel. Repeated
`setup` MUST NOT re-read the watches file (the in-memory list
is the source of truth after first load).

#### Scenario: Default config is applied with no opts
- **WHEN** `setup({})` is invoked
- **THEN** the resolved config has `eager_window = 32`,
  `page_size = 100`, `lookahead = 16`, `debounce_ms = 16`,
  `clear_on_terminate = false`

#### Scenario: Invalid value rejected
- **WHEN** `setup({ eager_window = 0 })` is invoked
- **THEN** the call raises an error naming `eager_window` and
  the invalid value

#### Scenario: Unknown key rejected
- **WHEN** `setup({ frobnicate = true })` is invoked
- **THEN** the call raises an error naming `frobnicate`

#### Scenario: Repeated setup does not re-read the watches file
- **WHEN** `setup({})` is invoked, the user invokes
  `add-watch` adding expression `e`, then `setup({})` is
  invoked again
- **THEN** the in-memory list still contains `e`
- **AND** the watches file is not re-read

### Requirement: Test reset hook

The view module SHALL expose a private `_reset()` test hook
that restores the module's internal state to its post-load,
pre-`setup` form. `_reset` MUST, in this order: clear pending
fetch state and the generation counter; unsubscribe from the
session manager if subscribed; release the extmark namespace
handle back to the pool; clear all internal tables (watch
list, value cache, child-tree state, expansion sets, config,
source-window candidate). `_reset` MUST NOT delete the
on-disk watches file.

`watches_view._reset()` MUST NOT attempt to deregister the
view from the panel. The canonical reset cycle is
`panel._reset(); watches_view._reset(); panel.setup({});
watches_view.setup({})`.

#### Scenario: _reset clears subscription and state but preserves file
- **WHEN** the view has been set up with watches on disk,
  mounted, evaluated, and `_reset()` is invoked
- **THEN** the session manager holds no subscription under
  `"watches-view"`
- **AND** the view's internal state is empty
- **AND** the on-disk watches file is unchanged
- **AND** the next `setup({})` re-reads the file and restores
  the list

#### Scenario: setup after view-only reset raises duplicate-id
- **WHEN** the view is set up, then `watches_view._reset()`
  is invoked (without `panel._reset()`), then
  `watches_view.setup({})` is invoked again
- **THEN** the second `setup` raises the panel's standard
  duplicate-id error identifying `"watches"`

#### Scenario: Canonical reset cycle is clean
- **WHEN** `panel._reset()` then `watches_view._reset()`
  then `panel.setup({})` then `watches_view.setup({})` are
  invoked in that order
- **THEN** no error is raised
- **AND** `panel.list_views()` contains `"watches"` exactly
  once
- **AND** the session manager holds exactly one subscription
  under `"watches-view"` after the next mount

### Requirement: CI enforcement of view ownership

A CI lint MUST reject the following from any file under
`lua/nvim-dapper/views/watches/`:

- calls to `vim.api.nvim_open_win`, `vim.api.nvim_create_buf`,
  `vim.api.nvim_win_set_buf`, `:split`, or `:vsplit`;
- calls to `vim.api.nvim_create_namespace`;
- imports of `dap.listeners` or any access to
  `require("dap").session` other than the exact call shape
  `require("dap").session():request(command, args, callback)`;
- local definitions of fields named `tree`, `actions`,
  `empty_states`, `loading`, `jump_to_source`, or `retry`
  shaped to shadow the view-conventions surface;
- highlight-group definitions or `hi default link` calls
  whose group name begins with `DapperWatches`;
- any call to `vim.fn.readfile`, `io.open`, `io.read`, or
  `vim.fn.system` anywhere in the watches-view directory. The
  lint cannot statically tell which file path is being read, so
  the ban is unconditional on these functions inside this
  directory. The permitted read path is a one-shot synchronous
  read via `vim.uv.fs_open`+`fs_fstat`+`fs_read` (used by
  `persist.read()` only).

The lint MUST also reject the presence of `vim.keymap.set`,
`vim.api.nvim_buf_set_keymap`, `vim.api.nvim_set_keymap`, or
`:map`-family commands inside
`lua/nvim-dapper/views/watches/` (keybinds are owned by
`add-debugger-keybinds`).

#### Scenario: View calling vim.api.nvim_create_namespace fails CI
- **WHEN** a file under `lua/nvim-dapper/views/watches/`
  calls `vim.api.nvim_create_namespace("watches-view")`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View installing a keymap fails CI
- **WHEN** a file under `lua/nvim-dapper/views/watches/`
  calls `vim.keymap.set("n", "<CR>", ...)`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View defining a parallel highlight group fails CI
- **WHEN** a file under `lua/nvim-dapper/views/watches/`
  defines `DapperWatchesValue` or any other group starting
  with `DapperWatches`
- **THEN** the lint step fails identifying the file and the
  disallowed group name

#### Scenario: View reading watches file via vim.fn.readfile fails CI
- **WHEN** a file under `lua/nvim-dapper/views/watches/`
  reads the watches file via `vim.fn.readfile(path)`
- **THEN** the lint step fails identifying the file and the
  disallowed call
