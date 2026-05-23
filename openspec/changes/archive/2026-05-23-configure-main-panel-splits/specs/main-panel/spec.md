## ADDED Requirements

### Requirement: Configurable flat split layout
The panel SHALL accept `panel.setup({ splits = ... })` where `splits`
is `nil` or a non-empty list of flat sibling split definitions. Each
split definition MUST contain exactly one of `view = <id>` or
`views = { <id>, ... }`. `view = <id>` MUST be normalized as
`views = { <id> }`. Empty `views` lists, non-string view ids, duplicate
view ids across configured splits, and unknown split definition keys
MUST be rejected with clear setup errors.

If `splits` is `nil` or omitted, the panel SHALL use one split whose
view list contains all registered views in registration order. This is
the default behavior of `require("nvim-dapper").setup({})`.

Configured view ids MAY be unresolved at setup time. Resolution is
deferred until panel open because top-level setup can run before bundled
views register themselves. At open time, every configured view id MUST be
registered or the panel MUST raise a clear error naming the unresolved id.

#### Scenario: Default setup uses one split with all views
- **WHEN** `require("nvim-dapper").setup({})` is invoked
- **AND** the bundled views register `variables`, `stack`, `watches`,
  `breakpoints`, and `console`
- **AND** the panel opens
- **THEN** exactly one panel split is created
- **AND** all registered views are available in that split's switcher

#### Scenario: Single view shorthand normalizes to a view list
- **WHEN** `panel.setup({ splits = { { view = "console" } } })` is
  invoked before `console` is registered
- **AND** `console` is later registered
- **AND** the panel opens
- **THEN** one split is created
- **AND** the split's view list is `{ "console" }`

#### Scenario: Multiple view split is switchable
- **WHEN** `panel.setup({ splits = { { views = { "variables", "watches" } } } })`
  is configured
- **AND** both views are registered
- **AND** the panel opens
- **THEN** the first split activates `variables`
- **AND** cycling in that split switches to `watches`

#### Scenario: Duplicate configured view id is rejected
- **WHEN** `panel.setup({ splits = { { view = "console" }, { view = "console" } } })`
  is invoked
- **THEN** setup raises an error naming `console` as duplicated

#### Scenario: Unresolved configured view raises at open
- **WHEN** `panel.setup({ splits = { { view = "missing" } } })` is
  invoked
- **AND** no view with id `missing` is registered
- **AND** `panel.open()` is invoked
- **THEN** the call raises an error naming `missing`
- **AND** no panel window remains open

### Requirement: Split size grammar and resolution
Each configured split MAY define `size`. If present, `size` MUST be
either a positive integer number or a positive percentage string of the
form `"<n>%"`. A number means an absolute cell count along the split
orientation. A percentage string means a percentage of the panel's
available split dimension. Numeric ratios such as `0.45`, non-integer
numbers, zero, negative numbers, malformed percentage strings, and
non-positive percentages MUST be rejected with clear errors.

When some splits omit `size`, the panel SHALL divide the remaining cells
evenly among omitted-size splits after resolving fixed cell counts and
percentages. The panel MUST ensure every split receives at least one cell.
If configured sizes exceed the available split dimension, or if the
remaining space cannot give each omitted split one cell, open MUST raise a
clear error and leave no panel split windows open.

#### Scenario: Integer size means cells
- **WHEN** `panel.setup({ splits = { { view = "stack", size = 20 }, { view = "console" } } })`
  is configured for a left-to-right placement
- **AND** both views are registered
- **AND** the panel opens
- **THEN** the `stack` split is assigned 20 columns

#### Scenario: Percentage size is explicit string
- **WHEN** `panel.setup({ splits = { { view = "variables", size = "45%" }, { view = "console" } } })`
  is configured for a left-to-right placement
- **AND** both views are registered
- **AND** the panel opens
- **THEN** the `variables` split is assigned approximately 45 percent
  of the available panel columns, subject to integer rounding

#### Scenario: Numeric ratio is rejected
- **WHEN** `panel.setup({ splits = { { view = "variables", size = 0.45 } } })`
  is invoked
