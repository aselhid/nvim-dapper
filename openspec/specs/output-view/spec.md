## ADDED Requirements

### Requirement: Registration with the main panel

The output view SHALL register itself with the main panel via
`panel.register_view` with `id = "output"`, `name = "Output"`, and a
`render` function. It MUST also supply `on_mount`, `on_unmount`,
`on_focus`, `on_blur`, and `on_session_event` lifecycle callbacks.
Registration MUST happen at view-module setup time, before the user
opens the panel, but MUST NOT trigger any DAP request, buffer
creation, or namespace allocation until the panel first mounts the
view.

#### Scenario: View module setup registers exactly one view
- **WHEN** `require("nvim-dapper.views.output").setup({})` is invoked
  once
- **THEN** `panel.list_views()` contains `"output"` exactly once

#### Scenario: View id is reserved
- **WHEN** a third-party module attempts
  `panel.register_view({ id = "output", ... })` after this view's
  setup
- **THEN** `register_view` raises the standard duplicate-id error
- **AND** the output view's registration is unchanged

#### Scenario: Module setup performs no DAP or buffer work
- **WHEN** `require("nvim-dapper.views.output").setup({})` is invoked
- **THEN** no DAP request is issued
- **AND** no buffer is created
- **AND** the extmark pool has not yet been asked for a namespace

### Requirement: Subscriber id reservation

The output view SHALL hold the session-manager subscriber id
`"output-view"` for its exclusive use. The view MUST subscribe at its
first `on_mount` (not at module setup) and MUST unsubscribe at
`on_unmount`. Re-mount after `on_unmount` MUST re-subscribe.

#### Scenario: First mount subscribes
- **WHEN** the view is mounted for the first time
- **THEN** the session manager holds exactly one subscription under
  `subscriber_id = "output-view"`

#### Scenario: Unmount unsubscribes
- **WHEN** the view's `on_unmount` is invoked
- **THEN** the session manager holds zero subscriptions under
  `subscriber_id = "output-view"`

#### Scenario: Re-mount re-subscribes
- **WHEN** the view is unmounted and then mounted again
- **THEN** the session manager holds exactly one subscription under
  `subscriber_id = "output-view"`

### Requirement: Single namespace from the extmark pool

The view SHALL request exactly one extmark namespace from the central
pool with concern name `"output-view"` at first mount, and SHALL use
that single namespace for every extmark it emits (category prefix
pills, highlight spans). The view MUST NOT call
`vim.api.nvim_create_namespace` directly.

#### Scenario: First mount requests one namespace
- **WHEN** the view is mounted for the first time
- **THEN** `extmark_pool.concern("output-view")` has been called
  exactly once

#### Scenario: Module audit shows no direct namespace creation
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/output/`
- **THEN** no file in that directory calls
  `vim.api.nvim_create_namespace`

### Requirement: Reuses view-conventions module

The output view SHALL require `nvim-dapper.views.conventions` and use
its published constants for tree rendering, empty-state text, and
loading placeholders. The view MUST NOT re-derive these constants
locally.

#### Scenario: Module audit shows conventions import
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/output/init.lua`
- **THEN** the file contains `require("nvim-dapper.views.conventions")`

### Requirement: Appending OUTPUT session events

The view SHALL append a new entry to its internal state for every
`OUTPUT` session event whose `reason` (DAP category) is enabled in
`show_categories`. If `body.output` contains embedded newlines, each
sub-line SHALL be stored as a separate entry sharing the same category
and source location. Entries are appended in event-arrival order and
the buffer is re-rendered (debounced) after each append batch.

#### Scenario: stdout event appended when enabled
- **WHEN** an `OUTPUT` session event arrives with `reason = "stdout"`
  and `show_categories.stdout = true`
- **THEN** the view's entry list grows by one
- **AND** the buffer is re-rendered showing the new line

#### Scenario: stderr event appended when enabled
- **WHEN** an `OUTPUT` session event arrives with `reason = "stderr"`
  and `show_categories.stderr = true`
- **THEN** the view's entry list grows by one

#### Scenario: Suppressed category is ignored
- **WHEN** an `OUTPUT` session event arrives with `reason = "telemetry"`
  and `show_categories.telemetry = false`
- **THEN** the view's entry list does NOT grow

#### Scenario: Multi-line output splits into multiple entries
- **WHEN** an `OUTPUT` event arrives with `text = "line1\nline2\n"`
- **THEN** the view's entry list grows by two entries (one per
  non-empty sub-line)

### Requirement: Rolling cap via max_lines

When the number of stored entries exceeds `max_lines`, the view SHALL
drop the oldest entries so that the count returns to `max_lines`. This
trimming MUST happen before the buffer is re-rendered.

#### Scenario: Oldest entries are dropped when cap is exceeded
- **WHEN** `max_lines = 5` is configured and 6 entries have been
  appended
- **THEN** the entry list contains exactly 5 entries
- **AND** the first entry is the second one that was originally
  appended

