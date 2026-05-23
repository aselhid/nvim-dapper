# stack-view Specification

## Purpose
TBD - created by archiving change add-stack-view. Update Purpose after archive.
## Requirements
### Requirement: Registration with the main panel

The stack view SHALL register itself with the main panel via
`panel.register_view` with `id = "stack"`, `name = "Stack"`, and a
`render` function. It MUST also supply `on_mount`, `on_unmount`,
`on_focus`, `on_blur`, and `on_session_event` lifecycle callbacks.
Registration MUST happen at view-module setup time, before the user
opens the panel, but MUST NOT trigger any DAP request, buffer
creation, or namespace allocation until the panel first mounts the
view (per the panel's mount-on-first-focus lifecycle).

#### Scenario: View module setup registers exactly one view
- **WHEN** `require("nvim-dapper.views.stack").setup({})` is invoked
  once
- **THEN** `panel.list_views()` contains `"stack"` exactly once

#### Scenario: View id is reserved
- **WHEN** a third-party module attempts
  `panel.register_view({ id = "stack", ... })` after this view's
  setup
- **THEN** `register_view` raises the standard duplicate-id error
  (handled by the panel)
- **AND** the stack view's registration is unchanged

#### Scenario: Module setup performs no DAP or buffer work
- **WHEN** `require("nvim-dapper.views.stack").setup({})` is invoked
- **THEN** no DAP request is issued
- **AND** no buffer is created
- **AND** the extmark pool has not yet been asked for a namespace

### Requirement: Subscriber id reservation

The stack view SHALL hold the session-manager subscriber id
`"stack-view"` for its exclusive use. The view MUST subscribe at its
first `on_mount` (not at module setup) and MUST unsubscribe at
`on_unmount`. Re-mount after `on_unmount` MUST re-subscribe.

#### Scenario: First mount subscribes
- **WHEN** the view is mounted for the first time
- **THEN** the session manager holds exactly one subscription under
  `subscriber_id = "stack-view"`

#### Scenario: Unmount unsubscribes
- **WHEN** the view's `on_unmount` is invoked
- **THEN** the session manager holds zero subscriptions under
  `subscriber_id = "stack-view"`

### Requirement: Single namespace from the extmark pool

The view SHALL request exactly one extmark namespace from the central
pool with concern name `"stack-view"` at first mount, and SHALL use
that single namespace for every extmark it emits (indent guides,
expand/collapse markers, focused-frame emphasis, error pills,
load-more affordances). The view MUST NOT call
`vim.api.nvim_create_namespace` directly.

#### Scenario: First mount requests one namespace
- **WHEN** the view is mounted for the first time
- **THEN** `extmark_pool.concern("stack-view")` has been called
  exactly once

#### Scenario: Module audit shows no direct namespace creation
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/stack/`
- **THEN** no file in that directory calls
  `vim.api.nvim_create_namespace`

### Requirement: Reuses view-conventions module

The view SHALL obtain tree/expand/empty-state/loading/jump-to-source/
retry constants by requiring
`nvim-dapper.views.conventions` and SHALL NOT redefine
any of the fields published by that module. The view also SHALL
use the variables-view-published highlight groups
(`DapperVariablesMeta`, `DapperVariablesName`,
`DapperVariablesError`) and SHALL NOT introduce a parallel
`DapperStack*` family.

#### Scenario: View source requires the conventions module
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/stack/`
- **THEN** at least one file requires
  `"nvim-dapper.views.conventions"`

#### Scenario: View does not redefine convention fields
- **WHEN** static lint runs against `lua/nvim-dapper/views/stack/`
- **THEN** no file in that directory contains a local definition of
  `tree`, `actions`, `empty_states`, `loading`, `jump_to_source`,
  or `retry` shaped to shadow the conventions module's tables
- **AND** no file in that directory introduces a highlight group
  whose name begins with `DapperStack`

### Requirement: Session state is read via accessors, not event payload

The view SHALL obtain all live session state — focused session id,
focused thread id, focused frame id, session active/inactive status —
exclusively through the session manager's pull accessors. The view
MUST NOT read the `data` field of any `dapper.SessionEvent` it
receives. Events are treated as triggers; accessors are the source
of truth.

#### Scenario: Stopped handler reads focused thread via accessor
- **WHEN** the view receives a `stopped` event from the panel's
  re-dispatch
- **THEN** the handler reads the focused thread id via
  `session.current_thread()`
- **AND** the handler does not read `event.data`

#### Scenario: View source files pass the event-data CI lint
- **WHEN** the session-manager isolation lint runs against
  `lua/nvim-dapper/views/stack/`
- **THEN** no file reads the `data` field of a session event
- **AND** the lint passes

### Requirement: First-mount initial fetch when session is already active

The view SHALL, on first mount (and on re-mount after unmount),
probe session state via the session-manager accessors before
waiting for any event. If the session is active with a focused
thread that is paused, the view MUST issue the initial `stackTrace`
request on the next `vim.schedule` tick — without waiting for the
next `stopped` event. If the session is active but the focused
thread is not paused, the view MUST render the `session-pending`
empty state and wait for the next `stopped`. If no session is
active, the view MUST render the `no-session` empty state.

#### Scenario: Mounted while paused fetches stackTrace immediately
- **WHEN** a session is active and paused on thread T when the user
  first opens the panel and activates the stack view
- **THEN** the view issues exactly one `stackTrace` request for
  thread T with `startFrame = 0` and `levels = eager_window` on the
  next `vim.schedule` tick after `on_mount` returns
- **AND** the view does not wait for a fresh `stopped` event

#### Scenario: Mounted while running renders session-pending
- **WHEN** a session is active but the focused thread is running at
  mount time
- **THEN** the view renders the `session-pending` empty state
- **AND** issues zero DAP requests
- **AND** issues a `stackTrace` request on the first subsequent
  `stopped` event

#### Scenario: Mounted with no active session renders no-session
- **WHEN** no session is active at mount time
- **THEN** the view renders the `no-session` empty state
- **AND** issues zero DAP requests

### Requirement: Subscribes to a minimal event set

The view's `on_session_event` handler SHALL act on exactly five
event kinds: `stopped`, `frame_changed`, `thread_changed`,
`continued`, and `session_terminated` (the canonical name exported
by `lua/nvim-dapper/session/events.lua`; never `terminated`). All
other event kinds MUST be ignored. The handler MUST NOT issue a
DAP request directly inside the handler; instead it MUST enqueue
work on a scheduler that runs on `vim.schedule` so the session
manager's dispatch loop is not blocked.

#### Scenario: Stopped on the focused thread triggers a stackTrace request
- **WHEN** the session manager dispatches `stopped` for the focused
  thread T of the focused session
- **THEN** the view enqueues a `stackTrace` request for thread T
- **AND** the request is issued via
  `require("dap").session():request("stackTrace", { threadId = T, startFrame = 0, levels = eager_window }, cb)`
  on the next `vim.schedule` tick

#### Scenario: Stopped on a non-focused thread renders a collapsed thread row
- **WHEN** the focused thread T is currently stopped and a `stopped`
  event arrives naming a different thread U (per the session
  manager's "Stopped on a non-focused thread while focused thread
  still stopped" requirement)
- **THEN** the view records U as a known stopped thread and renders
  it as a collapsed top-level row
- **AND** the view issues no `stackTrace` request for U until the
  user expands its row

#### Scenario: Frame_changed re-emphasises without refetching
- **WHEN** the session manager dispatches `frame_changed` with a new
  `frame_id` that is in the currently rendered page of the focused
  thread's frames
- **THEN** the view re-renders to mark the new frame as the current
  frame (via the extmark emphasis)
- **AND** issues zero DAP requests

#### Scenario: Frame_changed for a frame beyond the rendered page
- **WHEN** the session manager dispatches `frame_changed` with a
  `frame_id` that belongs to the focused thread but is not in the
  currently rendered page (e.g. the user invoked `dap.up` past the
  end of the eager window)
- **THEN** the view issues zero DAP requests
- **AND** the focused-frame emphasis is dropped from the rendered
  rows (no row is highlighted as current)
- **AND** the user can reveal the new current frame by activating
  the load-more affordance — the view does NOT auto-fetch the
  containing page

#### Scenario: Thread_changed re-fetches for the new focused thread
- **WHEN** the session manager dispatches `thread_changed` such that
  the focused thread becomes U
- **THEN** the view discards U's previously-rendered (collapsed)
  state and re-issues a `stackTrace` request for U with
  `startFrame = 0` and `levels = eager_window`
- **AND** the previously focused thread's row is collapsed

#### Scenario: Continued greys an existing tree
- **WHEN** the session manager dispatches `continued` and the view
  has a non-empty tree
- **THEN** the view marks the tree as stale and re-renders with the
  stale state visually de-emphasised via `DapperVariablesMeta`
- **AND** issues no DAP requests until the next `stopped`

#### Scenario: Continued with empty tree renders session-pending
- **WHEN** the session manager dispatches `continued` and the view's
  tree is empty
- **THEN** the view renders the `session-pending` empty state
- **AND** issues no DAP requests

#### Scenario: Session_terminated clears the tree
- **WHEN** the session manager dispatches `session_terminated`
- **THEN** the view clears its tree state
- **AND** renders the `no-session` empty state

#### Scenario: Other event kinds are ignored
- **WHEN** the session manager dispatches `output`,
  `session_started`, `focus_changed`, `adapter_failed`, or
  `attach_failed`
- **THEN** the view issues no DAP request
- **AND** the rendered buffer is unchanged

#### Scenario: Handler does not block the dispatch loop
- **WHEN** `on_session_event` is invoked
- **THEN** the handler returns before any DAP request is issued
- **AND** the DAP request is issued from a subsequent `vim.schedule`
  callback

### Requirement: Lazy and viewport-aware fetch policy

The view SHALL fetch frame data lazily: exactly one `stackTrace`
request for the focused thread on each consumed event that requires
data (`stopped` for the focused thread or `thread_changed`), with
`startFrame = 0` and `levels = eager_window` (configurable, default
20). Non-focused-thread rows MUST NOT trigger any `stackTrace`
request on event handling; their frames are fetched on `expand` of
the thread row, with the same `startFrame = 0`, `levels =
eager_window` shape.

The view MUST drain its pending fetch queue one request at a time
(no parallel fan-out). The view MUST NOT recurse: frames are leaves
in the tree (no per-frame variables/scopes fetch happens in this
view — that is `variables-view`'s job).

The view SHALL maintain a single "window of interest" computed as
the union of: (a) the visible-row range in the panel window via
`vim.fn.line('w0')` and `vim.fn.line('w$')` on the panel window, and
(b) a lookahead band of `lookahead` rows above and below the cursor
(configurable, default 16). The window MUST be recomputed on a
debounced (`debounce_ms`, default 16ms) trailing-edge schedule
triggered by `CursorMoved`, `WinScrolled`, and every render. The
window of interest does NOT cause unexpanded thread rows to
auto-fetch their frames.

#### Scenario: Stopped issues exactly one stackTrace request
- **WHEN** the session manager dispatches `stopped` for the focused
  thread
- **THEN** the count of `stackTrace` requests issued is exactly 1
- **AND** the request has `startFrame = 0` and
  `levels = eager_window`

#### Scenario: Non-focused stopped thread does not auto-fetch its frames
- **WHEN** the session manager dispatches `stopped` for a
  non-focused thread U and the focused thread is currently stopped
- **THEN** the view issues zero `stackTrace` requests for U
- **AND** U renders as a collapsed thread row

#### Scenario: Expanding a thread row fetches its frames once
- **WHEN** the user invokes `expand` on a collapsed thread row for
  thread U
- **THEN** the view issues exactly one `stackTrace` request for U
  with `startFrame = 0` and `levels = eager_window`

#### Scenario: Pending fetches are drained serially
- **WHEN** the user expands two thread rows in rapid succession
- **THEN** the view has at most one `stackTrace` request in flight
  at any time
- **AND** the second request is not dispatched until the first
  completes (or fails)

#### Scenario: Lookahead does not auto-expand thread rows
- **WHEN** the cursor moves such that a collapsed thread row enters
  the window of interest
- **THEN** the view issues no `stackTrace` request for that thread

### Requirement: Paged fetching for deep stacks

The view SHALL page deep stacks explicitly: when a `stackTrace`
response for a thread does not exhaust the thread's `totalFrames`
(or returns a full page when `totalFrames` is unset), the view MUST
append a synthetic "Load more (<n> remaining)" affordance row below
the last fetched frame for that thread. Activating the `load-more`
named action on that row MUST issue exactly one additional
`stackTrace` request with `startFrame = <next offset>` and
`levels = page_size` (configurable, default 50).

The view MUST NOT auto-fetch subsequent pages on scroll past the
load-more row. Paging is always explicit. `load-more` is registered
locally on the stack view's action module and MUST NOT be added to
`conventions.actions`.

#### Scenario: First page completes and more remain
- **WHEN** the focused thread reports `totalFrames = 200` and the
  first `stackTrace` response returns 20 frames
- **THEN** a "Load more (180 remaining)" row renders below the 20
  fetched frames
- **AND** no additional `stackTrace` request has been issued

#### Scenario: Load-more action fetches the next page
- **WHEN** the user invokes `load-more` on a load-more row whose
  thread has 180 frames remaining starting at offset 20
- **THEN** the view issues exactly one `stackTrace` request with
  `startFrame = 20` and `levels = page_size`
- **AND** on response the new frames render in order after the
  existing frames
- **AND** the load-more row updates to "Load more (<remaining>)"

#### Scenario: Final page replaces the load-more row
- **WHEN** the user invokes `load-more` and the response exhausts
  the remaining frames
- **THEN** the load-more row is removed

#### Scenario: totalFrames absent and response is a full page implies more
- **WHEN** the adapter omits `totalFrames` and the response returns
  exactly `levels` frames
- **THEN** a "Load more" row is rendered optimistically with the
  remaining count rendered as `?`

### Requirement: Variable-value rendering is not applicable

The view SHALL render frame metadata only — frame name, source path,
line number, optional column. The view MUST NOT render variable
values, and the "Type-aware value rendering" requirement from the
variables-view spec is therefore NOT applicable to this view: the
view MUST NOT emit extmarks using
`DapperVariables{String,Number,Boolean,Function,Nullish,Object}`.

#### Scenario: Stack view emits no variable-value extmarks
- **WHEN** the view renders frames after a `stackTrace` response
- **THEN** no extmark uses `DapperVariablesString`,
  `DapperVariablesNumber`, `DapperVariablesBoolean`,
  `DapperVariablesFunction`, `DapperVariablesNullish`, or
  `DapperVariablesObject`

### Requirement: Failure rendering is in-tree, never silent

The view SHALL render every failed `stackTrace` request (timeout,
adapter error, invalid thread) as a visible error row at the
corresponding tree position, using `DapperVariablesError` with a
short error message and a retry affordance. The error row MUST be
discoverable by cursor and MUST expose the `retry` named action.
The view MUST NOT silently omit a failing thread from the tree.

#### Scenario: StackTrace request failure renders an error row
- **WHEN** the `stackTrace` request issued after a `stopped` event
  fails with an adapter error
- **THEN** the panel renders a single error row for the focused
  thread with the failure message
- **AND** the row uses the `DapperVariablesError` highlight group
- **AND** invoking `retry` on the row re-issues the `stackTrace`
  request

#### Scenario: Expand-thread failure renders an error child
- **WHEN** an expand-driven `stackTrace` request for a non-focused
  thread fails
- **THEN** the thread row renders expanded with a single error row
  as its only child
- **AND** invoking `retry` on the row re-issues the `stackTrace`
  request for that thread

### Requirement: Stale-response rejection via generation counter

The view SHALL maintain a monotonic generation counter. The counter
MUST be incremented whenever a `stopped`, `frame_changed`,
`thread_changed`, `continued`, or `session_terminated` event arrives.
Every DAP request the view issues MUST capture the current
generation at issue time, and its response handler MUST drop the
response if the counter has advanced since issue. Dropped responses
MUST NOT mutate tree state and MUST NOT trigger a re-render.

#### Scenario: Response from a previous stop is ignored
- **WHEN** the view has issued a `stackTrace` request at generation
  3, then a new `stopped` event arrives advancing the generation
  to 4
- **AND** the generation-3 `stackTrace` response arrives after the
  generation-4 advance
- **THEN** the response is dropped without mutating tree state

#### Scenario: Rapid stepping shows one placeholder, not flicker
- **WHEN** five successive `stopped` events arrive in rapid
  succession and four of the five in-flight `stackTrace` responses
  are dropped as stale
- **THEN** the buffer shows the loading placeholder continuously
  across the burst (no intermediate full-tree render from any
  superseded response)
- **AND** the final render reflects only the response for the most
  recent generation

### Requirement: Expansion-state preservation by thread id

The view SHALL preserve the expansion state of thread rows across
successive `stopped` events for the same `session_id`. Expansion is
keyed by `thread_id`. The currently focused thread row is rendered
expanded by default whenever it appears in the tree, regardless of
prior state. When a previously-expanded thread is no longer
observed as stopped, its expansion entry is silently dropped on the
next render. Across `thread_changed` (focus moving to a new
thread), the previously focused thread's row collapses and the new
focused thread's row expands.

#### Scenario: Step within a function preserves non-focused-thread expansion
- **WHEN** the user expands non-focused-thread U's row while
  focused thread T is paused, then T is stepped to a new line and a
  new `stopped` event arrives for T
- **THEN** after the new render, U's row is still expanded

#### Scenario: Thread_changed focus collapses old, expands new
- **WHEN** the focused thread T is rendered expanded, then a
  `thread_changed` event makes U the focused thread
- **THEN** T's row is rendered collapsed
- **AND** U's row is rendered expanded
- **AND** the view issues exactly one `stackTrace` request for U

### Requirement: Named-action surface

The view module SHALL expose `view.action(name, handler)` for
registering named actions and `view.dispatch(name, ctx)` for
invoking them. The following action names MUST be registered by the
view itself at module setup:

- `expand` — expand the thread row at the cursor.
- `collapse` — collapse the thread row at the cursor.
- `expand-all-children` — expand the thread row at the cursor and
  show all of its already-fetched frames (does not auto-fetch).
- `collapse-all-children` — collapse the thread row at the cursor.
- `jump-to-source` — open the source location for the frame at the
  cursor in the previously focused source window.
- `retry` — re-issue the failed request associated with the row at
  the cursor.
- `load-more` — issue the next page of frames for the load-more
  row at the cursor.
- `jump-to-frame` — call `session.focus_frame(frame_id)` for the
  frame at the cursor (per the modified `dap-session-manager`
  capability) AND open the frame's source location in the previously
  focused source window. The action is defined only for frame rows
  belonging to the focused thread (since `session.focus_frame`
  validates against the focused thread's observed frame ids — see
  the `dap-session-manager` capability). If the row at the cursor
  is not a frame row, or is a frame row on a non-focused thread,
  the action MUST NOT call `session.focus_frame`; instead it MUST
  `vim.notify` at info level with a message naming why the row is
  ineligible, and MUST NOT change window focus or buffer.

The view MUST NOT install any keymaps for these actions. Binding is
the responsibility of `add-debugger-keybinds`. Invoking
`view.dispatch(name)` for an unregistered name MUST raise a clear
error naming the missing action.

#### Scenario: Module setup registers the eight actions
- **WHEN** the view module is loaded and `setup({})` is invoked
- **THEN** `view.list_actions()` returns a table containing exactly
  the names `"expand"`, `"collapse"`, `"expand-all-children"`,
  `"collapse-all-children"`, `"jump-to-source"`, `"retry"`,
  `"load-more"`, `"jump-to-frame"`

#### Scenario: View installs no keymaps
- **WHEN** the view is mounted and `on_focus` returns
- **THEN** the view's buffer has no buffer-local keymaps installed
  by the view module
- **AND** no global keymaps with `<Plug>(DapperStack...)` or similar
  plug-style mappings have been defined by the view

#### Scenario: Dispatch on unknown action raises
- **WHEN** `view.dispatch("nope", ctx)` is invoked
- **THEN** the call raises an error identifying the unknown action

#### Scenario: jump-to-frame is a human-triggered side-effecting action
- **WHEN** the user invokes `jump-to-frame` on a frame row for
  frame F
- **THEN** the view calls `session.focus_frame(F)` exactly once
- **AND** does not show any confirmation prompt (per `project.md`
  §3.2, confirmation is required only for *agent*-proposed
  side-effecting tools, not for human-triggered actions)

#### Scenario: jump-to-frame also opens the source location
- **WHEN** the user invokes `jump-to-frame` on a frame row whose
  frame has a source location
- **THEN** in addition to calling `session.focus_frame(F)`, the
  view opens the frame's source location in the previously focused
  source window (same mechanism as `jump-to-source`)

#### Scenario: jump-to-frame on a non-frame row notifies and no-ops
- **WHEN** the cursor is on a thread row, load-more row, error row,
  or empty-state line and the user invokes `jump-to-frame`
- **THEN** a `vim.notify` at info level fires
- **AND** `session.focus_frame` is not called
- **AND** the active window is unchanged

#### Scenario: jump-to-frame on a non-focused-thread frame row notifies and no-ops
- **WHEN** the cursor is on a frame row belonging to a non-focused
  thread U (e.g. an expanded additional-stop row) and the user
  invokes `jump-to-frame`
- **THEN** a `vim.notify` at info level fires identifying that
  the frame belongs to a non-focused thread
- **AND** `session.focus_frame` is not called
- **AND** the active window is unchanged

### Requirement: Jump-to-source uses the previously focused source window

The view SHALL track the window that had focus immediately before
the user entered the panel window, applying the same
`on_focus`/`on_blur` bookkeeping and fallback policy *described by*
(not imported from) the view-conventions module's
`jump_to_source` field. (The conventions module publishes the
policy as data — glyphs, action names, fallback order — not as
executable logic; each consuming view implements the bookkeeping
itself per that contract.) On
`jump-to-source` over a frame row, the view opens the frame's
source location (`StackFrame.source.path`, `StackFrame.line`,
optional `StackFrame.column`) in the validated editing source
window candidate, falling back to the first eligible editing
source window in the tabpage, then to a new horizontal split above
the panel if no eligible editing source window exists. Dapper-owned
panel/view windows, including the console view, MUST NOT be
selected as jump targets.

If the row at the cursor exposes no source location (e.g. an
asynchronous-boundary virtual frame, an error row, a load-more
row), the `jump-to-source` action MUST `vim.notify` at info level
with a message naming the row, and MUST NOT change window focus or
buffer.

#### Scenario: Jump targets the previously focused source window
- **WHEN** the user is in source window W, enters the panel via
  `:DebugPanel`, navigates to a frame row with a source location,
  and invokes `jump-to-source`
- **THEN** the cursor moves to W
- **AND** W displays a buffer at the frame's source location

#### Scenario: Stored candidate gone, fallback to first eligible editing source window
- **WHEN** the stored source window has been closed since the user
  entered the panel
- **AND** at least one other eligible editing source window exists in the tabpage
- **THEN** `jump-to-source` targets that window

#### Scenario: Console window is not a fallback jump target
- **WHEN** the stored source window has been closed since the user
  entered the panel
- **AND** the current tabpage contains a console view window before an editing
  source window in window order
- **THEN** `jump-to-source` targets the editing source window
- **AND** the console view window remains on the console buffer

#### Scenario: No source location notifies and no-ops
- **WHEN** the cursor is on a row whose node has no source location
- **AND** the user invokes `jump-to-source`
- **THEN** a `vim.notify` at info level fires identifying the row
- **AND** the active window is unchanged

### Requirement: Configuration shape and validation

The view's `setup` function SHALL accept the following options, each
with a sensible default and each rejected with a clear error at
setup time if the supplied value violates the constraint:

- `eager_window` (integer ≥ 1, default 20)
- `page_size` (integer ≥ 1, default 50)
- `lookahead` (integer ≥ 0, default 16)
- `debounce_ms` (integer ≥ 0, default 16)

Unknown option keys MUST raise an error at setup naming the unknown
key. Calling `setup` a second time MUST atomically replace the
configuration (no partial-update merge surprises) and MUST NOT
re-register the view with the panel.

#### Scenario: Default config is applied with no opts
- **WHEN** `setup({})` is invoked
- **THEN** the resolved config has `eager_window = 20`,
  `page_size = 50`, `lookahead = 16`, `debounce_ms = 16`

#### Scenario: Invalid value rejected
- **WHEN** `setup({ eager_window = 0 })` is invoked
- **THEN** the call raises an error naming `eager_window` and the
  invalid value

#### Scenario: Unknown key rejected
- **WHEN** `setup({ frobnicate = true })` is invoked
- **THEN** the call raises an error naming `frobnicate`

#### Scenario: Repeated setup replaces config and does not double-register
- **WHEN** `setup({})` is invoked, then `setup({ eager_window =
  10 })` is invoked
- **THEN** `panel.list_views()` contains `"stack"` exactly once
- **AND** the resolved `eager_window` is 10

### Requirement: Test reset hook

The view module SHALL expose a private `_reset()` test hook that
restores the module's internal state to its post-load,
pre-`setup` form. `_reset` MUST, in this order: clear pending
fetch state and the generation counter; unsubscribe from the
session manager if subscribed; release the extmark namespace
handle back to the pool; clear all internal tables (thread/frame
state, expansion sets, config, source-window candidate).

`stack_view._reset()` MUST NOT attempt to deregister the view from
the panel — the panel's `register_view` API is one-way and exposes
no unregister surface; deregistration happens only via
`panel._reset()`. Consequently:

- The canonical reset cycle is
  `panel._reset(); stack_view._reset(); panel.setup({}); stack_view.setup({})`.
- Calling `stack_view.setup({})` after only `stack_view._reset()`
  (without also `panel._reset()`) MUST raise the panel's standard
  duplicate-id error from `register_view`.

#### Scenario: _reset clears subscription and state
- **WHEN** the view has been set up, mounted, and received a
  `stopped` event, and `_reset()` is invoked
- **THEN** the session manager holds no subscription under
  `"stack-view"`
- **AND** the view's internal tree state is empty
- **AND** the view's generation counter is reset to its initial
  value

#### Scenario: setup after view-only reset raises duplicate-id
- **WHEN** the view is set up, then `stack_view._reset()` is
  invoked (without `panel._reset()`), then
  `stack_view.setup({})` is invoked again
- **THEN** the second `setup` raises the panel's standard
  duplicate-id error identifying `"stack"`

#### Scenario: Canonical reset cycle is clean
- **WHEN** `panel._reset()` then `stack_view._reset()` then
  `panel.setup({})` then `stack_view.setup({})` are invoked in
  that order
- **THEN** no error is raised
- **AND** `panel.list_views()` contains `"stack"` exactly once
- **AND** the session manager holds exactly one subscription under
  `"stack-view"` after the next mount

### Requirement: CI enforcement of view ownership

A CI lint MUST reject the following from any file under
`lua/nvim-dapper/views/stack/`:

- calls to `vim.api.nvim_open_win`, `vim.api.nvim_create_buf`,
  `vim.api.nvim_win_set_buf`, `:split`, or `:vsplit` (the
  existing panel-ownership rule applies to this view directory);
- calls to `vim.api.nvim_create_namespace` (the view MUST use the
  extmark pool);
- imports of `dap.listeners` or any access to `require("dap").session`
  other than the exact call shape
  `require("dap").session():request(command, args, callback)`
  (enforced by the session-manager isolation lint);
- local definitions of fields named `tree`, `actions`,
  `empty_states`, `loading`, `jump_to_source`, or `retry` shaped
  to shadow the view-conventions surface (the view MUST
  require the conventions module);
- highlight-group definitions or `hi default link` calls whose
  group name begins with `DapperStack`.

The lint MUST also reject the presence of `vim.keymap.set`,
`vim.api.nvim_buf_set_keymap`, `vim.api.nvim_set_keymap`, or
`:map`-family commands inside `lua/nvim-dapper/views/stack/`
(keybinds are owned by `add-debugger-keybinds`).

#### Scenario: View calling vim.api.nvim_create_namespace fails CI
- **WHEN** a file under `lua/nvim-dapper/views/stack/` calls
  `vim.api.nvim_create_namespace("stack-view")`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View installing a keymap fails CI
- **WHEN** a file under `lua/nvim-dapper/views/stack/` calls
  `vim.keymap.set("n", "<CR>", ...)`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View defining a parallel highlight group fails CI
- **WHEN** a file under `lua/nvim-dapper/views/stack/` defines
  `DapperStackFrameName` or any other group starting with
  `DapperStack`
- **THEN** the lint step fails identifying the file and the
  disallowed group name

#### Scenario: View shadowing a convention field fails CI
- **WHEN** a file under `lua/nvim-dapper/views/stack/` defines a
  local table assigning `tree`, `actions`, `empty_states`,
  `loading`, `jump_to_source`, or `retry` fields that re-implement
  the conventions module's surface
- **THEN** the lint step fails identifying the file and the
  shadowed field

