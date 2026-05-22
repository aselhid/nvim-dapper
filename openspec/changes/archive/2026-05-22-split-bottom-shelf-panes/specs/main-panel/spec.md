## MODIFIED Requirements

### Requirement: Single-window panel primitive

The main panel SHALL own either one or two Neovim windows at a time,
determined by the configured `layout` option (see "Configurable window
placement"). Each owned window is a **pane** and is referenced through
the panel module's internal `wins` table keyed by `"left"` and
`"right"` — no other module in `nvim-dapper` may create the panel's
windows or its per-view buffers (project.md §5). When `layout =
"single"` (the default), only `wins.left` is populated and `wins.right`
is `nil`; the panel's compatibility shim `panel.get_win()` returns
`wins.left`. When `layout = "split"`, both `wins.left` and `wins.right`
are populated and `panel.get_win()` returns the focused pane's window
(or `wins.left` when no pane currently holds focus).

Opening the panel with zero registered views MUST raise a clear error;
the panel does not create placeholder buffers it does not also own as a
view buffer. In split layout, opening with zero registered views for
either pane MUST raise a clear error naming the empty pane.

#### Scenario: Panel open in single layout creates exactly one window
- **WHEN** `:DebugPanel` is invoked with `layout = "single"` (default),
  at least one view registered, and no panel currently open
- **THEN** the panel mounts the target view's buffer BEFORE the
  placement adapter creates the window
- **AND** the placement adapter creates exactly one window and attaches
  the target view's buffer in a single step (no intermediate buffer is
  ever attached to the panel window)
- **AND** `panel.get_win()` returns that window handle
- **AND** `panel.pane_win("right")` returns `nil`

#### Scenario: Panel open in split layout creates two windows
- **WHEN** `:DebugPanel` is invoked with `layout = "split"`, at least
  one view registered per pane, and no panel currently open
- **THEN** the panel mounts each pane's target view buffer BEFORE its
  window is created
- **AND** the placement adapter creates the outer window first and
  attaches the left pane's target buffer in a single step
- **AND** a vertical split inside that window creates the right pane's
  window and attaches the right pane's target buffer in a single step
- **AND** no intermediate buffer is ever visible in either pane window
- **AND** both `panel.pane_win("left")` and `panel.pane_win("right")`
  return valid window handles
- **AND** the two pane windows occupy a 50/50 horizontal split

#### Scenario: Opening panel with zero registered views raises
- **WHEN** `:DebugPanel` or `panel.open()` is invoked with no views
  registered
- **THEN** the call raises a clear error stating that at least one view
  must be registered before the panel can be opened
- **AND** no window is created
- **AND** `panel.get_win()` continues to return `nil`

#### Scenario: Opening split layout with an empty pane raises
- **WHEN** `panel.open()` is invoked with `layout = "split"` and at
  least one pane has zero registered views
- **THEN** the call raises a clear error naming the empty pane
- **AND** no window is created
- **AND** `panel.get_win()` continues to return `nil`

#### Scenario: Panel close removes the window(s) but retains view buffers
- **WHEN** `:DebugPanelClose` is invoked with the panel open
- **THEN** every owned pane window is closed
- **AND** `panel.get_win()` returns `nil`
- **AND** `panel.pane_win("left")` and `panel.pane_win("right")` both
  return `nil`
- **AND** every previously-mounted view's scratch buffer remains valid
  (i.e. `nvim_buf_is_valid` returns true)
- **AND** no view's `on_unmount` callback is invoked

#### Scenario: User-closed pane window is detected (single layout)
- **WHEN** the user closes the panel window via `:q` rather than the
  panel's own command in `layout = "single"`
- **THEN** the panel detects the closure (via a `WinClosed` autocmd
  registered under the panel's augroup created with
  `nvim_create_augroup(name, { clear = true })`) and clears its
  `wins.left` reference
- **AND** the autocmd reads the closed window from `ev.match`, NOT
  from `nvim_get_current_win()`
- **AND** the active view's `on_blur` callback is invoked
- **AND** subsequent `:DebugPanel` opens a new window correctly

#### Scenario: User-closed pane window closes the other pane (split layout)
- **WHEN** the user closes either pane window via `:q` in
  `layout = "split"`
- **THEN** the panel detects the closure via the `WinClosed` autocmd
  and closes the surviving pane window in the same tick
- **AND** the closed pane's active view's `on_blur` callback is invoked
- **AND** the surviving pane's active view's `on_blur` callback is
  invoked
