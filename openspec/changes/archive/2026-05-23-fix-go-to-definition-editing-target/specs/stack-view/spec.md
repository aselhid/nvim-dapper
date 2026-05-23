## MODIFIED Requirements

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
