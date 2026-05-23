# main-panel Specification

## Purpose
TBD - created by archiving change add-main-panel. Update Purpose after archive.
## Requirements
### Requirement: Subscriber id reservation

The panel SHALL hold the session-manager subscriber id `"main-panel"`
for its exclusive use. Other modules in `nvim-dapper` (including
future panels such as an investigation panel) MUST NOT subscribe,
unsubscribe, or otherwise reference `"main-panel"` as a subscriber id;
they MUST choose distinct ids (e.g. `"investigation-panel"`). The
`dap-session-manager` spec is not modified by this reservation — the
manager treats subscriber ids opaquely; the reservation is enforced by
convention and by the panel's `docs/contributing.md` entry.

#### Scenario: Panel uses the reserved subscriber id
- **WHEN** `panel.setup()` subscribes to the session manager
- **THEN** the subscription is registered under
  `subscriber_id = "main-panel"`
- **AND** no other module in `nvim-dapper` subscribes under that id

#### Scenario: Documentation records the reservation
- **WHEN** `docs/contributing.md` is published
- **THEN** it lists `"main-panel"` as a reserved subscriber id that
  third-party panels and views MUST NOT use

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

### Requirement: Mount-on-first-focus lifecycle

A registered view's scratch buffer MUST NOT exist until the view is
first activated. On first activation, the panel SHALL allocate the
buffer via `nvim_create_buf(false, true)`, invoke `on_mount(buf, ctx)`,
invoke `render(buf, ctx)`, set the panel window's buffer via
`nvim_win_set_buf`, then invoke `on_focus(buf, ctx)` — in that order.
`on_mount` MUST fire exactly once per Neovim session per view.

The view's scratch buffer MUST have the following buffer-local options
set before `on_mount` is invoked:

- `bufhidden = "hide"` (panel close retains the buffer)
- `buflisted = false` (excluded from `:bnext` / `:ls`)
- `filetype = "dapper-<view-id>"` (e.g. `dapper-variables`) so view
  authors can attach `FileType` autocmds and treesitter configs per view

#### Scenario: Registration alone does not allocate a buffer
- **WHEN** a view is registered but never activated
- **THEN** no scratch buffer is created for that view
- **AND** the view's `on_mount` callback is not invoked

#### Scenario: First activation runs mount before render before window-attach before focus
- **WHEN** a view is first activated via `panel.show_view("v")`
- **THEN** the call order observed by the spec is:
  `nvim_create_buf` → `on_mount` → `render` → `nvim_win_set_buf` →
  `on_focus`
- **AND** the buffer visible in the panel window contains the result of
  `render` (no empty-buffer frame is visible to the user)

#### Scenario: Second activation does not re-mount
- **WHEN** a view is activated, switched away from, then activated again
- **THEN** the view's `on_mount` callback is invoked exactly once across
  both activations
- **AND** the view's scratch buffer is the same buffer on both
  activations (same `bufnr`)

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

### Requirement: Session-event re-dispatch into mounted views

The panel SHALL subscribe to the session manager with
`subscriber_id = "main-panel"` and MUST hold exactly one subscription
under that id at any time. Because `nvim-dapper.session.subscribe` is
additive (per the session manager spec), `panel.setup()` MUST first
call `session.unsubscribe("main-panel")` if `session_subscribed` is
already true, then call `session.subscribe("main-panel", handler)`,
then set `session_subscribed = true`. This makes repeated `setup`
calls idempotent with respect to subscriptions and lets `setup` swap
the handler closure (carrying updated options such as `auto_open`)
without leaking the previous one.

On every event the panel receives, it SHALL invoke
`on_session_event(buf, event, ctx)` on every *mounted* view in
registration order. Views that have never been activated (and
therefore have no buffer) MUST NOT receive session events. Each call
MUST be wrapped in `pcall` so a panicking view does not block its
peers or the panel.

#### Scenario: Mounted views receive session events in registration order
- **WHEN** views `A`, `B`, `C` are all mounted and a `stopped` event is
  dispatched by the session manager
- **THEN** each view's `on_session_event` is invoked exactly once for
  that event
- **AND** the invocations occur in the order `A`, `B`, `C`