- **AND** `wins.left` and `wins.right` are both cleared
- **AND** subsequent `:DebugPanel` re-opens the panel with both panes
  restored to their last-active views

#### Scenario: WinClosed autocmd is deduplicated across repeated setup
- **WHEN** `panel.setup()` is invoked twice
- **AND** the user then closes the panel window once
- **THEN** the panel's in-panel cleanup fires exactly once (the
  `WinClosed` autocmd registered under the panel's augroup is replaced
  on each setup via the `{ clear = true }` group, not stacked)

### Requirement: View registration API

The panel SHALL expose `panel.register_view(spec)` taking a table with
required fields `id` (string, unique, kebab-case), `name` (string,
human-readable), and `render` (function), and optional callback fields
`on_mount`, `on_unmount`, `on_focus`, `on_blur`, and `on_session_event`.
The spec MAY also include an optional `pane` field with values
`"left"` or `"right"`; any other value (other than `nil`) MUST be
rejected at registration with a clear error. Registration MUST preserve
insertion order, scoped per pane: the registry MAINTAINS one
insertion-ordered list per pane (`"left"`, `"right"`) AND the global
union order. Re-registering an existing `id` MUST raise a clear error.

When `layout = "split"` is configured at `panel.setup`, a subsequent
`register_view` call whose spec omits `pane` MUST be rejected at
registration with a clear error naming the offending view id. When
`layout = "single"` is configured, `pane` is recorded but does not
affect switcher behavior — all views participate in a single switcher
list in global insertion order.

#### Scenario: Successful registration is recorded in insertion order
- **WHEN** two views with ids `"a"` then `"b"` are registered (no pane)
  in `layout = "single"`
- **THEN** `panel.list_views()` returns `{ "a", "b" }` in that order

#### Scenario: Per-pane insertion order is preserved in split layout
- **WHEN** four views are registered in the order
  `("variables", pane = "left")`,
  `("console", pane = "right")`,
  `("stack", pane = "left")`,
  `("breakpoints", pane = "left")`
  under `layout = "split"`
- **THEN** `panel.list_views("left")` returns
  `{ "variables", "stack", "breakpoints" }` in that order
- **AND** `panel.list_views("right")` returns `{ "console" }`
- **AND** `panel.list_views()` returns the global insertion order
  `{ "variables", "console", "stack", "breakpoints" }`

#### Scenario: Duplicate id is rejected
- **WHEN** a view is registered with an id matching a previously
  registered view
- **THEN** `register_view` raises an error identifying the duplicate id
- **AND** the existing registration is unchanged

#### Scenario: Missing required field is rejected
- **WHEN** `register_view` is called with a spec missing `id`, `name`,
  or `render`
- **THEN** `register_view` raises an error naming the missing field

#### Scenario: Invalid pane value is rejected
- **WHEN** `register_view` is called with `pane = "middle"` (or any
  non-`nil` value other than `"left"` / `"right"`)
- **THEN** the call raises an error identifying the invalid pane value
- **AND** no registration occurs

#### Scenario: Missing pane under split layout is rejected
- **WHEN** `panel.setup({ layout = "split" })` has been invoked and
  `register_view` is called for a spec that omits `pane`
- **THEN** the call raises an error naming the offending view id and
  stating that split layout requires a pane assignment

#### Scenario: Optional callbacks are not required
- **WHEN** a view is registered with only `id`, `name`, and `render`
  (and, in split layout, a `pane`)
- **THEN** registration succeeds
- **AND** the absent lifecycle callbacks are treated as no-ops when the
  panel would otherwise invoke them

### Requirement: View switching is O(1) and preserves view state

`panel.show_view(id)` and `panel.cycle_view(direction)` MUST switch
views in O(1) operations: `on_blur` on the outgoing view, optional
first-focus mount for the incoming view, `nvim_win_set_buf` to the
incoming buffer, winbar update, then `on_focus` on the incoming view.
View state (buffer contents, extmarks, cursor) MUST be preserved across
switches. `cycle_view(direction)` accepts exactly the literal strings
`"next"` and `"prev"`; any other value (including `nil`, `"forward"`,
`"backward"`) MUST raise a clear error naming the invalid argument.

In `layout = "split"`, switching is **pane-scoped**:
- `show_view(id)` looks up the pane that owns `id` from the registry,
  focuses that pane's window before running the switch sequence on
  that pane, and operates only on that pane's view-list. Calling
  `show_view(id)` for an id whose pane is not currently open (e.g. the
  panel is closed) MUST open the panel and activate the id in its
  owning pane.
