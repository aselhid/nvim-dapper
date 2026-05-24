# breakpoints-view Specification

## Purpose
TBD - created by archiving change add-breakpoints-view. Update Purpose after archive.
## Requirements
### Requirement: Registration with the main panel

The breakpoints view SHALL register itself with the main panel via
`panel.register_view` with `id = "breakpoints"`,
`name = "Breakpoints"`, and a `render` function. It MUST also supply
`on_mount`, `on_unmount`, `on_focus`, `on_blur`, and
`on_session_event` lifecycle callbacks. Registration MUST happen at
view-module setup time, before the user opens the panel, but MUST
NOT trigger any DAP request, buffer creation, or namespace
allocation until the panel first mounts the view (per the panel's
mount-on-first-focus lifecycle).

#### Scenario: View module setup registers exactly one view
- **WHEN** `require("nvim-dapper.views.breakpoints").setup({})` is
  invoked once
- **THEN** `panel.list_views()` contains `"breakpoints"` exactly
  once

#### Scenario: View id is reserved
- **WHEN** a third-party module attempts
  `panel.register_view({ id = "breakpoints", ... })` after this
  view's setup
- **THEN** `register_view` raises the standard duplicate-id error
- **AND** the breakpoints view's registration is unchanged

#### Scenario: Module setup performs no DAP or buffer work
- **WHEN** `require("nvim-dapper.views.breakpoints").setup({})` is
  invoked
- **THEN** no DAP request is issued
- **AND** no buffer is created
- **AND** the extmark pool has not yet been asked for a namespace

### Requirement: Subscriber id reservation

The breakpoints view SHALL hold the session-manager subscriber id
`"breakpoints-view"` for its exclusive use. The view MUST subscribe
at its first `on_mount` (not at module setup) and MUST unsubscribe
at `on_unmount`. Re-mount after `on_unmount` MUST re-subscribe.

#### Scenario: First mount subscribes
- **WHEN** the view is mounted for the first time
- **THEN** the session manager holds exactly one subscription under
  `subscriber_id = "breakpoints-view"`

#### Scenario: Unmount unsubscribes
- **WHEN** the view's `on_unmount` is invoked
- **THEN** the session manager holds zero subscriptions under
  `subscriber_id = "breakpoints-view"`

### Requirement: Single namespace from the extmark pool

The view SHALL request exactly one extmark namespace from the
central pool with concern name `"breakpoints-view"` at first mount,
and SHALL use that single namespace for every extmark it emits
(indent guides, expand/collapse markers, enabled/verified glyphs,
condition annotations, error pills, preview placeholders). The
view MUST NOT call `vim.api.nvim_create_namespace` directly.
Source-buffer sign rendering is NOT this view's responsibility and
MUST NOT be performed from any file under
`lua/nvim-dapper/views/breakpoints/`; signs are the subject of a
separate proposal with its own concern namespace.

#### Scenario: First mount requests one namespace
- **WHEN** the view is mounted for the first time
- **THEN** `extmark_pool.concern("breakpoints-view")` has been
  called exactly once

#### Scenario: Module audit shows no direct namespace creation
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/breakpoints/`
- **THEN** no file in that directory calls
  `vim.api.nvim_create_namespace`

#### Scenario: View does not write extmarks to source buffers
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/breakpoints/`
- **THEN** no file in that directory writes extmarks to a buffer
  other than the view's own scratch buffer
- **AND** no file in that directory calls
  `vim.fn.sign_define` / `vim.fn.sign_place` / `vim.fn.sign_unplace`

### Requirement: Reuses view-conventions module

The view SHALL obtain tree/expand/empty-state/loading/jump-to-source/
retry constants by requiring
`nvim-dapper.views.conventions` and SHALL NOT redefine any
of the fields published by that module. The view SHALL reuse the
variables-view-published highlight groups (`DapperVariablesMeta`,
`DapperVariablesName`, `DapperVariablesError`).

#### Scenario: View source requires the conventions module
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/breakpoints/`
- **THEN** at least one file requires
  `"nvim-dapper.views.conventions"`

#### Scenario: View does not redefine convention fields
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/breakpoints/`
- **THEN** no file in that directory contains a local definition of
  `tree`, `actions`, `empty_states`, `loading`, `jump_to_source`,
  or `retry` shaped to shadow the conventions module's tables

