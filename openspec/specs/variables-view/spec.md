# variables-view Specification

## Purpose
TBD - created by archiving change add-variables-view. Update Purpose after archive.
## Requirements
### Requirement: Registration with the main panel

The variables view SHALL register itself with the main panel via
`panel.register_view` with `id = "variables"`,
`name = "Variables"`, and a `render` function. It MUST also supply
`on_mount`, `on_unmount`, `on_focus`, `on_blur`, and
`on_session_event` lifecycle callbacks. Registration MUST happen at
view-module setup time, before the user opens the panel, but MUST
NOT trigger any DAP request, buffer creation, or namespace
allocation until the panel first mounts the view (per the panel's
mount-on-first-focus lifecycle).

#### Scenario: View module setup registers exactly one view
- **WHEN** `require("nvim-dapper.views.variables").setup({})` is
  invoked once
- **THEN** `panel.list_views()` contains `"variables"` exactly once

#### Scenario: View id is reserved
- **WHEN** a third-party module attempts
  `panel.register_view({ id = "variables", ... })` after this view's
  setup
- **THEN** `register_view` raises the standard duplicate-id error
  (handled by the panel)
- **AND** the variables view's registration is unchanged

#### Scenario: Module setup performs no DAP or buffer work
- **WHEN** `require("nvim-dapper.views.variables").setup({})` is
  invoked
- **THEN** no DAP request is issued
- **AND** no buffer is created
- **AND** the extmark pool has not yet been asked for a namespace

### Requirement: Subscriber id reservation

The variables view SHALL hold the session-manager subscriber id
`"variables-view"` for its exclusive use. The view MUST subscribe at
its first `on_mount` (not at module setup) and MUST unsubscribe at
`on_unmount`. Re-mount after `on_unmount` MUST re-subscribe.

#### Scenario: First mount subscribes
- **WHEN** the view is mounted for the first time
- **THEN** the session manager holds exactly one subscription under
  `subscriber_id = "variables-view"`

#### Scenario: Unmount unsubscribes
- **WHEN** the view's `on_unmount` is invoked
- **THEN** the session manager holds zero subscriptions under
  `subscriber_id = "variables-view"`

### Requirement: Single namespace from the extmark pool

The view SHALL request exactly one extmark namespace from the central
pool with concern name `"variables-view"` at first mount, and SHALL
use that single namespace for every extmark it emits (type colouring,
indent guides, expand/collapse markers, error pills, paging
affordances). The view MUST NOT call `vim.api.nvim_create_namespace`
directly.

#### Scenario: First mount requests one namespace
- **WHEN** the view is mounted for the first time
- **THEN** `extmark_pool.concern("variables-view")` has been called
  exactly once