- `cycle_view(direction)` cycles within the view list of the **focused
  pane**. If the cursor is in neither pane (e.g. in a source window),
  `cycle_view` MUST be a no-op and return without error.

In `layout = "single"`, `show_view` and `cycle_view` operate on the
single switcher list exactly as today.

#### Scenario: Switching preserves buffer contents
- **WHEN** view `A` is active and its buffer contains user-relevant
  content, then `panel.show_view("B")` is invoked, then
  `panel.show_view("A")` is invoked
- **THEN** view `A`'s buffer still contains its previous content
- **AND** view `A`'s buffer is the same buffer handle as before the
  switch

#### Scenario: Switching to the active view is a no-op
- **WHEN** view `A` is active and `panel.show_view("A")` is invoked
- **THEN** no lifecycle callback is invoked
- **AND** the relevant pane's `active_id` is unchanged

#### Scenario: Switching to an unknown id raises an error
- **WHEN** `panel.show_view("does-not-exist")` is invoked
- **THEN** the call raises an error identifying the unknown id
- **AND** the current active view in every pane is unchanged

#### Scenario: Cycling wraps at the boundaries
- **WHEN** the last-registered view in the focused pane (or the only
  switcher list in single layout) is active and `panel.cycle_view("next")`
  is invoked
- **THEN** the first-registered view in that list becomes active

#### Scenario: Cycling with zero views is a no-op
- **WHEN** `panel.cycle_view("next")` is invoked with no views registered
- **THEN** the call returns without error
- **AND** no callback is invoked

#### Scenario: Cycling with one view is a no-op
- **WHEN** `panel.cycle_view("next")` is invoked with exactly one view
  registered in the focused pane and active
- **THEN** the call returns without error
- **AND** the active view's `on_blur` and `on_focus` are not invoked

#### Scenario: Invalid cycle direction raises
- **WHEN** `panel.cycle_view("forward")` or `panel.cycle_view(nil)` is
  invoked
- **THEN** the call raises an error identifying the invalid argument

#### Scenario: show_view opens a closed panel
- **WHEN** the panel is closed and `panel.show_view("v")` is invoked
- **THEN** the panel opens at its configured placement and layout
- **AND** the requested view becomes active in its owning pane (in
  split layout, the other pane is also opened and restored to its
  last-active view)

#### Scenario: show_view in split layout focuses the owning pane
- **WHEN** `layout = "split"` is active, the panel is open, the cursor
  is in the left pane, and `panel.show_view("console")` (a right-pane
  view) is invoked
- **THEN** focus moves to the right pane's window
- **AND** the right pane's active view becomes `console`
- **AND** the left pane's active view is unchanged

#### Scenario: cycle_view from outside any pane is a no-op
- **WHEN** `layout = "split"` is active, the panel is open, the cursor
  is in a source window (neither pane), and `panel.cycle_view("next")`
  is invoked
- **THEN** the call returns without error
- **AND** neither pane's active view changes
- **AND** no lifecycle callback is invoked

#### Scenario: cycle_view in the focused pane only affects that pane
- **WHEN** `layout = "split"` is active, the cursor is in the left
  pane, and `panel.cycle_view("next")` is invoked
- **THEN** only the left pane's switcher advances by one entry
- **AND** the right pane's active view is unchanged

### Requirement: State-read accessors

The panel SHALL expose read-only accessors for consumers (statusline
integrations, future keybind module, tests):

- `panel.current_view()` returns the active view id of the **focused
  pane**, or `nil` when the panel is closed. In `layout = "single"`
  this is the single active view (unchanged behavior). In `layout =
  "split"`, when the cursor is in neither pane, it returns the
  left pane's active view as a deterministic fallback (never `nil`
  while the panel is open).
- `panel.pane_view(pane)` returns the active view id of the named pane
  (`"left"` or `"right"`), or `nil` when the panel is closed or the
  pane is not in use (e.g. `"right"` under `layout = "single"`).
- `panel.is_open()` returns `true` if any owned pane window is non-nil
  and valid; `false` otherwise.
- `panel.get_win()` returns the focused pane's window when the panel
  is open, or `wins.left` when focus is outside both panes, or `nil`
  when the panel is closed.
- `panel.pane_win(pane)` returns the named pane's window handle when
  open, or `nil`.
