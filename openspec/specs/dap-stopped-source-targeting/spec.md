# dap-stopped-source-targeting Specification

## Purpose
TBD - created by archiving change fix-step-source-targeting. Update Purpose after archive.
## Requirements
### Requirement: Stopped-frame jumps avoid Dapper panel windows

Dapper-managed stopped-frame targeting SHALL configure upstream `nvim-dap`
automatic source jumps so they do not replace Dapper panel/view buffers or
other special non-source windows. When enabled, Dapper MUST install a
`switchbuf` function that reuses an eligible source/editing window when one
exists and otherwise opens source in a split outside the panel. Eligible
windows follow the shared source-navigation targeting rules.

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

#### Scenario: Helper windows are ineligible stopped-frame targets

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** the current tab contains a `dap-repl` window, a terminal window, and
  one editing source window
- **AND** upstream `nvim-dap` requests a jump to stopped source buffer `S`
- **THEN** source buffer `S` is displayed in the editing source window
- **AND** neither the REPL nor terminal window displays source buffer `S`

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

When Dapper-managed stopped-frame targeting is enabled, Dapper SHALL apply the
managed `switchbuf` policy to `dap.defaults.fallback.switchbuf` and to
adapter-specific `dap.defaults.<type>.switchbuf` values that would otherwise
bypass fallback for an active or newly-created session type. Dapper MUST record
the prior fallback and adapter-specific values it replaces and MUST restore a
recorded value on disable only when that scope still contains Dapper's managed
value.

If Dapper-managed targeting is enabled before `dap` can be required, Dapper
SHALL keep the enabled intent pending and complete installation once `dap`
becomes available. Disabling managed targeting MUST clear any pending install.

#### Scenario: Default setup preserves custom switchbuf

- **WHEN** a user sets `require("dap").defaults.fallback.switchbuf` before
  `require("nvim-dapper").setup({})`
- **THEN** Dapper does not replace that `switchbuf` value

#### Scenario: Default setup preserves adapter-specific switchbuf

- **WHEN** a user sets `require("dap").defaults.debugpy.switchbuf` before
  `require("nvim-dapper").setup({})`
- **THEN** Dapper does not replace that adapter-specific `switchbuf` value

#### Scenario: Managed setup installs Dapper switchbuf function

- **WHEN** a user enables Dapper-managed stopped-frame targeting in
  `require("nvim-dapper").setup(...)`
- **THEN** Dapper installs a function at
  `dap.defaults.fallback.switchbuf`
- **AND** automatic stopped-frame jumps use Dapper-managed target-window
  selection

#### Scenario: Managed setup covers adapter-specific defaults

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** `dap.defaults.debugpy.switchbuf` is set to a custom policy that would
  override fallback
- **AND** a debugpy session is created or active
- **THEN** stopped-frame jumps for that session use Dapper-managed
  target-window selection
- **AND** Dapper records the prior debugpy switchbuf value for restoration

#### Scenario: Disable restores managed scopes only

- **WHEN** Dapper-managed stopped-frame targeting replaced fallback and debugpy
  switchbuf values
- **AND** the user disables Dapper-managed stopped-frame targeting
- **THEN** each scope still containing Dapper's managed switchbuf is restored to
  its recorded prior value
- **AND** any scope the user changed after Dapper installation is left unchanged

#### Scenario: Setup before dap load installs later

- **WHEN** `require("nvim-dapper").setup({ stopped_frame_source_targeting = true })`
  runs before `dap` can be required
- **AND** `dap` becomes requireable later in the same Neovim session
- **THEN** Dapper installs its managed `switchbuf` policy without requiring the
  user to call setup a second time

### Requirement: Managed switchbuf failures recover visibly

Dapper-managed stopped-frame targeting SHALL not silently swallow a
target-selection failure and leave nvim-dap with no visible source jump. If the
managed `switchbuf` implementation encounters an error after nvim-dap requests
a stopped-frame jump, Dapper MUST emit a warning and then attempt a
deterministic recovery path. The recovery path MUST display the requested
buffer in an eligible target if one can be selected, or open a split for the
requested buffer when the buffer is valid.

#### Scenario: Managed switchbuf error opens requested buffer

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** the managed target-selection path raises an error while handling
  source buffer `S`
- **THEN** Dapper emits a warning notification
- **AND** Dapper still displays source buffer `S` in an eligible source window
  or newly opened split when `S` is valid

#### Scenario: Invalid requested buffer only warns

- **WHEN** Dapper-managed stopped-frame targeting is enabled
- **AND** upstream `nvim-dap` requests a jump to an invalid buffer number
- **THEN** Dapper emits a warning notification
- **AND** Dapper does not replace any Dapper panel buffer or special helper
  window
