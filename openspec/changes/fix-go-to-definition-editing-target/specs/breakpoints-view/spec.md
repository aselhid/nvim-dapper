## MODIFIED Requirements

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