### Requirement: Category prefix rendered as virtual-text extmarks

The buffer lines SHALL contain only the raw output text. The category
prefix (`[out] `, `[err] `, `[con] `, `[tel] `) SHALL be rendered as
a `virt_text` extmark prepended to the line, using the corresponding
highlight group. The view MUST NOT embed the prefix as literal buffer
characters.

#### Scenario: Buffer text contains no prefix characters
- **WHEN** a stdout event with `text = "hello\n"` is appended and
  rendered
- **THEN** `nvim_buf_get_lines` returns a line equal to `"hello"`
  (no `[out]` prefix in the buffer text)

#### Scenario: Category pill appears as virtual text
- **WHEN** a stdout event is rendered
- **THEN** an extmark with `virt_text = {{"[out] ", "DapperOutputStdout"}}`
  exists on that line

### Requirement: Per-category highlight groups

The view SHALL use four named highlight groups for category prefix
virtual text:
- `DapperOutputStdout`   (falls back to `Normal`)
- `DapperOutputStderr`   (falls back to `DiagnosticError`)
- `DapperOutputConsole`  (falls back to `Comment`)
- `DapperOutputTelemetry` (falls back to `NonText`)

These groups SHALL be defined once (via `vim.api.nvim_set_hl` with
`default = true`) at module setup time so that colorschemes can
override them.

#### Scenario: Highlight groups are defined after setup
- **WHEN** `require("nvim-dapper.views.output").setup({})` is invoked
- **THEN** `vim.fn.hlexists("DapperOutputStdout")` returns 1
- **AND** `vim.fn.hlexists("DapperOutputStderr")` returns 1
- **AND** `vim.fn.hlexists("DapperOutputConsole")` returns 1
- **AND** `vim.fn.hlexists("DapperOutputTelemetry")` returns 1

### Requirement: jump-to-source action

The view SHALL implement the universal `jump-to-source` named action.
When invoked on a line that carries a DAP source path, it SHALL open
the file in the most recent non-panel window on the current tabpage
and position the cursor at the reported line and column. When no
source path is available, it SHALL notify the user with
`vim.log.levels.INFO`.

#### Scenario: Jump opens source file
- **WHEN** `jump-to-source` is dispatched on an entry with a valid
  source path and line number
- **THEN** the most recent non-panel window opens the file at the
  correct line

#### Scenario: Jump notifies when no source
- **WHEN** `jump-to-source` is dispatched on an entry with no source
  path
- **THEN** `vim.notify` is called with level `INFO`

### Requirement: clear-output action

The view SHALL implement a `clear-output` named action that removes
all entries from the internal state and re-renders the buffer to its
empty state.

#### Scenario: Clear empties the entry list
- **WHEN** the `clear-output` action is dispatched
- **THEN** the view's entry list is empty
- **AND** the buffer shows the empty-state placeholder

### Requirement: Optional clear on session terminated

When `clear_on_terminate = true` is configured, the view SHALL
automatically invoke its `clear-output` logic when a
`SESSION_TERMINATED` session event is received. When
`clear_on_terminate = false` (the default), the log is preserved
across session boundaries.

#### Scenario: Log cleared on termination when configured
- **WHEN** `clear_on_terminate = true` and a `SESSION_TERMINATED`
  event arrives
- **THEN** the view's entry list is empty after the event is processed

#### Scenario: Log preserved on termination by default
- **WHEN** `clear_on_terminate = false` (default) and a
  `SESSION_TERMINATED` event arrives
- **THEN** the view's entry list retains all previously appended
  entries

### Requirement: Configuration validation

The view's `setup(opts)` function SHALL accept and validate the
following configuration keys:

| Key                 | Type    | Default | Constraint |
|---------------------|---------|---------|------------|
| `max_lines`         | integer | 1000    | ≥ 1        |
| `clear_on_terminate`| boolean | false   | —          |
| `debounce_ms`       | integer | 16      | ≥ 0        |
| `show_categories`   | table   | `{ stdout=true, stderr=true, console=true, telemetry=false }` | all values boolean |

Unknown keys MUST raise an error. Invalid values MUST raise an error.

#### Scenario: Valid opts accepted
- **WHEN** `setup({ max_lines = 500, clear_on_terminate = true })` is
  called
- **THEN** `M.config()` returns `max_lines = 500` and
  `clear_on_terminate = true`

#### Scenario: Unknown key raises error
- **WHEN** `setup({ unknown_key = true })` is called
- **THEN** an error is raised naming the unknown key

#### Scenario: Invalid max_lines raises error
- **WHEN** `setup({ max_lines = 0 })` is called
- **THEN** an error is raised

### Requirement: Read-only buffer

The output view buffer SHALL be non-modifiable from the user's
perspective. All writes are performed programmatically by the render
function via `vim.bo[buf].modifiable` toggling.

#### Scenario: Buffer is not modifiable between renders
- **WHEN** the view is mounted and the initial render completes
- **THEN** `vim.bo[buf].modifiable` is `false`