#### Scenario: Unmounted views do not receive events
- **WHEN** view `A` has been activated and view `B` has been registered
  but never activated
- **AND** the session manager dispatches a `stopped` event
- **THEN** view `A`'s `on_session_event` is invoked
- **AND** view `B`'s `on_session_event` is not invoked

#### Scenario: View panic does not block peers
- **WHEN** view `A`'s `on_session_event` callback raises an error
  during dispatch
- **AND** view `B` is also mounted
- **THEN** view `B`'s `on_session_event` is still invoked for the same
  event
- **AND** the error is logged via `vim.notify` at error level,
  identifying view `A` as the source

#### Scenario: Panel subscribes exactly once across repeated setup calls
- **WHEN** `panel.setup({...})` is invoked twice with different options
- **THEN** the panel holds exactly one subscription to the session
  manager under `subscriber_id = "main-panel"`

### Requirement: User-facing commands

The panel SHALL register four user-facing commands on `setup`:
`:DebugPanel`, `:DebugPanelToggle`, `:DebugPanelClose`, and
`:DebugView <name>`. `:DebugView` MUST support tab-completion enumerating
registered view ids and human-readable names.

#### Scenario: DebugPanel opens the panel
- **WHEN** the panel is closed and `:DebugPanel` is executed
- **THEN** the panel opens at the configured placement

#### Scenario: DebugPanel focuses already-open panel
- **WHEN** the panel is open in a non-current window and `:DebugPanel`
  is executed
- **THEN** Neovim's current window becomes the panel window

#### Scenario: DebugPanelToggle alternates open and closed
- **WHEN** `:DebugPanelToggle` is executed twice in succession with the
  panel initially closed
- **THEN** the panel ends in the closed state
- **AND** between the two invocations the panel was open

#### Scenario: DebugPanelClose closes the panel without raising
- **WHEN** `:DebugPanelClose` is executed with the panel already closed
- **THEN** the command returns without error
- **AND** no lifecycle callback is invoked

#### Scenario: DebugView with valid id switches view
- **WHEN** views `variables` and `stack` are registered and
  `:DebugView stack` is executed
- **THEN** view `stack` becomes active

#### Scenario: DebugView tab-completion enumerates registered views
- **WHEN** the user types `:DebugView <Tab>` with views `variables`,
  `stack`, `breakpoints` registered
- **THEN** the completion list contains exactly those three ids

#### Scenario: DebugView with unknown id reports an error
- **WHEN** `:DebugView nonexistent` is executed
- **THEN** the command prints an error identifying the unknown id
- **AND** the current active view is unchanged

### Requirement: Winbar switcher affordance

When the panel is open, its window's `winbar` SHALL render the
registered view names in insertion order, with the active view
visually distinguished via `DapperPanelActiveView` and inactive views
via `DapperPanelInactiveView`. The panel MUST set `hi default link`
defaults for both groups on `setup`. Switching the active view MUST
update the winbar synchronously before `on_focus` returns.

Each view name segment MUST be wrapped in a mouse-click region using
Neovim's `%N@funcname@text%X` statusline syntax, where `N` is the
1-based index of the view in registration order, and `funcname`
resolves to `panel._winbar_click` via `v:lua.require`. Clicking a
segment SHALL call `panel.show_view` for the corresponding view.
`panel._winbar_click(minwid, clicks, button, mods)` is the handler
entry point; it looks up `order[minwid]` and delegates to `show_view`.

Each view name segment MUST open its own highlight group explicitly
(no segment may rely on a previous segment's group still being in
effect). The composition per segment is:
`%N@v:lua.require'nvim-dapper.panel.main'._winbar_click@%#<group># <name> %X`
— one space of padding around each name, the highlight group opened
inside the click region, and `%X` closing the click region.

#### Scenario: Winbar reflects the active view
- **WHEN** views `variables`, `stack`, `breakpoints` are registered and
  view `stack` is active in the open panel
- **THEN** the panel window's `winbar` string contains all three view
  names
- **AND** `stack` is rendered with `DapperPanelActiveView`
- **AND** `variables` and `breakpoints` are rendered with
  `DapperPanelInactiveView`

