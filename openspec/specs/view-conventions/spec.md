# view-conventions Specification

## Purpose
TBD - created by archiving change extract-view-conventions-module. Update Purpose after archive.

## Requirements
### Requirement: Shared view-author conventions module

The plugin SHALL expose a single module at the require path
`nvim-dapper.views.conventions` (sourced from
`lua/nvim-dapper/views/conventions.lua` or
`lua/nvim-dapper/views/conventions/init.lua`) that is the SINGLE
SOURCE OF TRUTH for the shared view-author conventions. Every panel
view that renders a tree, an empty state, a loading placeholder, or
that exposes a universal named action SHALL require this module
rather than re-derive any of its constants locally. No view may
mutate the returned table at runtime; the module returns a frozen
view so an accidental write from any consumer is rejected at the
language level.

The module MUST NOT import `dap`, the session manager, the extmark
pool, the panel module, or any view module. Its only runtime
dependency is `vim.api`. The module's published surface MUST contain
exactly the following top-level fields, each populated per the named
sub-requirements below:

- `tree`
- `actions`
- `empty_states`
- `loading`
- `jump_to_source`
- `retry`

#### Scenario: Module is loadable at the documented path
- **WHEN** any consumer invokes
  `require("nvim-dapper.views.conventions")`
- **THEN** the call returns a non-nil table
- **AND** the table contains the six top-level fields above

#### Scenario: Module is a singleton across requires
- **WHEN** two callers each invoke
  `require("nvim-dapper.views.conventions")`
- **THEN** both receive the same module table (same reference)

#### Scenario: Returned table is frozen
- **WHEN** any consumer attempts
  `conventions.tree = {}` or
  `conventions.actions.expand = function() end`
- **THEN** the assignment is rejected at the Lua level (raises an
  error or is a silent no-op via `__newindex`, at the module's
  discretion; the contract is that the consumer's mutation has no
  effect on subsequent reads by any other consumer)
- **AND** a subsequent read of the field returns the original value