### Requirement: One new highlight group for disabled state

The view SHALL introduce exactly one new highlight group,
`DapperBreakpointsDisabled`, installed via `hi default link` to
`Comment` at first mount. The group renders the primary text of
disabled breakpoint rows. No other parallel `DapperBreakpoints*`
group is introduced; verified-vs-unverified is rendered via
glyphs, and failed-to-verify is rendered via
`DapperVariablesError`.

#### Scenario: Default link is installed at first mount
- **WHEN** the view is mounted for the first time
- **THEN** `DapperBreakpointsDisabled` is linked to `Comment` via
  `hi default link`

#### Scenario: Disabled row uses the new group
- **WHEN** a breakpoint with `enabled = false` is rendered
- **THEN** the row's primary text span uses
  `DapperBreakpointsDisabled`
- **AND** the row's enabled glyph (`○`) also uses
  `DapperBreakpointsDisabled` (so disabled state is uniformly
  identifiable by either re-link of the group)

#### Scenario: Enabled row does not use the new group
- **WHEN** a breakpoint with `enabled = true` is rendered
- **THEN** the row's primary text span does not use
  `DapperBreakpointsDisabled`

#### Scenario: No other DapperBreakpoints* groups are introduced
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/breakpoints/`
- **THEN** the only highlight group whose name begins with
  `DapperBreakpoints` and is defined or `hi default link`-ed by
  the view is `DapperBreakpointsDisabled`

### Requirement: Session state is read via accessors, not event payload

The view SHALL obtain all breakpoint state through the session
manager's accessors `current_breakpoints()`,
`current_function_breakpoints()`, and
`current_exception_filters()`. The view MUST NOT read the `data`
field of any `dapper.SessionEvent` it receives. Events are
treated as triggers ("something changed — re-pull"); accessors are
the source of truth.

#### Scenario: Breakpoint handler reads state via accessors
- **WHEN** the view receives a `breakpoint` event from the panel's
  re-dispatch
- **THEN** the handler reads
  `session.current_breakpoints()`,
  `session.current_function_breakpoints()`, and
  `session.current_exception_filters()`
- **AND** the handler does not read `event.data`

#### Scenario: View source files pass the event-data CI lint
- **WHEN** the session-manager isolation lint runs against
  `lua/nvim-dapper/views/breakpoints/`
- **THEN** no file reads the `data` field of a session event
- **AND** the lint passes

### Requirement: First-mount initial render reads accessors

The view SHALL, on first mount (and on re-mount after unmount),
read the three breakpoint accessors synchronously and render. The
view MUST NOT wait for any event before the first render and MUST
NOT issue any DAP request for the list. If all three accessors
return empty arrays, the view renders the `no-data` empty state.

#### Scenario: Mounted with breakpoints already armed renders them
- **WHEN** the manager's `current_breakpoints()` returns two
  source breakpoints and the view is mounted for the first time
- **THEN** the view renders both breakpoints on the next
  `vim.schedule` tick after `on_mount` returns
- **AND** no DAP request is issued

#### Scenario: Mounted with no breakpoints anywhere renders no-data
- **WHEN** all three accessors return empty arrays at mount time
- **THEN** the view renders the `no-data` empty state
- **AND** issues zero DAP requests

### Requirement: Subscribes to a minimal event set

The view's `on_session_event` handler SHALL act on exactly three
event kinds: `session_started`, `breakpoint` (the new kind
introduced by the modified `dap-session-manager` capability), and
`session_terminated` (the canonical name exported by
`lua/nvim-dapper/session/events.lua`; never `terminated`). All
other event kinds MUST be ignored. The handler MUST NOT issue a
DAP request directly inside the handler; instead it MUST enqueue
work on `vim.schedule` so the session manager's dispatch loop is
not blocked.

#### Scenario: Breakpoint event triggers re-render from accessors
- **WHEN** the session manager dispatches `breakpoint`
- **THEN** the view re-reads all three accessors on the next
  `vim.schedule` tick
- **AND** re-renders accordingly
- **AND** issues zero DAP requests

#### Scenario: Session_started triggers re-render
- **WHEN** the session manager dispatches `session_started`
- **THEN** the view re-renders from accessors (which may return
  empty arrays during the bootstrap window if no
  pre-armed-breakpoint snapshot is yet available)

#### Scenario: Session_terminated leaves list visible but disables actions
- **WHEN** the session manager dispatches `session_terminated`
- **THEN** the view re-renders from accessors (breakpoints may
  remain armed at the `nvim-dap` level even with no session)
- **AND** the view's three side-effecting actions notify-and-no-op
  on subsequent invocation while no session is active

#### Scenario: Other event kinds are ignored
- **WHEN** the session manager dispatches `stopped`, `continued`,
  `frame_changed`, `thread_changed`, `output`, `focus_changed`,
  `adapter_failed`, or `attach_failed`
- **THEN** the view issues no DAP request
- **AND** the rendered buffer is unchanged

#### Scenario: Handler does not block the dispatch loop
- **WHEN** `on_session_event` is invoked
- **THEN** the handler returns before any work that touches the
  buffer
- **AND** any side-effect (re-render, source-preview read) is
  performed from a subsequent `vim.schedule` callback

### Requirement: Side-effecting requests drain serially

The view SHALL drain its side-effecting breakpoint mutations
(`setBreakpoints` / `setFunctionBreakpoints` /
session-local exception-breakpoint helper mutations) one at a time. At most one
such mutation MUST be in flight at any time; subsequent mutations issued by
rapid keypresses MUST be queued and dispatched only after the in-flight
mutation's response (or failure) is observed. For an exception-filter mutation
that fans out to multiple target sessions, the fan-out is one logical in-flight
mutation and the queue advances only after every targeted helper callback has
fired. The view MUST NOT issue parallel
breakpoint replacement mutations, because each mutation is a wholesale
replacement of the breakpoint set for its scope, and overlapping mutations
would race against each other.

This requirement is independent of the stale-response rule: queuing prevents
concurrent mutations from being issued; the generation counter only controls
how responses are interpreted after they arrive.

#### Scenario: Two toggle-enabled invocations in rapid succession drain serially
- **WHEN** the user invokes `toggle-enabled` on row R1, then
  immediately invokes `toggle-enabled` on row R2 before R1's
  `setBreakpoints` response has arrived
- **THEN** at most one `setBreakpoints` request is in flight at
  any time
- **AND** R2's request is dispatched only after R1's response
  (or failure) is observed
- **AND** the eventual rendered state reflects both toggles
  (driven by the manager's `breakpoint` events from each
  response observation)

#### Scenario: Exception filter mutation waits behind source breakpoint mutation
- **WHEN** a source-breakpoint mutation is in flight
- **AND** the user invokes `toggle-enabled` on an exception-filter row
- **THEN** the exception-breakpoint helper is not called until the source
  mutation response or failure completes the in-flight queue item

### Requirement: View issues no DAP request for the list itself

The view SHALL NOT issue `stackTrace`, `scopes`, `variables`, `evaluate`,
`threads`, or any other DAP read-shaped request for the breakpoint list. The
view's only legitimate DAP mutation paths are the side-effecting actions:
raw `require("dap").session():request(...)` calls for `setBreakpoints` and
`setFunctionBreakpoints`, plus active session hierarchy exception-breakpoint
helpers for exception-filter `toggle-enabled` and `edit-condition`.

#### Scenario: View issues zero list-fetch DAP requests
- **WHEN** the view is mounted, receives a sequence of
  `breakpoint` events, and re-renders
- **THEN** the count of DAP requests with command in
  `{ "stackTrace", "scopes", "variables", "evaluate",
  "threads" }` issued by the view is zero

### Requirement: Lazy source-line previews

The view SHALL render each source-breakpoint row with a single-line
preview extracted from the source file at the breakpoint's line.
Preview reads MUST be performed asynchronously via `vim.uv`
(`fs_open`/`fs_read`) and MUST NOT use `vim.fn.readfile` or any
other synchronous read. The view MUST defer preview reads for rows
not currently in the window of interest (union of visible rows in
the panel window and a `lookahead` band around the cursor,
configurable; default 16). Once read, the preview is cached in the
view's state and re-used across re-renders.

If the file cannot be read (missing, permissions, IO error), the
preview slot renders as a single em-dash (`—`) in
`DapperVariablesMeta`.

#### Scenario: Preview is read lazily for off-screen rows
- **WHEN** 100 source breakpoints are armed across files that fit
  in a single render and only the first 20 rows are visible plus
  the lookahead band
- **THEN** the count of `vim.uv.fs_open` calls is bounded by the
  number of distinct source paths in the visible band + lookahead
- **AND** no synchronous read (`vim.fn.readfile`) is performed by
  the view

#### Scenario: Preview is cached across re-renders
- **WHEN** the same row remains in the window across two
  `breakpoint` events and the source file has not been modified
- **THEN** the second render does not re-issue an `fs_open` for
  that row's source path

#### Scenario: Unreadable file renders an em-dash placeholder
- **WHEN** the source path for a breakpoint cannot be read
- **THEN** the preview slot renders `—` in `DapperVariablesMeta`
- **AND** no error is raised
- **AND** the row is otherwise complete (line number, glyphs,
  condition annotation)

### Requirement: Render shape

The view SHALL render the breakpoint list with the following
top-level structure:

1. One parent row per distinct source path that has at least one
   armed source breakpoint, with its breakpoints as children.
   Source-file parents render expanded by default.
2. Exactly one parent row labelled "Function breakpoints" if any
   function breakpoints are armed, with each as a child.
3. Exactly one parent row labelled "Exception filters" if any
   exception filters are present, with each as a child.

Source-breakpoint child rows SHALL render: an enabled glyph
(`●` enabled, `○` disabled), a verified glyph (a small superscript
`✓` for verified, `✗` for failed-to-verify, blank for pending),
the line number, the lazy source-line preview, and — if a
`condition`, `hit_condition`, or `log_message` is set — a
trailing annotation in `DapperVariablesMeta`. Logpoints (rows
with `log_message != nil`) MUST render a `[log]` prefix on the
annotation. Disabled rows MUST render their primary text via
`DapperBreakpointsDisabled`. Failed-to-verify rows MUST render
their `message` (if present) via `DapperVariablesError`.

Function-breakpoint child rows render the function name, the
enabled glyph, the verified glyph, and the optional condition.

Exception-filter child rows render the filter label, the enabled
glyph, and (if `supports_condition`) the optional condition.

#### Scenario: Source breakpoints group by file
- **WHEN** three source breakpoints are armed across two files
  (two in `a.ts`, one in `b.ts`)
- **THEN** the view renders two source-file parent rows
- **AND** `a.ts` contains two child rows
- **AND** `b.ts` contains one child row

#### Scenario: Function breakpoints render under a single parent
- **WHEN** two function breakpoints are armed
- **THEN** the view renders exactly one "Function breakpoints"
  parent row
- **AND** that row has exactly two children

#### Scenario: Disabled row uses the disabled highlight
- **WHEN** a breakpoint is rendered with `enabled = false`
- **THEN** the row's primary text span uses
  `DapperBreakpointsDisabled`

#### Scenario: Logpoint renders with [log] prefix
- **WHEN** a source breakpoint has `log_message = "x = {x}"`
- **THEN** the row renders the `[log]` prefix in the trailing
  annotation
- **AND** the annotation's text span uses `DapperVariablesMeta`

#### Scenario: Failed-to-verify row renders error message
- **WHEN** a source breakpoint has `verified = false` and a
  non-nil `message`
- **THEN** the row renders the `message` in
  `DapperVariablesError`
- **AND** the verified glyph is `✗`

### Requirement: Failure rendering is in-tree, never silent

The view SHALL render every failed side-effecting request
(`setBreakpoints` / `setFunctionBreakpoints` /
`setExceptionBreakpoints`) as a visible error annotation on the
row at which the action was invoked, using `DapperVariablesError`
with a short error message and a retry affordance. The view MUST
NOT silently swallow a failed action.

#### Scenario: Toggle failure renders an error annotation
- **WHEN** the user invokes `toggle-enabled` on a row and the
  resulting `setBreakpoints` request fails
- **THEN** the row renders an error annotation in
  `DapperVariablesError`
- **AND** invoking `retry` on the row re-issues the failed
  request

### Requirement: Stale-response rejection via generation counter

The view SHALL maintain a monotonic generation counter. The
counter MUST be incremented whenever a `breakpoint`,
`session_started`, or `session_terminated` event arrives. Every
side-effecting DAP request the view issues MUST capture the
current generation at issue time, and its response handler MUST
drop the response if the counter has advanced since issue.
Dropped responses MUST NOT mutate view state and MUST NOT
trigger a re-render.

Because a `breakpoint` event is dispatched both by adapter-fired
`event_breakpoint` AND by the manager's observation of the
view's own `set*Breakpoints` response (see the modified
`dap-session-manager` capability, "Breakpoint event signals a
re-pull"), a view that issues a `setBreakpoints` request will
typically have its in-flight response dropped as stale — because
the manager's observation of that same response bumps the
generation before the view's `request(..., cb)` callback fires.
This is intentional and correct: the view re-pulls from the
accessors on the `breakpoint` event, so the response's payload
is redundant. The view's response callback is responsible only
for rendering error annotations on failure; on success the
breakpoint event drives the re-render.

#### Scenario: Stale set-breakpoints response is ignored
- **WHEN** the view has issued a `setBreakpoints` request at
  generation 2, then a `breakpoint` event arrives advancing the
  generation to 3
- **AND** the generation-2 response arrives after the advance
- **THEN** the response is dropped without mutating view state

### Requirement: Expansion-state preservation by source path

The view SHALL preserve the expansion state of source-file parent
rows across successive `breakpoint` events, keyed by source path.
Function-breakpoint and exception-filter parents preserve a
single boolean expansion state each. When a source path is no
longer present in any breakpoint, its expansion entry is silently
dropped.

#### Scenario: Source-file expansion survives a breakpoint event
- **WHEN** the user collapses the `a.ts` parent and a
  `breakpoint` event arrives that adds a new breakpoint to
  `a.ts`
- **THEN** after the re-render, the `a.ts` parent is still
  collapsed
- **AND** the new child is present beneath the (collapsed) parent

#### Scenario: Removed source path drops expansion silently
- **WHEN** the user expands `a.ts`, removes every breakpoint in
  `a.ts`, and a re-render occurs
- **THEN** no error is raised
- **AND** the rendered buffer does not contain a row for `a.ts`

#### Scenario: show_disabled=false hiding all of a file's breakpoints removes the parent
- **WHEN** every breakpoint on `a.ts` is disabled and
  `setup({ show_disabled = false })` was invoked
- **THEN** the rendered buffer does not contain a row for `a.ts`
  (the parent disappears with its only children)
- **AND** the expansion entry for `a.ts` is retained internally
  so that re-enabling any of its breakpoints (which causes a
  re-render) restores the previous expansion state

### Requirement: Named-action surface

The view module SHALL expose `view.action(name, handler)` and
`view.dispatch(name, ctx)`. The following action names MUST be
registered by the view itself at module setup:

- `expand` — expand the parent row at the cursor.
- `collapse` — collapse the parent row at the cursor.
- `expand-all-children` — expand the parent at the cursor.
- `collapse-all-children` — collapse the parent at the cursor.
- `jump-to-source` — open the source location for the row at the
  cursor (source-breakpoint rows and function-breakpoint rows
  that resolve to a source; exception filters and parent rows
  notify-and-no-op).
- `retry` — re-issue the failed side-effecting request associated
  with the row at the cursor.
- `toggle-enabled` — flip the `enabled` flag of the breakpoint at
  the cursor and issue the corresponding `set*Breakpoints`
  request.
- `remove` — drop the breakpoint at the cursor and issue the
  corresponding `set*Breakpoints` request with the row excluded.
  For source-breakpoint rows, `remove` MUST also delete the
  matching entry from `nvim-dap`'s canonical local breakpoint
  store/signs before any future Dapper re-sync from
  `require("dap.breakpoints").get()`.
- `edit-condition` — prompt via `vim.ui.input` for a new
  condition expression and issue the corresponding
  `set*Breakpoints` request. Empty input clears the condition;
  cancellation is a no-op.

The view MUST NOT install any keymaps for these actions. Binding
is the responsibility of `add-debugger-keybinds`. Invoking
`view.dispatch(name)` for an unregistered name MUST raise a clear
error naming the missing action.

The three side-effecting actions (`toggle-enabled`, `remove`,
`edit-condition`) are human tools triggered by explicit user
action. Per `project.md` §3.2, they MUST NOT show a confirmation
prompt; the §3.2 confirmation-flow requirement applies to
*agent*-proposed side-effects, not to user-keybind-driven actions.

#### Scenario: Module setup registers the nine actions
- **WHEN** the view module is loaded and `setup({})` is invoked
- **THEN** `view.list_actions()` returns a table containing
  exactly the names `"expand"`, `"collapse"`,
  `"expand-all-children"`, `"collapse-all-children"`,
  `"jump-to-source"`, `"retry"`, `"toggle-enabled"`, `"remove"`,
  `"edit-condition"`

#### Scenario: View installs no keymaps
- **WHEN** the view is mounted and `on_focus` returns
- **THEN** the view's buffer has no buffer-local keymaps
  installed by the view module
- **AND** no global keymaps with `<Plug>(DapperBreakpoints...)`
  or similar plug-style mappings have been defined by the view

#### Scenario: Dispatch on unknown action raises
- **WHEN** `view.dispatch("nope", ctx)` is invoked
- **THEN** the call raises an error identifying the unknown
  action

#### Scenario: Side-effecting actions show no confirmation prompt
- **WHEN** the user invokes `toggle-enabled`, `remove`, or
  `edit-condition` on a row
- **THEN** the view does not call `vim.ui.select`,
  `vim.ui.input` (for `toggle-enabled`/`remove`), or any other
  confirmation surface before issuing the
  `set*Breakpoints` request
- **AND** the action is identified in the spec as a *human*
  side-effecting tool per `project.md` §3.2
- **AND** `edit-condition` does use `vim.ui.input` — but only to
  collect the new expression text, not to confirm the action

#### Scenario: Side-effecting actions notify-and-no-op with no session
- **WHEN** no session is active and the user invokes
  `toggle-enabled`, `remove`, or `edit-condition` on a row
- **THEN** the view emits `vim.notify` at info level identifying
  that a session is required
- **AND** issues no DAP request

#### Scenario: Source remove persists across canonical breakpoint re-sync
- **WHEN** a source-breakpoint row is removed with `remove`
- **AND** `nvim-dap`'s local breakpoint store previously contained
  that breakpoint
- **THEN** the view deletes the matching local breakpoint entry
  and source-buffer sign from `nvim-dap`
- **AND** the view issues a `setBreakpoints` request for the
  source path with the removed row excluded
- **AND** a later Dapper re-sync from
  `require("dap.breakpoints").get()` does not restore the removed
  breakpoint

#### Scenario: edit-condition with empty input clears the condition
- **WHEN** the user invokes `edit-condition` on a row and submits
  an empty string at the `vim.ui.input` prompt
- **THEN** the view issues a `set*Breakpoints` request with
  `condition = nil` for that breakpoint

#### Scenario: edit-condition with cancellation is a no-op
- **WHEN** the user invokes `edit-condition` and cancels the
  `vim.ui.input` prompt
- **THEN** the view issues no DAP request
- **AND** the breakpoint is unchanged

### Requirement: Jump-to-source uses the previously focused source window

The view SHALL track the window that had focus immediately before
the user entered the panel window, applying the same
`on_focus`/`on_blur` bookkeeping and fallback policy published in
the view-conventions module's `jump_to_source` field.
On `jump-to-source` over a source-breakpoint or
function-breakpoint row, the view opens the row's source location
in the validated editing source window candidate, falling back to
the first eligible editing source window, then to a new horizontal
split above the panel. Dapper-owned panel/view windows, including
the console view, MUST NOT be selected as jump targets.

If the row at the cursor is a parent, an exception filter, an
empty-state line, or otherwise has no source location, the
`jump-to-source` action MUST `vim.notify` at info level and MUST
NOT change window focus or buffer.

#### Scenario: Jump targets the previously focused source window
- **WHEN** the user is in source window W, enters the panel,
  navigates to a source-breakpoint row, and invokes
  `jump-to-source`
- **THEN** the cursor moves to W
- **AND** W displays a buffer at the breakpoint's source
  location

#### Scenario: Stored candidate gone, fallback to first eligible editing source window
- **WHEN** the stored source window has been closed since the
  user entered the panel
- **AND** at least one other eligible editing source window exists in the
  tabpage
- **THEN** `jump-to-source` targets that window

#### Scenario: Console window is not a fallback jump target
- **WHEN** the stored source window has been closed since the user
  entered the panel
- **AND** the current tabpage contains a console view window before an editing
  source window in window order
- **THEN** `jump-to-source` targets the editing source window
- **AND** the console view window remains on the console buffer

#### Scenario: No source location notifies and no-ops
- **WHEN** the cursor is on a parent row, an exception filter,
  or an empty-state line and the user invokes `jump-to-source`
- **THEN** a `vim.notify` at info level fires
- **AND** the active window is unchanged

### Requirement: Configuration shape and validation

The view's `setup` function SHALL accept the following options,
each with a sensible default and each rejected with a clear
error at setup time if the supplied value violates the
constraint:

- `show_disabled` (boolean, default `true`) — when `false`,
  disabled breakpoints are hidden from the list.
- `lookahead` (integer ≥ 0, default 16)
- `debounce_ms` (integer ≥ 0, default 16)

Unknown option keys MUST raise an error at setup naming the
unknown key. Calling `setup` a second time MUST atomically
replace the configuration (no partial-update merge surprises)
and MUST NOT re-register the view with the panel.

#### Scenario: Default config is applied with no opts
- **WHEN** `setup({})` is invoked
- **THEN** the resolved config has `show_disabled = true`,
  `lookahead = 16`, `debounce_ms = 16`

#### Scenario: Invalid value rejected
- **WHEN** `setup({ debounce_ms = -1 })` is invoked
- **THEN** the call raises an error naming `debounce_ms` and
  the invalid value

#### Scenario: Unknown key rejected
- **WHEN** `setup({ frobnicate = true })` is invoked
- **THEN** the call raises an error naming `frobnicate`

#### Scenario: Repeated setup replaces config and does not double-register
- **WHEN** `setup({})` is invoked, then
  `setup({ show_disabled = false })` is invoked
- **THEN** `panel.list_views()` contains `"breakpoints"`
  exactly once
- **AND** the resolved `show_disabled` is `false`

#### Scenario: Hidden disabled breakpoints render as expected
- **WHEN** two source breakpoints exist on `a.ts`, one enabled
  and one disabled, and `setup({ show_disabled = false })` was
  invoked
- **THEN** the view renders the enabled row only
- **AND** the disabled row is absent from the rendered buffer

### Requirement: Test reset hook

The view module SHALL expose a private `_reset()` test hook that
restores the module's internal state to its post-load,
pre-`setup` form. `_reset` MUST, in this order: clear any pending
fetch / preview state and the generation counter; unsubscribe
from the session manager if subscribed; release the extmark
namespace handle back to the pool; clear all internal tables
(expansion sets, preview cache, config, source-window candidate).

`breakpoints_view._reset()` MUST NOT attempt to deregister the
view from the panel. The canonical reset cycle is
`panel._reset(); breakpoints_view._reset(); panel.setup({});
breakpoints_view.setup({})`.

#### Scenario: _reset clears subscription and state
- **WHEN** the view has been set up, mounted, and received a
  `breakpoint` event, and `_reset()` is invoked
- **THEN** the session manager holds no subscription under
  `"breakpoints-view"`
- **AND** the view's internal expansion sets and preview cache
  are empty
- **AND** the view's generation counter is reset to its initial
  value

#### Scenario: setup after view-only reset raises duplicate-id
- **WHEN** the view is set up, then
  `breakpoints_view._reset()` is invoked (without
  `panel._reset()`), then `breakpoints_view.setup({})` is
  invoked again
- **THEN** the second `setup` raises the panel's standard
  duplicate-id error identifying `"breakpoints"`

#### Scenario: Canonical reset cycle is clean
- **WHEN** `panel._reset()` then `breakpoints_view._reset()`
  then `panel.setup({})` then `breakpoints_view.setup({})` are
  invoked in that order
- **THEN** no error is raised
- **AND** `panel.list_views()` contains `"breakpoints"` exactly
  once
- **AND** the session manager holds exactly one subscription
  under `"breakpoints-view"` after the next mount

### Requirement: CI enforcement of view ownership

A CI lint MUST reject the following from any file under
`lua/nvim-dapper/views/breakpoints/`:

- calls to `vim.api.nvim_open_win`, `vim.api.nvim_create_buf`,
  `vim.api.nvim_win_set_buf`, `:split`, or `:vsplit`;
- calls to `vim.api.nvim_create_namespace`;
- imports of `dap.listeners` or any access to
  `require("dap").session` other than the exact call shape
  `require("dap").session():request(command, args, callback)`;
- calls to `vim.fn.sign_define`, `vim.fn.sign_place`, or
  `vim.fn.sign_unplace` (sign rendering is a separate concern
  with its own concern namespace);
- writes of extmarks to any buffer other than the view's own
  scratch buffer;
- local definitions of fields named `tree`, `actions`,
  `empty_states`, `loading`, `jump_to_source`, or `retry`
  shaped to shadow the view-conventions surface;
- highlight-group definitions or `hi default link` calls whose
  group name begins with `DapperBreakpoints` and is not the
  exact name `DapperBreakpointsDisabled`;
- synchronous file reads via `vim.fn.readfile`,
  `vim.fn.system("cat ...")`, or `io.open()`/`io.read()`.

The lint MUST also reject the presence of `vim.keymap.set`,
`vim.api.nvim_buf_set_keymap`, `vim.api.nvim_set_keymap`, or
`:map`-family commands inside
`lua/nvim-dapper/views/breakpoints/` (keybinds are owned by
`add-debugger-keybinds`).

#### Scenario: View calling vim.fn.sign_place fails CI
- **WHEN** a file under `lua/nvim-dapper/views/breakpoints/`
  calls `vim.fn.sign_place(...)`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View calling vim.fn.readfile fails CI
- **WHEN** a file under `lua/nvim-dapper/views/breakpoints/`
  calls `vim.fn.readfile(path)`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View writing an extmark to a non-view buffer fails CI
- **WHEN** a file under `lua/nvim-dapper/views/breakpoints/`
  calls `nvim_buf_set_extmark` with a buffer handle not equal
  to the view's own scratch buffer
- **THEN** the lint step fails identifying the file and the
  cross-buffer write

#### Scenario: View defining a parallel highlight group fails CI
- **WHEN** a file under `lua/nvim-dapper/views/breakpoints/`
  defines `DapperBreakpointsVerified` (any
  `DapperBreakpoints*` other than `DapperBreakpointsDisabled`)
- **THEN** the lint step fails identifying the file and the
  disallowed group name

#### Scenario: View installing a keymap fails CI
- **WHEN** a file under `lua/nvim-dapper/views/breakpoints/`
  calls `vim.keymap.set("n", "<CR>", ...)`
- **THEN** the lint step fails identifying the file and the
  disallowed call

### Requirement: Exception filter mutations are session-local

The breakpoints view SHALL apply exception-filter `toggle-enabled` and
`edit-condition` actions only to the active debug session hierarchy. The view
MUST use `nvim-dap` session exception-breakpoint helpers for this mutation and
MUST NOT write to `dap.defaults`, adapter defaults, Dapper configuration, or
any persistent store. If the active session has child target sessions, the view
SHALL apply the same enabled-filter set to every exception-capable session in
that active root/child hierarchy.

The view SHALL keep rendering exception filters from
`session.current_exception_filters()` and SHALL treat the session manager's
observed `breakpoint` event as the source of truth for whether the adapter
accepted the new exception-filter state.

#### Scenario: Enabling uncaught exceptions is session-local
- **WHEN** the user invokes `toggle-enabled` on the exception-filter row whose
  `filter_id` is `"uncaught"`
- **THEN** the view calls the active session's exception-breakpoint helper with
  `"uncaught"` included in the enabled filters
- **AND** the view does not mutate `require("dap").defaults`
- **AND** the view does not write any Dapper configuration or persistence file

#### Scenario: Enabling exceptions arms pwa-chrome child targets
- **GIVEN** the active `nvim-dap` session is a `pwa-chrome` root session
- **AND** the root session has a child target session that supports exception
  breakpoints
- **WHEN** the user invokes `toggle-enabled` on the exception-filter row whose
  `filter_id` is `"all"`
- **THEN** the view calls the root session's exception-breakpoint helper
- **AND** the view calls the child target session's exception-breakpoint helper
  with `"all"` included in the enabled filters

#### Scenario: Exception filter state updates after observed response
- **WHEN** the active session accepts a `setExceptionBreakpoints` request for
  an enabled exception filter
- **THEN** the session manager observes the response and dispatches a
  `breakpoint` event
- **AND** the breakpoints view re-pulls
  `session.current_exception_filters()` for the rendered enabled state

#### Scenario: Helper failure drains request queue
- **WHEN** the active session's exception-breakpoint helper raises an error or
  reports a request error
- **THEN** the view completes the in-flight side-effecting queue item
- **AND** later queued breakpoint mutations can still be dispatched
- **AND** the rendered exception-filter enabled state is not updated unless the
  session manager later observes a successful `setExceptionBreakpoints`
  response