#### Scenario: Module audit shows no direct namespace creation
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/variables/`
- **THEN** no file in that directory calls
  `vim.api.nvim_create_namespace`

### Requirement: Session state is read via accessors, not event payload

The view SHALL obtain all live session state — focused session id,
focused thread id, focused frame id, session active/inactive status —
exclusively through the session manager's pull accessors (per the
`dap-session-manager` "Synchronous pull accessors" requirement). The
view MUST NOT read the `data` field of any `dapper.SessionEvent` it
receives. Events are treated as triggers ("something changed —
re-check accessors"); accessors are the source of truth.

#### Scenario: Stopped handler reads focused frame via accessor
- **WHEN** the view receives a `stopped` event from the panel's
  re-dispatch
- **THEN** the handler reads the focused frame id via
  `session.focused_frame()` (or the equivalent accessor named by the
  session manager spec)
- **AND** the handler does not read `event.data`

#### Scenario: View source files pass the event-data CI lint
- **WHEN** the session-manager isolation lint runs against
  `lua/nvim-dapper/views/variables/`
- **THEN** no file reads the `data` field of a session event
- **AND** the lint passes

### Requirement: First-mount initial fetch when session is already active

The view SHALL, on first mount (and on re-mount after unmount),
probe session state via the session-manager accessors before
waiting for any event. If the session is active with a focused
frame, the view MUST issue the initial `scopes` request on the
next `vim.schedule` tick — without waiting for the next `stopped`
event. If the session is active but not paused (no focused frame),
the view MUST render the `session-pending` empty state and wait
for the next `stopped`. If no session is active, the view MUST
render the `no-session` empty state.

#### Scenario: Mounted while paused fetches scopes immediately
- **WHEN** a session is active and paused at frame F when the user
  first opens the panel and activates the variables view
- **THEN** the view issues exactly one `scopes` request for frame F
  on the next `vim.schedule` tick after `on_mount` returns
- **AND** the view does not wait for a fresh `stopped` event

#### Scenario: Mounted while running renders session-pending
- **WHEN** a session is active but the focused thread is running
  (no focused frame) at mount time
- **THEN** the view renders the `session-pending` empty state
- **AND** issues zero DAP requests
- **AND** issues a `scopes` request on the first subsequent
  `stopped` event

#### Scenario: Mounted with no active session renders no-session
- **WHEN** no session is active at mount time
- **THEN** the view renders the `no-session` empty state
- **AND** issues zero DAP requests

### Requirement: Subscribes to a minimal event set

The view's `on_session_event` handler SHALL act on exactly four event
kinds: `stopped`, `frame_changed`, `continued`, and `terminated`. All
other event kinds MUST be ignored. The handler MUST NOT issue a DAP
request directly inside the handler; instead it MUST enqueue work on
a scheduler that runs on `vim.schedule` so the session manager's
dispatch loop is not blocked.

#### Scenario: Stopped triggers a scopes request
- **WHEN** the session manager dispatches `stopped` for the focused
  session
- **THEN** the view enqueues a `scopes` request for the focused frame
- **AND** the `scopes` request is issued via
  `require("dap").session():request("scopes", { frameId = <id> }, cb)`
  on the next `vim.schedule` tick

#### Scenario: Frame_changed re-fetches for the new frame
- **WHEN** the session manager dispatches `frame_changed` with a new
  `frame_id`
- **THEN** the view discards the previous frame's tree state
- **AND** issues a fresh `scopes` request for the new frame

#### Scenario: Continued greys an existing tree
- **WHEN** the session manager dispatches `continued` and the view
  has a non-empty tree from a prior `stopped`
- **THEN** the view marks the tree as stale and re-renders with the
  stale state visually de-emphasised (via the
  `DapperVariablesMeta` highlight group)
- **AND** issues no DAP requests until the next `stopped`

#### Scenario: Continued with empty tree renders session-pending
- **WHEN** the session manager dispatches `continued` and the view's
  tree is empty (e.g. view was just mounted while running, or a
  prior `stopped` produced no scopes)
- **THEN** the view renders the `session-pending` empty state
- **AND** issues no DAP requests

#### Scenario: Terminated clears the tree
- **WHEN** the session manager dispatches `terminated`
- **THEN** the view clears its tree state
- **AND** renders the "no session active" empty state (see
  "Empty-state convention")

#### Scenario: Other event kinds are ignored
- **WHEN** the session manager dispatches `output` or
  `thread_changed`
- **THEN** the view issues no DAP request
- **AND** the rendered buffer is unchanged

#### Scenario: Handler does not block the dispatch loop
- **WHEN** `on_session_event` is invoked
- **THEN** the handler returns before any DAP request is issued
- **AND** the DAP request is issued from a subsequent `vim.schedule`
  callback

### Requirement: Lazy and viewport-aware fetch policy

On `stopped` or `frame_changed`, the view SHALL issue exactly one
`scopes` request and, for each returned scope where
`Scope.expensive == false`, exactly one `variables` request with
`start = 0` and `count = eager_window` (configurable, default 32).
Scopes where `Scope.expensive == true` MUST NOT trigger a `variables`
request on `stopped` or `frame_changed` and MUST render collapsed
with a visible "expensive — expand to load" affordance.

For variables with `variablesReference > 0`, children MUST NOT be
fetched on initial render. Children of such a variable MUST be
fetched only when the `expand` named action fires for that node.
Lookahead (the window-of-interest scheme below) does NOT recurse
into unexpanded children — it only triggers paging within a scope
or array that is already expanded but partially fetched.

The view SHALL maintain a single "window of interest" computed as
the union of: (a) the visible-row range in the panel window via
`vim.fn.line('w0')` and `vim.fn.line('w$')` on the panel window, and
(b) a lookahead band of `lookahead` rows above and below the cursor
(configurable, default 16). The window MUST be recomputed on a
debounced (16ms) trailing-edge schedule triggered by `CursorMoved`,
`WinScrolled`, and every render. The view MUST drain its pending
fetch queue one request at a time (no parallel fan-out).

#### Scenario: Stopped issues one scopes request and one variables request per non-expensive scope
- **WHEN** the session manager dispatches `stopped` and the adapter
  returns two non-expensive scopes
- **THEN** the count of `scopes` requests issued is exactly 1
- **AND** the count of `variables` requests issued (across both
  scopes) is exactly 2
- **AND** each `variables` request has `start = 0` and
  `count = eager_window`

#### Scenario: Expensive scope is not fetched on stopped
- **WHEN** a `stopped` event arrives and the adapter returns one
  scope with `expensive = true`
- **THEN** the view issues zero `variables` requests for that scope
  in response to the `stopped`
- **AND** the scope renders collapsed with a visible "expensive —
  expand to load" affordance

#### Scenario: Expand on expensive scope issues the variables request
- **WHEN** the user invokes the `expand` named action on an
  expensive scope
- **THEN** the view issues exactly one `variables` request for that
  scope with `start = 0` and `count = eager_window`

#### Scenario: Children of variablesReference > 0 are not fetched on render
- **WHEN** a non-expensive scope is fetched and one of its variables
  has `variablesReference = 7`
- **THEN** the view issues zero `variables` requests for reference 7
  in response to the scope fetch
- **AND** the variable renders as a collapsed node

#### Scenario: Expand fetches the children of a collapsed node
- **WHEN** the user invokes `expand` on a collapsed variable with
  `variablesReference = 7`
- **THEN** the view issues exactly one `variables` request with
  `variablesReference = 7`, `start = 0`, `count = page_size`

#### Scenario: Lookahead does not recurse into unexpanded children
- **WHEN** the cursor moves such that a collapsed
  `variablesReference > 0` node enters the window of interest
- **THEN** the view issues no `variables` request for that node's
  reference

#### Scenario: Pending fetches are drained serially
- **WHEN** two scopes are returned simultaneously and both require
  eager `variables` requests
- **THEN** the view has at most one `variables` request in flight at
  any time
- **AND** the second request is not dispatched until the first
  completes (or fails)

### Requirement: Paged fetching for large lists

The view SHALL page large lists explicitly: when a `variables`
response for an expanded node does not exhaust the parent's
`indexedVariables` (or returns a full page when the total is
unknown), the view MUST append a synthetic "Load more (<n>
remaining)" affordance row below the last fetched child.
Activating the `load-more` named action on that row MUST issue
exactly one additional `variables` request with
`start = <next offset>` and `count = page_size` (configurable,
default 100).

The view MUST NOT auto-fetch subsequent pages on scroll past the
load-more row. Paging is always explicit.

#### Scenario: First page completes and more remain
- **WHEN** the user expands a variable whose `indexedVariables` is
  500 and the first `variables` response returns 100 elements
- **THEN** a "Load more (400 remaining)" row renders below the 100
  fetched children
- **AND** no additional `variables` request has been issued

#### Scenario: Load-more action fetches the next page
- **WHEN** the user invokes `load-more` on a load-more row whose
  parent has 400 children remaining starting at offset 100
- **THEN** the view issues exactly one `variables` request with
  `start = 100` and `count = page_size`
- **AND** on response the 100 new children render in order after the
  existing children
- **AND** the load-more row updates to "Load more (300 remaining)"

#### Scenario: Final page replaces the load-more row
- **WHEN** the user invokes `load-more` and the response exhausts
  the remaining children
- **THEN** the load-more row is removed

### Requirement: Lazy-presentation variables are not auto-evaluated

The view SHALL render any variable with
`presentationHint.lazy == true` with a distinct
"(lazy — expand to evaluate)" affordance and MUST NOT
auto-evaluate it on any event. Lazy variables MUST be excluded
from the `eager_window` count for their parent (i.e. fetching N
variables returns N variables exclusive of any not-yet-evaluated
lazies). Evaluation occurs only when the user invokes `expand` on
the lazy variable's row, which issues a `variables` request for
the variable's `variablesReference`.

#### Scenario: Lazy variable is not evaluated on parent fetch
- **WHEN** a `variables` response for a scope includes a variable
  with `presentationHint.lazy = true` and
  `variablesReference = 9`
- **THEN** the view issues no `variables` request for reference 9
- **AND** the row renders with the "lazy — expand to evaluate"
  affordance

#### Scenario: Expand on a lazy variable evaluates it
- **WHEN** the user invokes `expand` on a lazy variable's row
- **THEN** exactly one `variables` request is issued for the
  variable's `variablesReference`

### Requirement: Expansion-state preservation across same-frame stops

The view SHALL preserve the set of expanded nodes across
successive `stopped` events for the same `(session_id, thread_id,
frame_id)` triple (as observed via the session manager's
accessors). Preservation MUST match nodes by **structural path**:
the ordered sequence of (parent name, child index, child name)
tuples from the root scope down to the node. When a parent has
duplicate child names, the view MUST match by position within the
parent ("Nth child of P"). When the new tree no longer contains a
previously expanded path, the expansion is silently dropped. When
the `stopped` is for a different `frame_id` (or different thread
or session), expansion state MUST be discarded.

#### Scenario: Step within a function preserves expansion
- **WHEN** the user expands `Local > obj > inner` while stopped at
  frame F
- **AND** the user steps to the next line in the same function and a
  new `stopped` arrives for the same `frame_id`
- **THEN** after the new render, `Local > obj > inner` is expanded
  again

#### Scenario: Step into a new frame resets expansion
- **WHEN** the user expands several nodes at frame F and then steps
  into a call producing a new `frame_id`
- **THEN** the rendered tree shows only scopes (all collapsed)

#### Scenario: Path no longer present is silently dropped
- **WHEN** an expanded path `Local > x` exists, the user steps
  within the same frame, and the new `scopes`/`variables` responses
  no longer include `x`
- **THEN** no error is raised and the tree renders without that path

### Requirement: Failure rendering is in-tree, never silent

The view SHALL render every failed `scopes` or `variables` request
(timeout, adapter error, invalid reference) as a visible error
row at the corresponding tree position, using the
`DapperVariablesError` highlight group with a short error message
and a retry affordance. The error row MUST be discoverable by
cursor and MUST expose the `retry` named action. The view MUST
NOT silently omit a failing node from the tree.

#### Scenario: Scopes request failure renders an error placeholder
- **WHEN** the `scopes` request issued after a `stopped` event
  fails with an adapter error
- **THEN** the panel renders a single error row at the scopes
  position with the failure message
- **AND** the row uses the `DapperVariablesError` highlight group
- **AND** invoking `retry` on the row re-issues the `scopes`
  request

#### Scenario: Variables request failure renders an error child
- **WHEN** an eager `variables` request for a scope fails
- **THEN** the scope renders expanded with a single error row as
  its only child, in place of the variables that would have been
  shown
- **AND** invoking `retry` on the row re-issues the `variables`
  request for that scope

### Requirement: Stale-response rejection via generation counter

The view SHALL maintain a monotonic generation counter. The
counter MUST be incremented whenever a `stopped`, `frame_changed`,
`continued`, or `terminated` event arrives. Every DAP request the
view issues MUST capture the current generation at issue time, and
its response handler MUST drop the response if the counter has
advanced since issue. Dropped responses MUST NOT mutate tree state
and MUST NOT trigger a re-render.

#### Scenario: Response from a previous stop is ignored
- **WHEN** the view has issued a `variables` request at generation
  3, then a new `stopped` event arrives advancing the generation
  to 4
- **AND** the generation-3 `variables` response arrives after the
  generation-4 advance
- **THEN** the response is dropped without mutating tree state

#### Scenario: Rapid stepping shows one placeholder, not flicker
- **WHEN** five successive `stopped` events arrive in rapid
  succession (e.g. the user holds the step-over key) and four of
  the five in-flight `scopes` responses are dropped as stale
- **THEN** the buffer shows the loading placeholder continuously
  across the burst (no intermediate full-tree render from any
  superseded response)
- **AND** the final render reflects only the response for the most
  recent generation

### Requirement: Type-aware value rendering with default-linked highlights

The view SHALL render each variable's value with a type-determined
highlight group from the following set, each installed via
`hi default link` at first mount:

- `DapperVariablesString`   → `String`
- `DapperVariablesNumber`   → `Number`
- `DapperVariablesBoolean`  → `Boolean`
- `DapperVariablesFunction` → `Function`
- `DapperVariablesNullish`  → `Constant`
- `DapperVariablesObject`   → `Type`
- `DapperVariablesError`    → `DiagnosticError`
- `DapperVariablesName`     → `Identifier`
- `DapperVariablesMeta`     → `Comment`

The type SHALL be derived from DAP's `Variable.type` when present;
when absent, the view MUST fall back to a heuristic on `Variable.value`
(quoted → string, `true`/`false` → boolean, `null`/`undefined` →
nullish, integer/float literal → number; otherwise object/meta). The
view MUST NOT hardcode colour values; only highlight group names.

#### Scenario: Default links install at first mount
- **WHEN** the view is mounted for the first time
- **THEN** every group in the table above exists and is linked via
  `hi default link` to its listed default

#### Scenario: Typed variable uses its group
- **WHEN** a variable has `type = "string"` and `value = "hello"`
- **THEN** the value span renders with `DapperVariablesString`

#### Scenario: Untyped variable falls back to heuristic
- **WHEN** a variable has no `type` field and `value = "false"`
- **THEN** the value span renders with `DapperVariablesBoolean`

### Requirement: Reusable view-author conventions surfaced explicitly

The view SHALL publish, in its public module API and in
`docs/contributing.md`, six named conventions for adoption by
other panel views (`add-stack-view`, `add-breakpoints-view`,
`add-watches-view`). The conventions module
(`require("nvim-dapper.views.variables.conventions")`) is the
SINGLE SOURCE OF TRUTH for the strings, marker glyphs, action
names, and highlight group names listed below. Sibling views
MUST `require` this module rather than redefine these constants
locally; the CI lint (see "CI enforcement of view ownership") MAY
be extended in sibling-view proposals to enforce this for those
views. The view module MUST NOT mutate the conventions table at
runtime; consumers receive a frozen view (e.g. via `vim.tbl_deep_extend`
into a fresh table at access time) so an accidental write from a
sibling cannot corrupt the shared surface.

1. **Tree-rendering recipe.** The exact shape of indentation
   characters, expand markers (collapsed: `▸`, expanded: `▾`),
   per-indent step width (2 columns), and the rule that indent
   guides are extmarks from the view's pool namespace (not literal
   buffer characters).
2. **Expand/collapse named-action shape.** The action names
   `expand`, `collapse`, `expand-all-children`,
   `collapse-all-children`; their handler signature
   `function(ctx, node)`; and the rule that views MUST NOT bind
   them to keys themselves.
3. **Empty-state convention.** Three named empty states:
   `no-session`, `session-pending`, `no-data`; each rendered as a
   single buffer line using the `DapperVariablesMeta` group,
   centred horizontally if the panel width exceeds the message
   length. The exact wording per state is part of the view's
   public surface and is documented in `docs/contributing.md`.
4. **Loading-state convention.** A non-blocking single-line
   placeholder rendered with `DapperVariablesMeta` at the
   position where data will appear (e.g. `  loading scopes…`).
   No spinner animation is required in v1. The placeholder MUST
   be replaced atomically on response — no flicker between
   placeholder and final rows.
5. **Jump-to-source named-action shape.** The action name
   `jump-to-source`; its handler signature
   `function(ctx, node)`; the rule that the action targets the
   "previously focused source window" tracked by the view via
   `on_focus`/`on_blur`; and the no-op-with-info-notify
   behaviour when no source location is available.
6. **Retry-on-failure named-action shape.** The action name
   `retry`; its handler signature `function(ctx, node)`; the rule
   that error rows render with `DapperVariablesError`; and the
   rule that `retry` re-issues the request associated with the
   row at the cursor. Universal across all tree-bearing views
   because all such views have failable requests.

Per-view-specific actions that are NOT conventions (e.g. paging
affordances like `load-more`, which is meaningful only for views
that page) MAY be exposed in a view's own module but MUST NOT be
added to `conventions.actions`.

#### Scenario: Conventions module exports the six convention surfaces
- **WHEN** another view module requires
  `nvim-dapper.views.variables.conventions`
- **THEN** the returned table contains fields
  `tree`, `actions`, `empty_states`, `loading`, `jump_to_source`,
  `retry` covering the six conventions above
- **AND** `conventions.actions` contains the four expand/collapse
  action names plus `jump-to-source` and `retry` — exactly six
  names, with `load-more` explicitly absent

#### Scenario: Default link for meta highlight is installed
- **WHEN** the view is mounted for the first time
- **THEN** `DapperVariablesMeta` is linked to `Comment` via
  `hi default link`

#### Scenario: Empty state renders when no session is active
- **WHEN** the view is mounted and the session manager reports no
  active session
- **THEN** the buffer contains exactly one line using the
  `no-session` wording from the conventions module
- **AND** the line uses the `DapperVariablesMeta` highlight group

#### Scenario: Empty state renders when session is active but running
- **WHEN** the view is mounted and the session manager reports an
  active session with no focused frame (thread is running)
- **THEN** the buffer contains exactly one line using the
  `session-pending` wording from the conventions module
- **AND** the line uses the `DapperVariablesMeta` highlight group

#### Scenario: Empty state renders when stopped frame has zero scopes
- **WHEN** a `stopped` event triggers a `scopes` request that
  returns an empty list
- **THEN** the buffer contains exactly one line using the
  `no-data` wording from the conventions module
- **AND** the line uses the `DapperVariablesMeta` highlight group

#### Scenario: Loading placeholder is replaced atomically
- **WHEN** a `scopes` request is in flight and the loading
  placeholder is visible
- **AND** the response arrives
- **THEN** the buffer is updated in a single edit such that no
  intermediate frame shows both the placeholder and partial
  content

### Requirement: Named-action surface

The view module SHALL expose `view.action(name, handler)` for
registering named actions and `view.dispatch(name, ctx)` for
invoking them. The following action names MUST be registered by
the view itself at module setup:

- `expand` — expand the node at the cursor.
- `collapse` — collapse the node at the cursor.
- `expand-all-children` — expand the node at the cursor and all
  of its already-fetched children (does not auto-fetch).
- `collapse-all-children` — collapse the node at the cursor and
  all descendants.
- `jump-to-source` — open the source location for the node at the
  cursor in the previously focused source window.
- `retry` — re-issue the failed request associated with the row
  at the cursor.
- `load-more` — issue the next page for the load-more row at the
  cursor.

The view MUST NOT install any keymaps for these actions. Binding
is the responsibility of `add-debugger-keybinds`. Invoking
`view.dispatch(name)` for an unregistered name MUST raise a clear
error naming the missing action.

#### Scenario: Module setup registers the seven core actions
- **WHEN** the view module is loaded and `setup({})` is invoked
- **THEN** `view.list_actions()` returns a table containing exactly
  the names `"expand"`, `"collapse"`, `"expand-all-children"`,
  `"collapse-all-children"`, `"jump-to-source"`, `"retry"`,
  `"load-more"`

#### Scenario: View installs no keymaps
- **WHEN** the view is mounted and `on_focus` returns
- **THEN** the view's buffer has no buffer-local keymaps installed
  by the view module
- **AND** no global keymaps with `<Plug>(DapperVariables...)` or
  similar plug-style mappings have been defined by the view

#### Scenario: Dispatch on unknown action raises
- **WHEN** `view.dispatch("nope", ctx)` is invoked
- **THEN** the call raises an error identifying the unknown action

### Requirement: Jump-to-source uses the previously focused source window

The view SHALL track the window that had focus immediately before
the user entered the panel window. On `on_focus`, if the
previously focused window is non-panel and `nvim_win_is_valid`
returns true and the window is in the same tabpage as the panel,
the view stores it as the "source window candidate". On
`jump-to-source`, the view validates the stored candidate (still
valid, still same tabpage, still non-panel) and uses it as the
target; otherwise the view falls back to the first non-panel
window in the current tabpage. If no non-panel window exists, the
view opens a new horizontal split above the panel.

If the node at the cursor exposes no source location, the
`jump-to-source` action MUST `vim.notify` at info level with a
message naming the node, and MUST NOT change window focus or
buffer.

#### Scenario: Jump targets the previously focused source window
- **WHEN** the user is in source window W, enters the panel via
  `:DebugPanel`, navigates to a variable with a source location,
  and invokes `jump-to-source`
- **THEN** the cursor moves to W
- **AND** W displays a buffer at the variable's source location

#### Scenario: Stored candidate gone, fallback to first non-panel window
- **WHEN** the stored source window has been closed since the user
  entered the panel
- **AND** at least one other non-panel window exists in the tabpage
- **THEN** `jump-to-source` targets that window

#### Scenario: No source location notifies and no-ops
- **WHEN** the cursor is on a row whose node has no source location
- **AND** the user invokes `jump-to-source`
- **THEN** a `vim.notify` at info level fires identifying the node
- **AND** the active window is unchanged

### Requirement: Configuration shape and validation

The view's `setup` function SHALL accept the following options,
each with a sensible default and each rejected with a clear error
at setup time if the supplied value violates the constraint:

- `eager_window` (integer ≥ 1, default 32)
- `page_size` (integer ≥ 1, default 100)
- `lookahead` (integer ≥ 0, default 16)
- `debounce_ms` (integer ≥ 0, default 16)

Unknown option keys MUST raise an error at setup naming the
unknown key. Calling `setup` a second time MUST atomically replace
the configuration (no partial-update merge surprises) and MUST NOT
re-register the view with the panel.

#### Scenario: Default config is applied with no opts
- **WHEN** `setup({})` is invoked
- **THEN** the resolved config has `eager_window = 32`,
  `page_size = 100`, `lookahead = 16`, `debounce_ms = 16`

#### Scenario: Invalid value rejected
- **WHEN** `setup({ eager_window = 0 })` is invoked
- **THEN** the call raises an error naming `eager_window` and the
  invalid value

#### Scenario: Unknown key rejected
- **WHEN** `setup({ frobnicate = true })` is invoked
- **THEN** the call raises an error naming `frobnicate`

#### Scenario: Repeated setup replaces config and does not double-register
- **WHEN** `setup({})` is invoked, then `setup({ eager_window =
  16 })` is invoked
- **THEN** `panel.list_views()` contains `"variables"` exactly
  once
- **AND** the resolved `eager_window` is 16

### Requirement: Test reset hook

The view module SHALL expose a private `_reset()` test hook that
restores the module's internal state to its post-load,
pre-`setup` form. `_reset` MUST, in this order: clear pending
fetch state and the generation counter; unsubscribe from the
session manager if subscribed; release the extmark namespace
handle back to the pool; clear all internal tables (tree state,
expansion paths, config, source-window candidate).

`variables_view._reset()` MUST NOT attempt to deregister the view
from the panel — the panel's `register_view` API is one-way and
exposes no unregister surface; deregistration happens only via
`panel._reset()`. Consequently:

- The canonical reset cycle is
  `panel._reset(); variables_view._reset(); panel.setup({}); variables_view.setup({})`.
  Either reset order between the two `_reset` calls is acceptable;
  `panel._reset()` MUST be called before either module's `setup` is
  re-invoked.
- Calling `variables_view.setup({})` after only `variables_view._reset()`
  (without also `panel._reset()`) MUST raise the panel's standard
  duplicate-id error from `register_view`. The view does not paper
  over this; the test pattern is the contract.

#### Scenario: _reset clears subscription and state
- **WHEN** the view has been set up, mounted, and received a
  `stopped` event, and `_reset()` is invoked
- **THEN** the session manager holds no subscription under
  `"variables-view"`
- **AND** the view's internal tree state is empty
- **AND** the view's generation counter is reset to its initial
  value

#### Scenario: setup after view-only reset raises duplicate-id
- **WHEN** the view is set up, then `variables_view._reset()` is
  invoked (without `panel._reset()`), then
  `variables_view.setup({})` is invoked again
- **THEN** the second `setup` raises the panel's standard
  duplicate-id error identifying `"variables"`

#### Scenario: Canonical reset cycle is clean
- **WHEN** `panel._reset()` then `variables_view._reset()` then
  `panel.setup({})` then `variables_view.setup({})` are invoked in
  that order
- **THEN** no error is raised
- **AND** `panel.list_views()` contains `"variables"` exactly once
- **AND** the session manager holds exactly one subscription under
  `"variables-view"` after the next mount

### Requirement: CI enforcement of view ownership

A CI lint MUST reject the following from any file under
`lua/nvim-dapper/views/variables/`:
- calls to `vim.api.nvim_open_win`, `vim.api.nvim_create_buf`,
  `vim.api.nvim_win_set_buf`, `:split`, or `:vsplit` (the
  existing panel-ownership rule applies to this view directory);
- calls to `vim.api.nvim_create_namespace` (the view MUST use the
  extmark pool);
- imports of `dap.listeners` or any access to `require("dap").session`
  other than the exact call shape
  `require("dap").session():request(command, args, callback)`
  (enforced by the session-manager isolation lint as modified by
  this change).

The lint MUST also reject the presence of `vim.keymap.set`,
`vim.api.nvim_buf_set_keymap`, `vim.api.nvim_set_keymap`, or `:map`-family
commands inside `lua/nvim-dapper/views/variables/` (keybinds are
owned by `add-debugger-keybinds`).

#### Scenario: View calling vim.api.nvim_create_namespace fails CI
- **WHEN** a file under `lua/nvim-dapper/views/variables/` calls
  `vim.api.nvim_create_namespace("variables-view")`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View installing a keymap fails CI
- **WHEN** a file under `lua/nvim-dapper/views/variables/` calls
  `vim.keymap.set("n", "<CR>", ...)`
- **THEN** the lint step fails identifying the file and the
  disallowed call