- `panel.list_views(pane?)` returns a shallow copy of the registration
  insertion order. With no argument, returns the global insertion
  order. With `pane = "left"` or `pane = "right"`, returns only that
  pane's insertion order (a fresh table each call; mutation MUST NOT
  affect internal state). Calling with an unknown pane name MUST
  raise.

#### Scenario: current_view returns nil when panel is closed
- **WHEN** the panel has been closed (or never opened)
- **THEN** `panel.current_view()` returns `nil`

#### Scenario: current_view returns active id while open (single layout)
- **WHEN** view `A` is active in the open single-layout panel
- **THEN** `panel.current_view()` returns `"A"`

#### Scenario: current_view returns the focused pane's view (split layout)
- **WHEN** `layout = "split"` is active, the cursor is in the right
  pane whose active view is `console`, and the left pane's active view
  is `variables`
- **THEN** `panel.current_view()` returns `"console"`

#### Scenario: pane_view exposes per-pane active view (split layout)
- **WHEN** `layout = "split"` is active, the left pane's active view is
  `variables`, and the right pane's active view is `console`
- **THEN** `panel.pane_view("left")` returns `"variables"`
- **AND** `panel.pane_view("right")` returns `"console"`

#### Scenario: pane_view returns nil for unused pane (single layout)
- **WHEN** `layout = "single"` is active and the panel is open
- **THEN** `panel.pane_view("left")` returns the single active view id
- **AND** `panel.pane_view("right")` returns `nil`

#### Scenario: list_views returns a fresh copy
- **WHEN** `panel.list_views()` is called twice
- **THEN** the two returned tables are not the same reference
- **AND** mutating one does not affect a subsequent call

#### Scenario: list_views with pane argument is pane-scoped
- **WHEN** `layout = "split"` is active and four views are registered
  (three to `"left"`, one to `"right"`)
- **THEN** `panel.list_views("left")` returns the three left-pane ids
  in registration order
- **AND** `panel.list_views("right")` returns the single right-pane id

#### Scenario: list_views with unknown pane raises
- **WHEN** `panel.list_views("middle")` is invoked
- **THEN** the call raises an error identifying the unknown pane

### Requirement: Configurable window placement

The panel SHALL accept `panel.setup({ placement, layout, height, width })` where `placement` is `"bottom"` (default), `"right"`, or `"float"`, and `layout` is `"single"` (default) or `"split"`.
Bottom and right splits MUST set `winfixheight` and `winfixwidth`
respectively on the outer panel window. Floats MUST be centered with
a rounded border. The panel MUST set `signcolumn = "no"`,
`number = false`, `relativenumber = false`, and `cursorline = true` as
window-local options on every pane window at every placement and
layout.

Defaults are:
- `"bottom"`: `height = 15` rows.
- `"right"`: `width = 60` columns.
- `"float"`: `width = 0.6`, `height = 0.4` (fractional, resolved
  against `vim.o.columns` / `vim.o.lines`), `border = "rounded"`.

When `layout = "split"` is active, the placement adapter MUST open its
outer window using the same "attach buffer before redraw" rule as
today; the split-layout layer THEN runs a `:vsplit` inside that
window, attaches the right pane's buffer in a single step, and
balances the two panes to a 50/50 horizontal split. The 50/50 ratio
is fixed in v1; geometry knobs for pane balance are out of scope.

Fractional values in `(0, 1)` MUST be treated as ratios of the
corresponding global dimension. Integer values MUST be treated as
absolute rows / columns. Values `<= 0` MUST be rejected at `setup`
with a clear error. Unknown `placement` or unknown `layout` values
MUST be rejected at `setup` with a clear error naming the offending
key and value.

#### Scenario: Default placement is bottom split, single layout
- **WHEN** `panel.setup()` is called with no `placement` or `layout`
- **THEN** opening the panel creates a horizontal split at the bottom
  of the tabpage
- **AND** the panel window has `winfixheight = true`
- **AND** only `wins.left` is populated; `wins.right` is `nil`

#### Scenario: Right placement creates a vertical split
- **WHEN** `panel.setup({ placement = "right" })` is configured and the
  panel opens
- **THEN** a vertical split is created at the right of the tabpage
- **AND** the panel window has `winfixwidth = true`

#### Scenario: Float placement is centered with rounded border
- **WHEN** `panel.setup({ placement = "float" })` is configured and the
  panel opens
- **THEN** a floating window is created via `nvim_open_win`
- **AND** its `border` configuration is `"rounded"`
- **AND** the window is centered against `vim.o.columns` and
  `vim.o.lines`