- **THEN** setup raises an error stating that numeric sizes must be
  positive integers and proportional sizes must use percent strings

#### Scenario: Omitted sizes divide remaining cells
- **WHEN** three splits are configured and only the first split has
  `size = "50%"`
- **AND** the panel opens with enough space
- **THEN** the first split receives half of the available split dimension
- **AND** the second and third splits divide the remaining cells evenly

#### Scenario: Oversized layout raises without leaving windows
- **WHEN** configured split sizes require more cells than the panel has
- **AND** `panel.open()` is invoked
- **THEN** the call raises a clear size error
- **AND** `panel.is_open()` returns `false`

## MODIFIED Requirements

### Requirement: Single-window panel primitive

The main panel SHALL own one or more Neovim windows at a time. Each owned
window is a panel split and is referenced by a 1-based numeric split index.
No other module in `nvim-dapper` may create the panel's windows or its
per-view buffers (project.md §5). When `panel.splits` is omitted, only split
1 is populated and it contains all registered views. When `panel.splits`
contains N entries, splits 1 through N are populated according to that
configuration.

Opening the panel with zero registered views MUST raise a clear error. Opening
the panel with configured splits that cannot resolve to registered views MUST
raise a clear error and leave the panel closed. The panel does not create
placeholder buffers it does not also own as a view buffer.

#### Scenario: Panel open with default config creates exactly one split
- **WHEN** `:DebugPanel` is invoked with no `panel.splits` configured,
  at least one view registered, and no panel currently open
- **THEN** the panel mounts the target view's buffer BEFORE the placement
  adapter creates the window
- **AND** the placement adapter creates exactly one window and attaches
  the target view's buffer in a single step
- **AND** `panel.get_win()` returns that window handle
- **AND** `panel.split_win(1)` returns that window handle
- **AND** `panel.split_win(2)` returns `nil`

#### Scenario: Panel open with configured splits creates one window per split
- **WHEN** `:DebugPanel` is invoked with `panel.splits` containing three
  valid split definitions, at least one registered view per split, and no
  panel currently open
- **THEN** the panel mounts each split's target view buffer BEFORE its
  window is created
- **AND** three split windows are created inside the placement region
- **AND** no intermediate buffer is ever visible in any split window
- **AND** `panel.split_win(1)`, `panel.split_win(2)`, and
  `panel.split_win(3)` return valid window handles

#### Scenario: Opening panel with zero registered views raises
- **WHEN** `:DebugPanel` or `panel.open()` is invoked with no views
  registered
- **THEN** the call raises a clear error stating that at least one view
  must be registered before the panel can be opened
- **AND** no window is created
- **AND** `panel.get_win()` continues to return `nil`

#### Scenario: Panel close removes all split windows but retains view buffers
- **WHEN** `:DebugPanelClose` is invoked with a three-split panel open
- **THEN** every owned split window is closed
- **AND** `panel.get_win()` returns `nil`
- **AND** every `panel.split_win(index)` returns `nil`
- **AND** every previously-mounted view's scratch buffer remains valid
- **AND** no view's `on_unmount` callback is invoked

#### Scenario: User-closed split window closes the panel as a unit
- **WHEN** the user closes any panel split window via `:q`
- **THEN** the panel detects the closure via the `WinClosed` autocmd
  registered under the panel's augroup
- **AND** the panel closes every surviving split window in the same tick
- **AND** each active split view's `on_blur` callback is invoked
- **AND** all split window references are cleared
- **AND** subsequent `:DebugPanel` re-opens the panel with the configured
  split count restored

#### Scenario: WinClosed autocmd is deduplicated across repeated setup
- **WHEN** `panel.setup()` is invoked twice
- **AND** the user then closes one panel split window once
- **THEN** the panel's in-panel cleanup fires exactly once

### Requirement: View registration API

The panel SHALL expose `panel.register_view(spec)` taking a table with
required fields `id` (string, unique, kebab-case), `name` (string,
human-readable), and `render` (function), and optional callback fields
`on_mount`, `on_unmount`, `on_focus`, `on_blur`, and
`on_session_event`. View registration MUST NOT include layout ownership:
`pane`, `split`, or equivalent placement fields are invalid. Layout
assignment is owned by `panel.splits`.