#### Scenario: Module has no DAP or session coupling
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/conventions/`
- **THEN** no file in that directory `require`s `dap`,
  `dap.listeners`, `nvim-dapper.session`, `nvim-dapper.panel.main`,
  `nvim-dapper.extmark_pool`, or any `nvim-dapper.views.<view>`
  module

### Requirement: Tree-rendering recipe

The module's `tree` field SHALL publish the indent step (2 columns),
the collapsed-node expand marker (`▸`), the expanded-node expand
marker (`▾`), and the rule that indent guides are rendered as
extmarks under the consuming view's pool namespace (not as literal
buffer characters). The field is a frozen table; consuming views read
from it but never write to it.

#### Scenario: tree exposes the documented constants
- **WHEN** a consumer reads `conventions.tree`
- **THEN** the returned table contains `indent_step = 2`,
  `marker_collapsed = "▸"`, `marker_expanded = "▾"`

#### Scenario: tree documents the indent-guide rendering rule
- **WHEN** a consumer reads `conventions.tree.indent_guide_via`
- **THEN** the returned value is the string `"extmark"` (a
  documentation tag indicating the indent guide is rendered via
  extmark, not by emitting literal whitespace characters)

### Requirement: Universal named-action vocabulary

The module's `actions` field SHALL publish exactly six universal
named action names — `expand`, `collapse`, `expand-all-children`,
`collapse-all-children`, `jump-to-source`, `retry` — and the rule
that consuming views MUST NOT bind these to keys themselves (binding
is `add-debugger-keybinds`'s responsibility). View-specific actions
(such as `load-more`, `add-watch`, `remove-watch`,
`edit-watch-expression`, `toggle-enabled`, `remove`,
`edit-condition`, `jump-to-frame`) MUST NOT appear in
`conventions.actions`; they live on each owning view's local action
module.

The handler signature for every name in `conventions.actions` is
`function(ctx, node)` (per the view's published action surface). The
conventions module exposes the names as data; views are free to
dispatch by name without importing each other.

#### Scenario: actions exposes exactly the six universal names
- **WHEN** a consumer reads `conventions.actions`
- **THEN** the returned table contains exactly six entries with
  string keys: `"expand"`, `"collapse"`,
  `"expand-all-children"`, `"collapse-all-children"`,
  `"jump-to-source"`, `"retry"`

#### Scenario: View-specific action names are absent
- **WHEN** a consumer reads `conventions.actions`
- **THEN** the returned table does NOT contain entries with keys
  `"load-more"`, `"add-watch"`, `"remove-watch"`,
  `"edit-watch-expression"`, `"toggle-enabled"`, `"remove"`,
  `"edit-condition"`, or `"jump-to-frame"`

### Requirement: Empty-state names

The module's `empty_states` field SHALL publish exactly three empty-
state names — `no-session`, `session-pending`, `no-data` — each
rendered by consuming views as a single buffer line using the
`DapperVariablesMeta` highlight group, centred horizontally if the
panel width exceeds the message length. The exact per-view wording
per state is part of each view's public surface and is documented in
`docs/contributing.md` (out of scope for this module; see review
H2 for the deferred decision to absorb the wording).

#### Scenario: empty_states exposes the documented names
- **WHEN** a consumer reads `conventions.empty_states`
- **THEN** the returned table contains exactly three entries
  with keys `"no-session"`, `"session-pending"`, `"no-data"`

### Requirement: Loading-state convention

The module's `loading` field SHALL publish the non-blocking single-
line placeholder convention rendered with `DapperVariablesMeta` at
the position where data will appear (e.g. `  loading scopes…`). No
spinner animation is required in v1. The placeholder MUST be
replaceable atomically by consuming views (a single buffer edit
replaces placeholder with content — no flicker between placeholder
and final rows).

#### Scenario: loading exposes the documented convention shape
- **WHEN** a consumer reads `conventions.loading`
- **THEN** the returned table contains a `highlight_group` field
  equal to `"DapperVariablesMeta"` and an
  `atomic_replacement = true` documentation flag

### Requirement: Jump-to-source named-action shape

The module's `jump_to_source` field SHALL publish the action name
`jump-to-source`, its handler signature `function(ctx, node)`, the
rule that the action targets the "previously focused source window"
tracked by each view via `on_focus`/`on_blur`, the fallback order
(stored candidate → first non-panel window in the tabpage → new
horizontal split above the panel), and the no-op-with-info-notify
behaviour when no source location is available.

#### Scenario: jump_to_source exposes the documented contract
- **WHEN** a consumer reads `conventions.jump_to_source`
- **THEN** the returned table contains a `name` field equal to
  `"jump-to-source"`, a `signature` field equal to
  `"function(ctx, node)"`, and a `fallback_order` field whose
  value is the array
  `{"stored-candidate", "first-non-panel-window", "new-horizontal-split"}`

### Requirement: Retry-on-failure named-action shape

The module's `retry` field SHALL publish the action name `retry`,
its handler signature `function(ctx, node)`, the rule that error
rows render with `DapperVariablesError`, and the rule that `retry`
re-issues the request associated with the row at the cursor.
Universal across all tree-bearing views because all such views have
failable requests.

#### Scenario: retry exposes the documented contract
- **WHEN** a consumer reads `conventions.retry`
- **THEN** the returned table contains a `name` field equal to
  `"retry"`, a `signature` field equal to
  `"function(ctx, node)"`, and an `error_highlight_group` field
  equal to `"DapperVariablesError"`

### Requirement: Type-aware highlight family installation

The module SHALL install — once, idempotently, at first require —
the `hi default link` defaults for the nine highlight groups that
form the shared type-aware visual surface for panel views:

- `DapperVariablesString`   → `String`
- `DapperVariablesNumber`   → `Number`
- `DapperVariablesBoolean`  → `Boolean`
- `DapperVariablesFunction` → `Function`
- `DapperVariablesNullish`  → `Constant`
- `DapperVariablesObject`   → `Type`
- `DapperVariablesError`    → `DiagnosticError`
- `DapperVariablesName`     → `Identifier`
- `DapperVariablesMeta`     → `Comment`

The names are preserved verbatim from variables-view's prior
ownership of the family. They are NOT renamed by this change because
users may have re-linked them in colorschemes and renaming is a
user-visible API break.

The install MUST be idempotent: a second require (or a second
`_install_highlights()` call) MUST NOT raise and MUST NOT clobber
non-default user re-links. (Neovim's `hi default link` is itself
idempotent against user `hi link`; this requirement just makes the
contract explicit.)

#### Scenario: Defaults are installed on first require
- **WHEN** a consumer invokes
  `require("nvim-dapper.views.conventions")` for the first time in
  a fresh Neovim session
- **THEN** every group in the table above exists and is linked via
  `hi default link` to its listed default
- **AND** no error or warning is raised

#### Scenario: Second require does not re-install
- **WHEN** a consumer invokes
  `require("nvim-dapper.views.conventions")` a second time (after
  any number of other operations)
- **THEN** no additional `nvim_set_hl` or `hi default link` call is
  observable beyond those issued at first require
- **AND** every group remains linked

#### Scenario: User re-link survives second require
- **WHEN** the user re-links `DapperVariablesString` to a custom
  group `MyString` between first and second require
- **THEN** after the second require, `DapperVariablesString`
  remains linked to `MyString` (the second require does NOT
  overwrite the user's link)

### Requirement: Test reset hook

The module SHALL expose a private `_reset()` function used by the
test suite to return the module to its post-load state.
`_reset()` MUST flip the internal "installed" flag and re-run
`_install_highlights()`. `_reset()` MUST NOT be part of the public
API surface documented for plugin consumers.

#### Scenario: _reset re-installs the defaults
- **WHEN** a test unlinks several `DapperVariables*` groups (e.g.
  via `vim.api.nvim_set_hl(0, "DapperVariablesString", {})`) and
  then invokes the module's `_reset()`
- **THEN** every group in the type-aware family is again linked to
  its documented default via `hi default link`

#### Scenario: _reset is not on the public surface
- **WHEN** a consumer reads
  `require("nvim-dapper.views.conventions")._reset`
- **THEN** the field is either absent from any documented public
  surface OR is named with the leading underscore that conventionally
  marks it as test-only (the function itself MAY be reachable from
  Lua at runtime; it is excluded only from the documented public
  API)