#### Scenario: Split layout creates two 50/50 panes inside the placement
- **WHEN** `panel.setup({ placement = "bottom", layout = "split" })` is
  configured and the panel opens with one view registered to each pane
- **THEN** the placement adapter creates a bottom split with the left
  pane's buffer attached in a single step
- **AND** a `:vsplit` inside that split creates the right pane's
  window with the right pane's buffer attached in a single step
- **AND** the two pane windows occupy a 50/50 horizontal split (widths
  differ by at most one column)
- **AND** both pane windows have `winfixheight = true`

#### Scenario: Window options are applied uniformly across panes
- **WHEN** the panel opens at any placement and layout
- **THEN** every owned pane window has `signcolumn = "no"`,
  `number = false`, `relativenumber = false`, and `cursorline = true`

#### Scenario: Unknown placement is rejected
- **WHEN** `panel.setup({ placement = "left" })` is invoked
- **THEN** the call raises an error identifying the unsupported value

#### Scenario: Unknown layout is rejected
- **WHEN** `panel.setup({ layout = "triple" })` is invoked
- **THEN** the call raises an error identifying the unsupported layout
  value

### Requirement: Multi-pane config shape is accepted; runtime is single-pane

`panel.setup({ panes = ... })` MUST accept the multi-pane config key.
`panes` either equals `nil` (single implicit pane — initial view
chosen by `last_active_id` or first registered) or a list of one or
two entries, each entry being a list of exactly one view id (that
pane's initial active view at open).

- When `panes` has one entry, the runtime behavior is single-pane
  (compatible with `layout = "single"`). Configuring `layout = "split"`
  alongside a single-entry `panes` MUST be rejected at `setup` with a
  clear error.
- When `panes` has two entries, `layout` MUST be `"split"` (default
  `"single"` is rejected with a clear error). The first entry seeds
  the left pane's initial view; the second entry seeds the right
  pane's initial view.
- More than two entries, or any entry containing more or fewer than
  one view id, MUST be rejected at `setup` with a clear error.

Resolution of each pane's view id against the registration table is
DEFERRED to the first `panel.open()` call. `setup` does not require
the referenced views to be registered, because users typically
configure `setup` from `init.lua` before any view module has had a
chance to call `register_view`. At `open` time, for each pane:
- if the configured id is registered AND its declared `pane` matches
  the entry's index (left/right), it is activated as that pane's
  initial view;
- if the id is unregistered, the pane falls back to `last_active_id`
  for that pane if set, otherwise to the first id in that pane's
  insertion order, and emits a single `vim.notify` warning naming the
  unresolved id;
- if the id is registered but its declared `pane` mismatches the
  entry's index, `open` MUST raise a clear error naming the id and
  the mismatch.

Once a `panes`-configured view id is successfully resolved at any
open, it overrides `last_active_id` for that pane only on that first
resolution; subsequent opens use normal last-active behavior per pane.

#### Scenario: Nil panes uses implicit single pane
- **WHEN** `panel.setup()` is invoked with `panes = nil`
- **THEN** setup succeeds
- **AND** the panel operates in single-pane mode

#### Scenario: Single-entry panes is accepted under single layout
- **WHEN** `panel.setup({ panes = { { "variables" } } })` is invoked
  with view `variables` registered
- **THEN** setup succeeds
- **AND** opening the panel activates view `variables` first

#### Scenario: Two-entry panes requires split layout
- **WHEN** `panel.setup({ panes = { { "variables" }, { "console" } } })`
  is invoked without `layout = "split"`
- **THEN** setup raises an error stating that two-entry `panes`
  requires `layout = "split"`

#### Scenario: Two-entry panes under split layout is accepted
- **WHEN** `panel.setup({ layout = "split", panes = { { "variables" }, { "console" } } })`
  is invoked
- **AND** `variables` is registered with `pane = "left"` and `console`
  is registered with `pane = "right"`
- **AND** the panel opens
- **THEN** the left pane's initial active view is `variables`
- **AND** the right pane's initial active view is `console`

#### Scenario: Three or more panes are rejected
- **WHEN** `panel.setup({ panes = { { "a" }, { "b" }, { "c" } } })`
  is invoked
- **THEN** setup raises an error stating that at most two panes are
  supported

#### Scenario: Multiple view ids in one pane are rejected
- **WHEN** `panel.setup({ panes = { { "variables", "stack" } } })` is
  invoked
- **THEN** setup raises an error stating that each pane entry must
  contain exactly one view id

#### Scenario: Pane index mismatch raises at open
- **WHEN** `panel.setup({ layout = "split", panes = { { "console" }, { "variables" } } })`
  is invoked and both views are registered, with `console` declared
  `pane = "right"` and `variables` declared `pane = "left"`
- **AND** `panel.open()` is invoked
- **THEN** the call raises an error naming the mismatched ids and
  their declared vs. configured panes

#### Scenario: panes referencing unregistered view id at setup time succeeds
- **WHEN** `panel.setup({ panes = { { "variables" } } })` is invoked
  before any view has been registered
- **THEN** setup succeeds without raising
- **AND** the unresolved id is stored as the deferred initial-view hint

#### Scenario: panes hint resolves at first open
- **WHEN** setup was called with `panes = { { "variables" } }` before
  registration
- **AND** view `variables` is later registered
- **AND** `panel.open()` is invoked
- **THEN** view `variables` is activated as the initial view
- **AND** no warning is emitted

#### Scenario: panes hint still unregistered at open time falls back
- **WHEN** setup was called with `panes = { { "missing" } }` and
  `missing` is never registered
- **AND** at least one other view is registered (`A`)
- **AND** `panel.open()` is invoked
- **THEN** the panel falls back to `last_active_id` if set, otherwise
  to the first id in `order` (`A`)
- **AND** `vim.notify` is invoked exactly once at warn level with a
  message naming `missing` as the unresolved view id

#### Scenario: panes hint survives a failed zero-views open
- **WHEN** `panel.setup({ panes = { { "variables" } } })` is invoked
  before any view is registered
- **AND** `panel.open()` is invoked, which raises per "Opening panel
  with zero registered views raises"
- **THEN** the panel's deferred `panes` hint is retained
- **AND** subsequently registering `variables` and calling
  `panel.open()` activates `variables` as the initial view
- **AND** no `vim.notify` warning is emitted on the successful open

## ADDED Requirements

### Requirement: Session-event re-dispatch fans out across panes

In `layout = "split"`, the panel's session-event handler SHALL invoke
`on_session_event(buf, event, ctx)` on every *mounted* view across
both panes, in global registration order (the same order returned by
`panel.list_views()` with no argument). Pane membership MUST NOT gate
dispatch; it only gates which switcher list a view appears in. The
existing single-window re-dispatch contract (one subscription under
`"main-panel"`, idempotent across repeated `setup`, additive
unsubscribe-then-subscribe pattern) is preserved unchanged.

#### Scenario: Both panes' mounted views receive each session event
- **WHEN** `layout = "split"` is active, the left pane's `variables`
  view is mounted, the right pane's `console` view is mounted, and a
  `stopped` event fires
- **THEN** `variables.on_session_event` is invoked exactly once with
  the event
- **AND** `console.on_session_event` is invoked exactly once with the
  event
- **AND** the two invocations occur in global registration order

#### Scenario: Unmounted views in either pane do not receive events
- **WHEN** `layout = "split"` is active, only the left pane's
  `variables` view is mounted, `stack` and `console` are registered
  but never activated, and a `stopped` event fires
- **THEN** only `variables.on_session_event` is invoked
- **AND** `stack.on_session_event` and `console.on_session_event` are
  not invoked

### Requirement: Per-pane last-active view is restored on reopen

The panel SHALL retain a per-pane `last_active_id` across panel close
and reopen, scoped to the current Neovim session (cleared only at
plugin reload / `_reset()`). When the panel reopens in `layout =
"split"`, each pane SHALL restore its own `last_active_id`
independently. The existing single-pane `last_active_id` behavior is
preserved when `layout = "single"`.

#### Scenario: Split reopen restores each pane independently
- **WHEN** `layout = "split"` is active, the user activates `stack` in
  the left pane and (default) `console` in the right pane, then closes
  the panel via `:DebugPanelClose`, then reopens via `:DebugPanel`
- **THEN** the left pane reopens with `stack` active
- **AND** the right pane reopens with `console` active
- **AND** no view's `on_mount` is invoked a second time (buffers
  persist via `bufhidden = "hide"`)

#### Scenario: Per-pane last-active is independent across panes
- **WHEN** `layout = "split"` is active, the left pane cycles to
  `watches`, the user closes only via `:q` (triggering close-as-unit),
  then reopens
- **THEN** the left pane reopens with `watches` active
- **AND** the right pane's active view is unaffected by the left
  pane's cycling