Registration MUST preserve global insertion order. Re-registering an existing
`id` MUST raise a clear error.

#### Scenario: Successful registration is recorded in insertion order
- **WHEN** two views with ids `"a"` then `"b"` are registered
- **THEN** `panel.list_views()` returns `{ "a", "b" }` in that order

#### Scenario: Duplicate id is rejected
- **WHEN** a view is registered with an id matching a previously
  registered view
- **THEN** `register_view` raises an error identifying the duplicate id
- **AND** the existing registration is unchanged

#### Scenario: Missing required field is rejected
- **WHEN** `register_view` is called with a spec missing `id`, `name`,
  or `render`
- **THEN** `register_view` raises an error naming the missing field

#### Scenario: Layout ownership field is rejected
- **WHEN** `register_view` is called with `pane = "left"` or any
  `split` ownership field
- **THEN** the call raises an error stating that split assignment belongs
  in `panel.splits`
- **AND** no registration occurs

#### Scenario: Optional callbacks are not required
- **WHEN** a view is registered with only `id`, `name`, and `render`
- **THEN** registration succeeds
- **AND** the absent lifecycle callbacks are treated as no-ops when the
  panel would otherwise invoke them

### Requirement: View switching is O(1) and preserves view state

`panel.show_view(id)` and `panel.cycle_view(direction)` MUST switch views in
O(1) operations within a single split: `on_blur` on the outgoing view,
optional first-focus mount for the incoming view, `nvim_win_set_buf` to the
incoming buffer, winbar update, then `on_focus` on the incoming view. View
state (buffer contents, extmarks, cursor) MUST be preserved across switches.
`cycle_view(direction)` accepts exactly the literal strings `"next"` and
`"prev"`; any other value MUST raise a clear error naming the invalid
argument.

When `panel.splits` is configured, `show_view(id)` looks up the split whose
view list contains `id`, focuses that split's window, and switches only that
split. Calling `show_view(id)` while the panel is closed MUST open all
configured splits and activate `id` in its owning split. `cycle_view(direction)`
cycles within the focused split. If the cursor is in no panel split,
`cycle_view` MUST be a no-op and return without error.

With default config, `show_view` and `cycle_view` operate on the single split
containing all registered views.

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
- **AND** the relevant split's active view is unchanged

#### Scenario: Switching to an unknown id raises an error
- **WHEN** `panel.show_view("does-not-exist")` is invoked
- **THEN** the call raises an error identifying the unknown id
- **AND** the current active view in every split is unchanged

#### Scenario: Cycling wraps at the boundaries
- **WHEN** the last view in the focused split is active and
  `panel.cycle_view("next")` is invoked
- **THEN** the first view in that split becomes active

#### Scenario: Cycling with zero views is a no-op
- **WHEN** `panel.cycle_view("next")` is invoked with no views registered
- **THEN** the call returns without error
- **AND** no callback is invoked

#### Scenario: Cycling with one view is a no-op
- **WHEN** `panel.cycle_view("next")` is invoked with exactly one view
  registered in the focused split and active
- **THEN** the call returns without error
- **AND** the active view's `on_blur` and `on_focus` are not invoked

#### Scenario: Invalid cycle direction raises
- **WHEN** `panel.cycle_view("forward")` or `panel.cycle_view(nil)` is
  invoked
- **THEN** the call raises an error identifying the invalid argument

#### Scenario: show_view opens a closed configured split panel
- **WHEN** the panel is closed and `panel.show_view("console")` is
  invoked where `console` belongs to configured split 3
- **THEN** the panel opens at its configured placement with every split
  window created
- **AND** split 3 activates `console`

#### Scenario: show_view focuses the owning split
- **WHEN** the panel is open, the cursor is in split 1, and
  `panel.show_view("console")` is invoked for a view configured in
  split 3
- **THEN** focus moves to split 3's window
- **AND** split 3's active view becomes `console`
- **AND** split 1's active view is unchanged

#### Scenario: cycle_view from outside any split is a no-op
- **WHEN** the panel is open, the cursor is in a source window, and
  `panel.cycle_view("next")` is invoked
