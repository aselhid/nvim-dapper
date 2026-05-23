## ADDED Requirements

### Requirement: Panel-owned split window recognition

The main panel SHALL expose a read-only helper that identifies whether a
window is currently owned by the panel as one of its split windows. The helper
MUST return true for any valid open split window in the panel's indexed
`wins` table and false for invalid windows, source/editing windows, and panel
windows that have already been closed.

Consumers that need to distinguish panel windows from source windows MUST use
this ownership check rather than comparing only against `panel.get_win()`,
because `panel.get_win()` is focus-sensitive and may return only one split.

#### Scenario: Every open split is recognized as panel-owned

- **WHEN** the panel is open with three configured split windows
- **THEN** the panel-owned-window helper returns true for
  `panel.split_win(1)`, `panel.split_win(2)`, and `panel.split_win(3)`
- **AND** the helper returns false for an editing source window in the same
  tabpage

#### Scenario: Closed split window is no longer recognized

- **WHEN** the panel is opened and then closed
- **THEN** the panel-owned-window helper returns false for the previously
  owned split window handle

## MODIFIED Requirements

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

Opening the panel MUST leave every initial active split in the same usable
activation state as a later `show_view()` switch: each active view has a final
`ctx.win` and `ctx.split_id`, the split winbar is current, and keyboard-driven
cycling works immediately from any focused panel split without requiring a
winbar click.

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

#### Scenario: cycle_view works immediately after panel open

- **WHEN** the panel opens with split 1 containing `variables` and `stack`
- **AND** focus is in split 1's active panel buffer
- **AND** the user has not clicked the winbar
- **AND** `panel.cycle_view("next")` is invoked
- **THEN** split 1 advances to the next view
- **AND** no additional panel windows are created

#### Scenario: user window navigation from a panel split does not duplicate the panel

- **WHEN** the panel is open with multiple split windows
- **AND** focus is in any panel split
- **AND** a user window-navigation mapping moves focus toward an adjacent
  non-panel window
- **THEN** the existing panel remains a single main-panel instance
- **AND** no additional main-panel split region is opened
