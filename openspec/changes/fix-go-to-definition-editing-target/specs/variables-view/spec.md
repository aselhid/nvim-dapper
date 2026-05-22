## MODIFIED Requirements

### Requirement: Jump-to-source uses the previously focused source window

The view SHALL track the window that had focus immediately before
the user entered the panel window. On `on_focus`, if the
previously focused window is an eligible editing source window and
`nvim_win_is_valid` returns true and the window is in the same
tabpage as the panel, the view stores it as the "source window
candidate". On `jump-to-source`, the view validates the stored
candidate (still valid, still same tabpage, still an eligible
editing source window) and uses it as the target; otherwise the
view falls back to the first eligible editing source window in the
current tabpage. If no eligible editing source window exists, the
view opens a new horizontal split above the panel. Dapper-owned
panel/view windows, including the console view, MUST NOT be
selected as jump targets.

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
- **THEN** a `vim.notify` at info level fires identifying the node
- **AND** the active window is unchanged