- **THEN** the call returns without error
- **AND** no split's active view changes
- **AND** no lifecycle callback is invoked

#### Scenario: cycle_view only affects focused split
- **WHEN** the cursor is in split 1 and `panel.cycle_view("next")` is
  invoked
- **THEN** only split 1's switcher advances by one entry
- **AND** every other split's active view is unchanged

### Requirement: State-read accessors

The panel SHALL expose read-only accessors for consumers:

- `panel.current_view()` returns the active view id of the focused split,
  or `nil` when the panel is closed. When the cursor is in no panel split,
  it returns split 1's active view as a deterministic fallback while the
  panel is open.
- `panel.split_view(index)` returns the active view id of the numbered
  split, or `nil` when the panel is closed or the split is not in use.
- `panel.is_open()` returns `true` if any owned split window is non-nil
  and valid; `false` otherwise.
- `panel.get_win()` returns the focused split's window when the panel is
  open, or split 1's window when focus is outside all splits, or `nil`
  when the panel is closed.
- `panel.split_win(index)` returns the numbered split's window handle when
  open, or `nil`.
- `panel.list_views(index?)` returns a shallow copy of view ids. With no
  argument, it returns the global registration order. With a numeric split
  index, it returns only that split's switcher list. Calling with an invalid
  split index MUST raise.

#### Scenario: current_view returns nil when panel is closed
- **WHEN** the panel has been closed or never opened
- **THEN** `panel.current_view()` returns `nil`

#### Scenario: current_view returns active id while open with default config
- **WHEN** view `A` is active in the open default panel
- **THEN** `panel.current_view()` returns `"A"`

#### Scenario: current_view returns the focused split's view
- **WHEN** the cursor is in split 3 whose active view is `console`
- **AND** split 1's active view is `variables`
- **THEN** `panel.current_view()` returns `"console"`

#### Scenario: split_view exposes per-split active view
- **WHEN** split 1's active view is `variables` and split 2's active
  view is `console`
- **THEN** `panel.split_view(1)` returns `"variables"`
- **AND** `panel.split_view(2)` returns `"console"`

#### Scenario: split_view returns nil for unused split
- **WHEN** default config is active and the panel is open
- **THEN** `panel.split_view(1)` returns the single active view id
- **AND** `panel.split_view(2)` returns `nil`

#### Scenario: list_views returns a fresh copy
- **WHEN** `panel.list_views()` is called twice
- **THEN** the two returned tables are not the same reference
- **AND** mutating one does not affect a subsequent call

#### Scenario: list_views with split index is split-scoped
- **WHEN** three splits are configured
- **THEN** `panel.list_views(1)` returns split 1's configured view ids
  in order
- **AND** `panel.list_views(2)` returns split 2's configured view ids
  in order

#### Scenario: list_views with invalid split index raises
- **WHEN** `panel.list_views(0)` or `panel.list_views("left")` is invoked
- **THEN** the call raises an error identifying the invalid split index

### Requirement: Winbar switcher affordance

When the panel is open, each split window's `winbar` SHALL render only that
split's view names in split-local order, with the active view visually
distinguished via `DapperPanelActiveView` and inactive views via
`DapperPanelInactiveView`. The panel MUST set `hi default link` defaults for
both groups on `setup`. Switching the active view MUST update the relevant
split's winbar synchronously before `on_focus` returns.

Each view name segment MUST be wrapped in a mouse-click region using
Neovim's `%N@funcname@text%X` statusline syntax. The handler MUST resolve the
clicked segment within the clicked split and call `panel.show_view` for the
corresponding view. Click indices may be split-local, but the click table MUST
remain unambiguous across all visible split winbars.

Each view name segment MUST open its own highlight group explicitly. The
composition per segment is:
`%N@v:lua.require'nvim-dapper.panel.main'._winbar_click@%#<group># <name> %X`
with one space of padding around each name.

#### Scenario: Winbar reflects the active view in one split
- **WHEN** split 1 contains `variables`, `stack`, and `breakpoints`
  and `stack` is active
