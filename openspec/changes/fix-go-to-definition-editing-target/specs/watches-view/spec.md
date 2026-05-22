## MODIFIED Requirements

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