#### Scenario: Winbar embeds 1-based click handlers per view
- **WHEN** three views are registered and the panel is open
- **THEN** the winbar string contains `%1@` for the first registered
  view, `%2@` for the second, and `%3@` for the third
- **AND** every click region is closed with `%X`
- **AND** `_winbar_click` appears in the handler expression

#### Scenario: Clicking a view name switches to that view
- **WHEN** the panel is open with views `a`, `b`, `c` registered and
  `a` is active
- **AND** `panel._winbar_click(2, 1, "l", "")` is called (simulating
  a mouse click on the second segment)
- **THEN** view `b` becomes active
- **AND** the winbar updates to reflect `b` as the active view

#### Scenario: Winbar updates on switch
- **WHEN** the active view changes from `variables` to `stack`
- **THEN** the panel window's `winbar` updates to mark `stack` as active
- **AND** the update is visible by the time `on_focus(stack_buf, ctx)`
  returns

#### Scenario: Default highlight links are installed
- **WHEN** `panel.setup()` is invoked for the first time
- **THEN** `DapperPanelActiveView` is linked to `Title` via
  `hi default link`
- **AND** `DapperPanelInactiveView` is linked to `Comment` via
  `hi default link`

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

### Requirement: Auto-open on session_started is opt-in

Auto-open on `session_started` SHALL default to OFF. When
`panel.setup({ auto_open = true })` is configured, the panel's
session-event handler MUST open the panel on `session_started` if it is
currently closed. The opened panel MUST activate the last-active view
*within this Neovim session*, or the first registered view if no view
has been active yet this Neovim session. `last_active_id` MUST be
retained across `session_terminated` so that a subsequent
`session_started` auto-opens to the same view the user last interacted
with — `last_active_id` only resets at plugin reload / `_reset()`.

#### Scenario: Default does not auto-open
- **WHEN** `panel.setup({})` is invoked with `auto_open` unset
- **AND** a `session_started` event fires while the panel is closed
- **THEN** the panel remains closed

#### Scenario: Opt-in auto-opens on session_started
- **WHEN** `panel.setup({ auto_open = true })` is invoked and a
  `session_started` event fires while the panel is closed
- **THEN** the panel opens at its configured placement
- **AND** the active view is the previously last-active view (within
  this Neovim session), or the first registered view if no view has
  been active yet this Neovim session

#### Scenario: last_active_id survives session_terminated
- **WHEN** view `A` is activated, then a `session_terminated` event
  fires, then the panel is closed, then `session_started` fires again
- **AND** `auto_open = true`
- **THEN** the panel auto-opens to view `A` (last_active_id is
  retained across the session boundary)

#### Scenario: Auto-open does not re-open an already-open panel
- **WHEN** `panel.setup({ auto_open = true })` is configured, the panel
  is already open, and `session_started` fires
- **THEN** the panel's window handle is unchanged
- **AND** no additional `on_mount` is invoked on any view

#### Scenario: Auto-open honours the panes hint
- **WHEN** `panel.setup({ panes = { { "X" } }, auto_open = true })` is
  configured before `X` is registered
- **AND** view `X` is later registered
- **AND** a `session_started` event fires while the panel is closed
- **THEN** the panel auto-opens with `X` as the active view (the
  auto-open path delegates to `panel.open()`, which consumes the
  pending panes hint per the multi-pane spec)

### Requirement: Panel does not initiate session-state effects

The panel MUST NOT call `nvim_create_namespace` directly; if its
rendering ever requires extmarks, it MUST allocate through
`extmark_pool.concern("main-panel-...")`. The panel MUST NOT import
`dap`, must not read `dap.listeners` or `dap.session`, and must observe
session state exclusively through `nvim-dapper.session`. The panel MUST
NOT auto-clear view buffer contents on `session_terminated`; clearing
is each view's own decision via its `on_session_event` callback.

#### Scenario: Module load does not call nvim_create_namespace
- **WHEN** `require("nvim-dapper.panel.main")` is loaded for the first
  time and `panel.setup()` is invoked
- **THEN** `vim.api.nvim_create_namespace` is not called by the panel
  module

