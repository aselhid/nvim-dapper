# dap-stopped-source-targeting Specification

## Purpose
TBD - created by archiving change fix-step-source-targeting. Update Purpose after archive.
## Requirements
### Requirement: Stopped-frame jumps avoid Dapper panel windows

Dapper-managed stopped-frame targeting SHALL configure upstream `nvim-dap`
automatic source jumps so they do not replace the currently focused Dapper
panel/view buffer. When enabled, Dapper MUST install a `switchbuf` function
that reuses an eligible source/editing window when one exists and otherwise
opens source in a split outside the panel.

#### Scenario: Step stops while focus is in a panel buffer

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** the current window displays a Dapper panel buffer
- **AND** upstream `nvim-dap` requests a jump to stopped source buffer `S`
- **THEN** the Dapper panel window keeps displaying its Dapper buffer
- **AND** source buffer `S` is displayed in an eligible source window or in a
  newly opened split
- **AND** the cursor in that source window moves to the stopped line and column

#### Scenario: Split panel panes are ineligible

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** the current tab contains two Dapper panel panes and one editing source
  window
- **AND** upstream `nvim-dap` requests a jump to stopped source buffer `S`
- **THEN** neither Dapper panel pane displays source buffer `S`
- **AND** the editing source window displays source buffer `S`
- **AND** no new split is opened

### Requirement: Open source windows are reused before splitting

Dapper-managed stopped-frame targeting SHALL use Dapper's managed `switchbuf`
function to reuse an eligible source/editing window before opening a split. If
the stopped source buffer is already open in an eligible current-tab window,
Dapper MUST reuse that window. If the stopped source buffer is not open but an
eligible source/editing window exists, Dapper MUST display the stopped source
buffer in that existing window. Dapper MUST open a new split only when no
eligible source/editing window exists in the current tabpage.

#### Scenario: Open source buffer is reused

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** source buffer `S` is already open in a source window
- **AND** the user focuses a Dapper panel and steps
- **AND** upstream `nvim-dap` requests a jump to stopped source buffer `S`
- **THEN** the existing source window displays source buffer `S`
- **AND** no Dapper panel window displays source buffer `S`
- **AND** no new split is opened

#### Scenario: Unopened source buffer reuses existing source window

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** an eligible source/editing window exists in the current tabpage
- **AND** source buffer `S` is not open in any current-tab window
- **AND** upstream `nvim-dap` requests a jump to stopped source buffer `S`
- **THEN** source buffer `S` is displayed in the existing eligible
  source/editing window
- **AND** no Dapper panel window displays source buffer `S`
- **AND** no new split is opened

#### Scenario: Missing source window opens a split

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** no eligible source/editing window exists in the current tabpage
- **AND** upstream `nvim-dap` requests a jump to stopped source buffer `S`
- **THEN** a new split is opened for source buffer `S`
- **AND** no Dapper panel window is replaced

### Requirement: Missing source window opens outside the panel

Dapper-managed stopped-frame targeting SHALL open a split outside the Dapper
panel when no open source window can be reused. The source jump MUST NOT replace
any Dapper-owned panel/view buffer.

#### Scenario: Only panel windows are open

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** every current-tab window displays a Dapper panel buffer
- **AND** upstream `nvim-dap` requests a jump to stopped source buffer `S`
- **THEN** a new non-Dapper editing window is opened for source buffer `S`
- **AND** every existing Dapper panel window keeps displaying its Dapper buffer

### Requirement: Custom nvim-dap switchbuf is preserved unless managed

Dapper SHALL NOT overwrite a user-provided `nvim-dap` `switchbuf` function or
string during a default setup. Dapper MAY install its own `nvim-dap`
`switchbuf` function only when the user explicitly enables Dapper-managed
stopped-frame targeting.

#### Scenario: Default setup preserves custom switchbuf

- **WHEN** a user sets `require("dap").defaults.fallback.switchbuf` before
  `require("nvim-dapper").setup({})`
- **THEN** Dapper does not replace that `switchbuf` value

#### Scenario: Managed setup installs Dapper switchbuf function

- **WHEN** a user enables Dapper-managed stopped-frame targeting in
  `require("nvim-dapper").setup(...)`
- **THEN** Dapper installs a function at
  `dap.defaults.fallback.switchbuf`
- **AND** automatic stopped-frame jumps use Dapper-managed target-window
  selection
