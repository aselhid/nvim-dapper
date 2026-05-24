## ADDED Requirements

### Requirement: Debug statusline for panel windows

When the panel is open, every panel split window SHALL use a custom
window-local `statusline` so panel windows do not display Neovim's default
scratch-buffer `[Scratch]` presentation.

Exactly one panel split SHALL display the focused debug status returned by
`require("nvim-dapper.session").current_status()`. This split is the status
carrier:

- for wide panel layouts, the carrier SHALL be the leftmost split;
- for tall panel layouts, the carrier SHALL be the bottom-most split.

Every non-carrier panel split SHALL use a blank custom `statusline` that does
not display the debug status and does not display `[Scratch]`.

The panel statusline SHALL format states compactly:

- `IDLE`
- `● RUNNING`
- `⏸ PAUSED`
- `✕ STOPPED`

When available, paused location SHALL be appended directly after the paused
state, for example `⏸ PAUSED @ auth.js:18`. Profile metadata SHALL be rendered
as `Profile: <name>`. Process or connection metadata SHALL be rendered inside
parentheses after the profile, preferring `PID: <pid>` over `✈ <connection>`
over target text. Sections SHALL be separated with ` | `. The carrier
statusline SHALL use the same highlight group as the active panel view label.

The panel SHALL refresh the carrier and non-carrier statuslines synchronously
after panel open, view switches that recreate or reconfigure panel windows, and
any session event received by the panel's existing main-panel session
subscription. The statusline formatter MUST NOT import `dap`, call
`dap.session()`, read
`dapper.SessionEvent.data`, or issue DAP requests.

#### Scenario: Single-split panel replaces scratch statusline

- **WHEN** the panel opens with no active or remembered debug session
- **THEN** the panel window's `statusline` is set to a custom value containing
  `IDLE`
- **AND** the panel window's `statusline` does not contain `[Scratch]`

#### Scenario: Wide panel renders status only on leftmost split

- **WHEN** the panel is open in a wide layout with two left-to-right split
  windows
- **AND** `session.current_status()` returns `state = "running"`,
  `profile = "Remote-Docker"`, and `connection = "192.168.1.50"`
- **AND** the panel refreshes its statusline
- **THEN** the leftmost split window's `statusline` contains
  `● RUNNING | Profile: Remote-Docker (✈ 192.168.1.50)`
- **AND** the right split window's `statusline` is blank
- **AND** neither split window's `statusline` contains `[Scratch]`

#### Scenario: Tall panel renders status only on bottom-most split

- **WHEN** the panel is open in a tall layout with two top-to-bottom split
  windows
- **AND** `session.current_status()` returns `state = "running"` and
  `profile = "Remote-Docker"`
- **AND** the panel refreshes its statusline
- **THEN** the bottom-most split window's `statusline` contains `● RUNNING`
- **AND** the bottom-most split window's `statusline` contains
  `Profile: Remote-Docker`
- **AND** the top split window's `statusline` is blank
- **AND** neither split window's `statusline` contains `[Scratch]`

#### Scenario: Running status renders profile and connection on carrier

- **WHEN** `session.current_status()` returns `state = "running"`,
  `profile = "Remote-Docker"`, and `connection = "192.168.1.50"`
- **AND** the panel refreshes its statusline
- **THEN** the carrier split window's `statusline` contains
  `● RUNNING | Profile: Remote-Docker (✈ 192.168.1.50)`

#### Scenario: Paused status renders source location on carrier

- **WHEN** `session.current_status()` returns `state = "paused"`,
  `profile = "Remote-Docker"`, and `location = "@ auth.js:18"`
- **AND** the panel refreshes its statusline
- **THEN** the carrier split window's `statusline` contains
  `⏸ PAUSED @ auth.js:18 | Profile: Remote-Docker`

#### Scenario: Process id is preferred over connection detail on carrier

- **WHEN** `session.current_status()` returns `state = "running"`,
  `profile = "Node API"`, `pid = 12345`, and `connection = "localhost:9229"`
- **AND** the panel refreshes its statusline
- **THEN** the carrier split window's `statusline` contains
  `● RUNNING | Profile: Node API (PID: 12345)`
- **AND** the carrier split window's `statusline` does not render
  `localhost:9229` in the profile detail section

#### Scenario: Stopped status retains last profile on carrier

- **WHEN** `session.current_status()` returns `state = "stopped"` and
  `profile = "Remote-Docker"`
- **AND** the panel refreshes its statusline
- **THEN** the carrier split window's `statusline` contains
  `✕ STOPPED | Profile: Remote-Docker`

#### Scenario: Session event refreshes statusline synchronously

- **WHEN** the panel is open and the carrier statusline currently contains
  `● RUNNING`
- **AND** the panel receives a `stopped` session event after the session
  manager status has changed to `state = "paused"` and
  `location = "@ auth.js:18"`
- **THEN** the carrier split window's `statusline` contains
  `⏸ PAUSED @ auth.js:18` before the panel session-event handler returns
- **AND** non-carrier split window statuslines remain blank

#### Scenario: Winbar switcher remains unchanged

- **WHEN** the panel renders a debug statusline
- **THEN** the panel split `winbar` still contains the split's view names and
  click handlers
- **AND** active and inactive view highlight groups remain controlled by the
  existing winbar behavior
- **AND** the debug statusline uses the active view label highlight group