#### Scenario: Panel does not import dap
- **WHEN** static import audit runs against
  `lua/nvim-dapper/panel/main/`
- **THEN** no file in that directory `require`s `"dap"` or
  `"dap.listeners"` or accesses `require("dap").session()`

#### Scenario: Session_terminated does not clear view buffers
- **WHEN** view `V` has rendered content into its buffer and a
  `session_terminated` event fires
- **AND** view `V` does not opt into clearing inside its own
  `on_session_event`
- **THEN** view `V`'s buffer content is unchanged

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

### Requirement: View context is the lifecycle handle

The panel SHALL construct a per-view context table `ctx` once per
registered view and pass it to every lifecycle callback for that view.
`ctx` MUST contain `panel` (the panel module table), `view_id`, `win`
(the panel window handle, or `nil` when the view is not active), and
`session` (the session manager module). Future expansions (e.g.
`pane_id`) MAY add fields to `ctx`; existing fields MUST NOT be removed
without a spec revision.

#### Scenario: ctx is the same table across callbacks of one view
- **WHEN** a view is mounted, focused, blurred, and re-focused
- **THEN** the `ctx` argument received in `on_mount`, `on_focus`,
  `on_blur`, and the next `on_focus` is the same table (same reference)

#### Scenario: ctx.win is set while the view is active and nil after on_blur returns
- **WHEN** `on_focus(buf, ctx)` is invoked for view `V`
- **THEN** `ctx.win` equals the panel's window handle
- **AND** when `on_blur(buf, ctx)` is invoked for view `V`, `ctx.win`
  still equals the panel's window handle on entry (so introspection
  inside `on_blur` can observe "I was active in this window")
- **AND** by the time the panel begins mounting or focusing any other
  view, `ctx.win` for `V` is `nil`
- **AND** any subsequent read of `V`'s `ctx.win` after `on_blur` returns
  observes `nil`

#### Scenario: ctx.session is the session manager singleton
- **WHEN** a view receives `ctx` for the first time
- **THEN** `ctx.session` is the same table as
  `require("nvim-dapper.session")`

### Requirement: Redraw request from view to panel

The panel SHALL expose `panel.request_redraw(view_id)`. If the named
view is currently active, the panel MUST invoke
`render(buf, ctx)` synchronously. If the view is mounted but not
active, the panel MUST mark the view dirty and invoke `render` on its
next activation. If the view is registered but not yet mounted, the
call MUST be a no-op. Unknown view ids MUST raise a clear error.

#### Scenario: Redraw on active view is synchronous
- **WHEN** view `V` is active and `panel.request_redraw("V")` is invoked
- **THEN** `render(V_buf, V_ctx)` is invoked before
  `panel.request_redraw` returns

#### Scenario: Redraw on mounted-inactive view defers
- **WHEN** view `V` is mounted but not active and
  `panel.request_redraw("V")` is invoked
- **THEN** `render` is not invoked immediately
- **AND** the next activation of `V` invokes `render` before
  `on_focus`

#### Scenario: Redraw on unmounted view is a no-op
- **WHEN** view `V` is registered but has never been activated and
  `panel.request_redraw("V")` is invoked
- **THEN** no callback is invoked
- **AND** view `V`'s buffer is not created

#### Scenario: Redraw on unknown view raises
- **WHEN** `panel.request_redraw("does-not-exist")` is invoked
- **THEN** the call raises an error identifying the unknown id

### Requirement: Test reset hook

The panel module SHALL expose a private `_reset()` test hook that
restores the module to its post-load, pre-`setup`-call state. `_reset`
MUST, in this order:

1. Close the panel window if open (so the window is gone before any
   view buffer is deleted, avoiding the case where deleting the
   currently-displayed buffer forces Neovim to substitute another).
2. For every `id` in `order` with `mounted[id]` true, call
   `_unmount_view(id)` (invokes `on_unmount`, wipes the view buffer).
3. If subscribed to the session manager, call `session.unsubscribe`.
4. Clear all internal state tables (`views`, `order`, `bufs`, `ctxs`,
   `mounted`, `active_id`, `last_active_id`, `win`, dirty flags,
   pending `panes` hint).
