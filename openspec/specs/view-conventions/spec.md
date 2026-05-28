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

The module SHALL install idempotent `hi default link` defaults for the nine
highlight groups that form the shared type-aware visual surface for panel
views:

- `DapperVariablesString`   -> `String`
- `DapperVariablesNumber`   -> `Number`
- `DapperVariablesBoolean`  -> `Boolean`
- `DapperVariablesFunction` -> `Function`
- `DapperVariablesNullish`  -> `Constant`
- `DapperVariablesObject`   -> `Type`
- `DapperVariablesError`    -> `DiagnosticError`
- `DapperVariablesName`     -> `Identifier`
- `DapperVariablesMeta`     -> `Comment`

The names are preserved verbatim from variables-view's prior ownership of the
family. They are NOT renamed by this change because users may have re-linked
them in colorschemes and renaming is a user-visible API break.

The install MUST run at first require and MUST also be re-run after
colorscheme changes. Every runtime install MUST use default links so a user
or colorscheme-provided non-default relink is not clobbered. A second require
without a relevant runtime event MUST remain idempotent and MUST NOT perform
unbounded duplicate installation work.

#### Scenario: Defaults are installed on first require
- **WHEN** a consumer invokes
  `require("nvim-dapper.views.conventions")` for the first time in
  a fresh Neovim session
- **THEN** every group in the table above exists and is linked via
  `hi default link` to its listed default
- **AND** no error or warning is raised

#### Scenario: Second require does not duplicate install work
- **WHEN** a consumer invokes
  `require("nvim-dapper.views.conventions")` a second time without a
  colorscheme event or explicit reset
- **THEN** no additional highlight installation work is required solely because
  of the second require
- **AND** every group remains linked

#### Scenario: User re-link survives second require
- **WHEN** the user re-links `DapperVariablesString` to a custom
  group `MyString` between first and second require
- **THEN** after the second require, `DapperVariablesString`
  remains linked to `MyString` (the second require does NOT
  overwrite the user's link)

#### Scenario: Colorscheme reload restores cleared defaults
- **WHEN** a colorscheme reload clears `DapperVariablesString`
- **AND** the `ColorScheme` event runs after that reload
- **THEN** `DapperVariablesString` is linked to `String` again via the
  documented default-link behavior

#### Scenario: Colorscheme user relink survives reinstall
- **WHEN** a colorscheme reload links `DapperVariablesString` to custom group
  `MyString`
- **AND** the `ColorScheme` event runs after that reload
- **THEN** `DapperVariablesString` remains linked to `MyString`
- **AND** Dapper does not overwrite the user's colorscheme link with `String`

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

### Requirement: Single-in-flight DAP request queue

The conventions module SHALL publish a `fetch_policy` field that
documents the **single-in-flight DAP request queue** contract every
panel view that issues DAP requests against the focused session
follows: at most one DAP request from a given view is in flight at
a time, and additional requests issued while a request is in flight
are enqueued and drained in submission order. The queue spans every
DAP command kind the view issues (e.g. `evaluate`, `variables`),
not per-command — a `variables` fetch and an `evaluate` from the
same view do NOT run concurrently.

Per-view DAP-request quotas (one `evaluate` per submission, one
`variables` per `expand`, one `variables` per `load-more`) are
defined by each view's own §3.4-compliance requirements and are
unaffected by this contract; this requirement covers only the
cross-kind concurrency cap.

#### Scenario: fetch_policy exposes the documented constant

- **WHEN** a consumer reads `conventions.fetch_policy`
- **THEN** the returned table contains a `max_in_flight = 1` field
- **AND** the table contains a `cross_command_serialised = true`
  documentation flag indicating the cap is enforced across all DAP
  commands the consuming view issues, not per-command

### Requirement: Stale-response rejection via generation counter

The conventions module SHALL publish a `staleness` field that
documents the **generation-counter staleness contract** every panel
view that issues DAP requests follows. Each consuming view
maintains a monotonic generation counter, bumps it on a view-
specific taxonomy of session and user events (each view's spec
enumerates its own bump-event set), and captures the current
generation when issuing a request. The response handler MUST drop
the response if the captured generation is strictly less than the
current generation at the time the response arrives.

Views MAY layer additional per-request identity tokens (e.g. a
per-entry id for views with a finite entry set) on top of the
generation check; the conventions contract is the *floor* — the
generation check MUST always apply, but a view may drop responses
for additional reasons.

The bump-event taxonomy is intentionally NOT part of this
convention: a view that mounts only paused-state data subscribes
to different events than one with an editable input line. Each
view's spec enumerates the events that bump its generation; this
convention only requires the mechanism.

#### Scenario: staleness exposes the documented contract

- **WHEN** a consumer reads `conventions.staleness`
- **THEN** the returned table contains a `mechanism =
  "generation-counter"` field
- **AND** the table contains a `drop_when = "captured_gen <
  current_gen"` field naming the floor drop condition
- **AND** the table contains a `taxonomy_owner = "view"`
  documentation flag indicating each view enumerates its own
  bump-event set

### Requirement: Terminate-time transcript-retention convention

The conventions module SHALL publish a `clear_on_terminate` field
that documents the convention for whether a view that accumulates
session-derived rendered state across the session lifetime (e.g. a
transcript, an event log) clears that state on `session_terminated`
or retains it.

Views with such state SHALL accept a boolean `clear_on_terminate`
option in their `setup({})` configuration. The default is `false`
(retain rendered state on termination; the user can still inspect
the last session's output after the adapter detaches). When set to
`true`, the view clears its rendered state on `session_terminated`
and renders the conventional `no-session` empty state.

Views without across-session rendered state (variables, stack,
breakpoints — these re-render from current adapter state each
pause) MUST NOT expose `clear_on_terminate`; the option is
meaningless for them.

#### Scenario: clear_on_terminate exposes the documented convention

- **WHEN** a consumer reads `conventions.clear_on_terminate`
- **THEN** the returned table contains a `default = false` field
- **AND** the table contains an `applies_to = "views with
  across-session rendered state"` documentation field

### Requirement: Editable-region TextChanged guard convention

The conventions module SHALL publish an `editable_region` field
that documents the **TextChanged guard pattern** views with a
user-editable region inside an otherwise read-only buffer follow.
Views with an editable region SHALL keep `modifiable = true` on
the buffer and SHALL guard the read-only region with a buffer-
local `TextChanged` + `TextChangedI` autocmd that compares the
buffer's non-editable lines against the view's authoritative
internal state and re-renders the buffer from state on the next
`vim.schedule` tick when they diverge.

The guard MUST short-circuit re-entry: when the guard's own
re-render emits buffer mutations that re-fire `TextChanged`, the
handler MUST set a `reverting = true` flag (or equivalent) to
short-circuit the recursive fire. The guard MUST NOT use
`nomodifiable` to enforce the read-only invariant — the editable
region must remain user-editable.

Views WITHOUT an editable region (variables, stack, breakpoints,
watches) MUST instead use `modifiable = false` on the scratch
buffer; the guard pattern applies only when a portion of the
buffer is user-editable by design.

#### Scenario: editable_region exposes the documented convention

- **WHEN** a consumer reads `conventions.editable_region`
- **THEN** the returned table contains a `mechanism =
  "TextChanged-guard"` field
- **AND** the table contains a `modifiable = true` field
  documenting the buffer-option contract
- **AND** the table contains a `recursion_guard = "reverting-flag"`
  field naming the re-entry protection mechanism
- **AND** the table contains a `schedule_via = "vim.schedule"`
  field documenting that the revert is deferred to the next
  scheduler tick