- **THEN** split 1's winbar string contains all three view names
- **AND** `stack` is rendered with `DapperPanelActiveView`
- **AND** `variables` and `breakpoints` are rendered with
  `DapperPanelInactiveView`

#### Scenario: Winbar is scoped per split
- **WHEN** split 1 contains `variables` and `stack`
- **AND** split 2 contains `console`
- **AND** the panel opens
- **THEN** split 1's winbar contains `variables` and `stack`
- **AND** split 1's winbar does not contain `console`
- **AND** split 2's winbar contains `console`
- **AND** split 2's winbar does not contain `variables`

#### Scenario: Clicking a view name switches that split
- **WHEN** split 1 is open with views `a`, `b`, `c` and `a` is active
- **AND** `panel._winbar_click(...)` is called for split 1's second
  segment
- **THEN** view `b` becomes active in split 1
- **AND** other splits are unchanged
- **AND** split 1's winbar updates to reflect `b` as active

#### Scenario: Winbar updates on switch
- **WHEN** the active view changes from `variables` to `stack`
- **THEN** the relevant split window's `winbar` updates to mark
  `stack` as active
- **AND** the update is visible by the time `on_focus(stack_buf, ctx)`
  returns

#### Scenario: Default highlight links are installed
- **WHEN** `panel.setup()` is invoked for the first time
- **THEN** `DapperPanelActiveView` is linked to `Title` via
  `hi default link`
- **AND** `DapperPanelInactiveView` is linked to `Comment` via
  `hi default link`

### Requirement: Configurable window placement

The panel SHALL accept `panel.setup({ placement, height, width, splits })`
where `placement` is `"bottom"` (default), `"right"`, or `"float"`.
Bottom and right placements MUST set `winfixheight` and `winfixwidth`
respectively on the outer panel window. Floats MUST be centered with a
rounded border. The panel MUST set `signcolumn = "no"`,
`number = false`, `relativenumber = false`, and `cursorline = true` as
window-local options on every split window at every placement.

Defaults are:
- `"bottom"`: `height = 15` rows.
- `"right"`: `width = 60` columns.
- `"float"`: `width = 0.6`, `height = 0.4` (fractional, resolved
  against `vim.o.columns` / `vim.o.lines`), `border = "rounded"`.

Wide placements (`"bottom"` and `"float"`) MUST arrange configured splits
left-to-right. Tall placements (`"right"` and any future `"left"`) MUST
arrange configured splits top-to-bottom.

Fractional values in `(0, 1)` for panel `height` and `width` MUST be treated
as ratios of the corresponding global editor dimension. Integer panel
`height` and `width` values MUST be treated as absolute rows / columns.
Values `<= 0` MUST be rejected at `setup` with a clear error. Unknown
`placement`, `layout`, or `panes` values MUST be rejected at `setup`; `layout`
and `panes` are no longer supported panel options.

#### Scenario: Default placement is bottom split with one configured split
- **WHEN** `panel.setup()` is called with no `placement` and no `splits`
- **THEN** opening the panel creates a horizontal split at the bottom
  of the tabpage
- **AND** the panel window has `winfixheight = true`
- **AND** exactly one panel split window is populated

#### Scenario: Right placement creates a vertical panel region
- **WHEN** `panel.setup({ placement = "right" })` is configured and the
  panel opens
- **THEN** a vertical split is created at the right of the tabpage
- **AND** the outer panel window has `winfixwidth = true`

#### Scenario: Float placement is centered with rounded border
- **WHEN** `panel.setup({ placement = "float" })` is configured and the
  panel opens
- **THEN** a floating window is created via `nvim_open_win`
- **AND** its `border` configuration is `"rounded"`
- **AND** the window is centered against `vim.o.columns` and
  `vim.o.lines`

#### Scenario: Wide placement arranges splits left-to-right
- **WHEN** `panel.setup({ placement = "bottom", splits = { { view = "a" }, { view = "b" } } })`
  is configured and both views are registered
- **AND** the panel opens
- **THEN** split 1 is positioned to the left of split 2

#### Scenario: Tall placement arranges splits top-to-bottom
- **WHEN** `panel.setup({ placement = "right", splits = { { view = "a" }, { view = "b" } } })`
  is configured and both views are registered