5. Re-run an internal `_setup_static()` that re-creates the panel's
   augroup (with `{ clear = true }`), re-registers the four user
   commands, and re-installs the `hi default link` defaults.

`_setup_static()` MUST NOT subscribe to the session manager and MUST
NOT consume an `opts` argument. The public `panel.setup(opts)` is the
only entry point that subscribes and that consumes options. The
canonical test pattern is `panel._reset(); panel.setup({})`, matching
the precedent set by `extmark_pool._reset()` which re-runs its private
`_setup()` re-registration step inline.

#### Scenario: _reset invokes on_unmount for mounted views
- **WHEN** views `A` and `B` are mounted and `panel._reset()` is invoked
- **THEN** both `A.on_unmount` and `B.on_unmount` are invoked exactly
  once
- **AND** `A`'s and `B`'s buffer handles are wiped (`nvim_buf_is_valid`
  returns false)

#### Scenario: _reset closes the panel window
- **WHEN** the panel window is open and `panel._reset()` is invoked
- **THEN** the panel window is closed
- **AND** `panel.get_win()` returns `nil`

#### Scenario: _reset removes the session subscription
- **WHEN** `panel.setup()` has subscribed and `panel._reset()` is
  invoked
- **THEN** the session manager no longer holds a subscription under
  `subscriber_id = "main-panel"`

### Requirement: CI enforcement of panel ownership

A CI lint MUST reject calls to `vim.api.nvim_open_win`,
`vim.api.nvim_create_buf`, `vim.api.nvim_win_set_buf`, `:split`, or
`:vsplit` from any file under `lua/nvim-dapper/` outside
`lua/nvim-dapper/panel/`, except in files marked with a magic comment
`-- @allow-window-api` at the top of the file. The lint MUST also
reject any file under `lua/nvim-dapper/panel/main/` that `require`s
`"dap"`, `"dap.listeners"`, or accesses `require("dap").session()`.

Lint of view-author callback bodies for blocking primitives
(`vim.fn.system`, `vim.fn.systemlist`, `vim.wait` with non-zero
timeout, `io.read`, `io.popen`) is DEFERRED to the first view proposal
that introduces a production `register_view` call site. v1 documents
the view-author blocking-primitive contract in `docs/contributing.md`
but does not enforce it in CI, because no production callback exists
yet.

#### Scenario: View attempting to create its own window fails CI
- **WHEN** a file under `lua/nvim-dapper/views/variables/` calls
  `vim.api.nvim_open_win(...)` without the magic comment
- **THEN** the lint step fails identifying the file and the disallowed
  call

#### Scenario: Allow-comment opts out of the lint
- **WHEN** a file under `lua/nvim-dapper/views/<v>/popover.lua` begins
  with `-- @allow-window-api` and calls `nvim_create_buf`
- **THEN** the lint passes for that file

#### Scenario: Panel importing dap fails CI
- **WHEN** any file under `lua/nvim-dapper/panel/main/` calls
  `require("dap")`
- **THEN** the lint step fails identifying the file and the disallowed
  import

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

### Requirement: Panel buffers are protected from stopped-frame source jumps

The main panel's windows and view buffers SHALL remain Dapper-owned UI surfaces
while upstream `nvim-dap` automatic stopped-frame navigation occurs. When
Dapper-managed stopped-frame targeting is enabled, source buffers opened due to
stepping, continuing, or breakpoint stops MUST NOT replace any active Dapper
panel/view buffer.

#### Scenario: Active panel view survives stopped-frame jump

- **WHEN** the main panel is open with an active view buffer
- **AND** Dapper-managed stopped-frame targeting is enabled
- **AND** upstream `nvim-dap` requests a stopped-frame jump to source buffer `S`
- **THEN** the panel window still displays the same active view buffer
- **AND** source buffer `S` is displayed in an eligible editing source window

#### Scenario: Console view survives stopped-frame jump

- **WHEN** the main panel is open with the console view active
- **AND** Dapper-managed stopped-frame targeting is enabled
- **AND** upstream `nvim-dap` requests a stopped-frame jump to source buffer `S`
- **THEN** the console window still displays the console buffer
- **AND** source buffer `S` is displayed in an eligible editing source window