- **AND** the panel opens
- **THEN** split 1 is positioned above split 2

#### Scenario: Window options are applied uniformly across splits
- **WHEN** the panel opens at any placement
- **THEN** every owned split window has `signcolumn = "no"`,
  `number = false`, `relativenumber = false`, and `cursorline = true`

#### Scenario: Unknown placement is rejected
- **WHEN** `panel.setup({ placement = "middle" })` is invoked
- **THEN** the call raises an error identifying the unsupported value

#### Scenario: Legacy layout option is rejected
- **WHEN** `panel.setup({ layout = "split" })` is invoked
- **THEN** the call raises an error stating that `layout` is no longer
  supported and `splits` should be used instead

### Requirement: Auto-open on session_started is opt-in

Auto-open on `session_started` SHALL default to OFF. When
`panel.setup({ auto_open = true })` is configured, the panel's
session-event handler MUST open the panel on `session_started` if it is
currently closed. The opened panel MUST activate each split's last-active
view within this Neovim session, or the first view in that split's configured
view list if no view has been active yet. Last-active split state MUST be
retained across `session_terminated` and reset only at plugin reload /
`_reset()`.

#### Scenario: Default does not auto-open
- **WHEN** `panel.setup({})` is invoked with `auto_open` unset
- **AND** a `session_started` event fires while the panel is closed
- **THEN** the panel remains closed

#### Scenario: Opt-in auto-opens on session_started
- **WHEN** `panel.setup({ auto_open = true })` is invoked and a
  `session_started` event fires while the panel is closed
- **THEN** the panel opens at its configured placement
- **AND** each configured split activates its last-active view or its
  first configured view

#### Scenario: Last-active split state survives session_terminated
- **WHEN** view `A` is activated in split 1, then a
  `session_terminated` event fires, then the panel is closed, then
  `session_started` fires again
- **AND** `auto_open = true`
- **THEN** the panel auto-opens with view `A` active in split 1

#### Scenario: Auto-open does not re-open an already-open panel
- **WHEN** `panel.setup({ auto_open = true })` is configured, the panel
  is already open, and `session_started` fires
- **THEN** the panel's split window handles are unchanged
- **AND** no additional `on_mount` is invoked on any view

### Requirement: View context is the lifecycle handle

The panel SHALL construct a per-view context table `ctx` once per registered
view and pass it to every lifecycle callback for that view. `ctx` MUST contain
`panel` (the panel module table), `view_id`, `win` (the active split window
handle, or `nil` when the view is not active), `session` (the session manager
module), and `split_id` (the numeric split index while the view is assigned to
an open split). Existing fields MUST NOT be removed without a spec revision.

#### Scenario: ctx is the same table across callbacks of one view
- **WHEN** a view is mounted, focused, blurred, and re-focused
- **THEN** the `ctx` argument received in `on_mount`, `on_focus`,
  `on_blur`, and the next `on_focus` is the same table

#### Scenario: ctx.win is set while the view is active and nil after on_blur returns
- **WHEN** `on_focus(buf, ctx)` is invoked for view `V`
- **THEN** `ctx.win` equals the active split's window handle
- **AND** when `on_blur(buf, ctx)` is invoked for view `V`, `ctx.win`
  still equals that window handle on entry
- **AND** by the time the panel begins mounting or focusing any other
  view, `ctx.win` for `V` is `nil`
- **AND** any subsequent read of `V`'s `ctx.win` after `on_blur` returns
  observes `nil`

#### Scenario: ctx.split_id identifies the active split
- **WHEN** view `V` is active in split 2 and receives `on_focus`
- **THEN** `ctx.split_id` equals `2`

#### Scenario: ctx.session is the session manager singleton
- **WHEN** a view receives `ctx` for the first time
- **THEN** `ctx.session` is the same table as
  `require("nvim-dapper.session")`

### Requirement: Test reset hook

The panel module SHALL expose a private `_reset()` test hook that restores the
module to its post-load, pre-`setup`-call state. `_reset` MUST, in this order:

1. Close every panel split window if open.
2. For every `id` in global registration order with `mounted[id]` true, call
   `_unmount_view(id)`.
3. If subscribed to the session manager, call `session.unsubscribe`.
4. Clear all internal state tables (`views`, global order, split order,
   `bufs`, `ctxs`, `mounted`, split active ids, split last-active ids, split
   windows, dirty flags, and resolved split config).
5. Re-run an internal `_setup_static()` that re-creates the panel's augroup,
   re-registers the four user commands, and re-installs the highlight
   defaults.

`_setup_static()` MUST NOT subscribe to the session manager and MUST NOT
consume an `opts` argument.

#### Scenario: _reset invokes on_unmount for mounted views
- **WHEN** views `A` and `B` are mounted and `panel._reset()` is invoked
- **THEN** both `A.on_unmount` and `B.on_unmount` are invoked exactly
  once
- **AND** `A`'s and `B`'s buffer handles are wiped

#### Scenario: _reset closes all panel split windows
- **WHEN** multiple panel split windows are open and `panel._reset()` is
  invoked
- **THEN** every panel split window is closed
- **AND** `panel.get_win()` returns `nil`

#### Scenario: _reset removes the session subscription
- **WHEN** `panel.setup()` has subscribed and `panel._reset()` is
  invoked
- **THEN** the session manager no longer holds a subscription under
  `subscriber_id = "main-panel"`

### Requirement: Session-event re-dispatch fans out across panes

The panel's session-event handler SHALL invoke
`on_session_event(buf, event, ctx)` on every *mounted* view across all
configured splits, in global registration order (the same order returned by
`panel.list_views()` with no argument). Split membership MUST NOT gate
dispatch; it only gates which switcher list a view appears in. The existing
subscription contract is preserved: one subscription under `"main-panel"`,
idempotent across repeated `setup`, using unsubscribe-then-subscribe.

#### Scenario: Mounted views across splits receive each session event
- **WHEN** split 1's `variables` view is mounted, split 2's `console`
  view is mounted, and a `stopped` event fires
- **THEN** `variables.on_session_event` is invoked exactly once with
  the event
- **AND** `console.on_session_event` is invoked exactly once with the
  event
- **AND** the two invocations occur in global registration order

#### Scenario: Unmounted views in any split do not receive events
- **WHEN** only the `variables` view is mounted, while `stack` and
  `console` are registered but never activated
- **AND** a `stopped` event fires
- **THEN** only `variables.on_session_event` is invoked
- **AND** `stack.on_session_event` and `console.on_session_event` are
  not invoked

### Requirement: Per-pane last-active view is restored on reopen

The panel SHALL retain a per-split last-active view across panel close and
reopen, scoped to the current Neovim session and cleared only at plugin
reload / `_reset()`. When the panel reopens, each split SHALL restore its own
last-active view independently. If a split has no last-active view, it SHALL
open to the first view in that split's view list.

#### Scenario: Reopen restores each split independently
- **WHEN** the user activates `stack` in split 1 and `console` in split
  2, then closes the panel via `:DebugPanelClose`, then reopens via
  `:DebugPanel`
- **THEN** split 1 reopens with `stack` active
- **AND** split 2 reopens with `console` active
- **AND** no view's `on_mount` is invoked a second time

#### Scenario: Per-split last-active is independent across splits
- **WHEN** split 1 cycles to `watches`, the user closes via `:q`, then
  reopens
- **THEN** split 1 reopens with `watches` active
- **AND** every other split's active view is unaffected by split 1's
  cycling

## REMOVED Requirements

### Requirement: Multi-pane config shape is accepted; runtime is single-pane
**Reason**: Replaced by `panel.splits`, which defines both split count and
view membership. The old `panes` key only seeded initial views and was tied
to the removed left/right pane model.

**Migration**: Use `panel.splits`. For example,
`panes = { { "variables" }, { "console" } }` becomes
`splits = { { view = "variables" }, { view = "console" } }`.

#### Scenario: Legacy panes config is rejected
- **WHEN** `panel.setup({ panes = { { "variables" } } })` is invoked
- **THEN** setup raises an error stating that `panes` is no longer
  supported and `splits` should be used instead
