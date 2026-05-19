## MODIFIED Requirements

### Requirement: Subscribes to a minimal event set

The view's `on_session_event` handler SHALL act on exactly four event
kinds: `stopped`, `frame_changed`, `continued`, and `session_terminated`
(the canonical event-kind name exported by the session manager; never
the shorthand `terminated`). All other event kinds MUST be ignored. The
handler MUST NOT issue a DAP request directly inside the handler;
instead it MUST enqueue work on a scheduler that runs on `vim.schedule`
so the session manager's dispatch loop is not blocked.

#### Scenario: Stopped triggers a scopes request
- **WHEN** the session manager dispatches `stopped` for the focused
  session
- **THEN** the view enqueues a `scopes` request for the focused frame
- **AND** the `scopes` request is issued via
  `require("dap").session():request("scopes", { frameId = <id> }, cb)`
  on the next `vim.schedule` tick

#### Scenario: Frame_changed re-fetches for the new frame
- **WHEN** the session manager dispatches `frame_changed` with a new
  `frame_id`
- **THEN** the view discards the previous frame's tree state
- **AND** issues a fresh `scopes` request for the new frame

#### Scenario: Continued greys an existing tree
- **WHEN** the session manager dispatches `continued` and the view
  has a non-empty tree from a prior `stopped`
- **THEN** the view marks the tree as stale and re-renders with the
  stale state visually de-emphasised (via the
  `DapperVariablesMeta` highlight group)
- **AND** issues no DAP requests until the next `stopped`

#### Scenario: Continued with empty tree renders session-pending
- **WHEN** the session manager dispatches `continued` and the view's
  tree is empty (e.g. view was just mounted while running, or a
  prior `stopped` produced no scopes)
- **THEN** the view renders the `session-pending` empty state
- **AND** issues no DAP requests

#### Scenario: Session_terminated clears the tree
- **WHEN** the session manager dispatches `session_terminated`
- **THEN** the view clears its tree state
- **AND** renders the `no-session` empty state (per the
  view-conventions module's `empty_states` field)

#### Scenario: Other event kinds are ignored
- **WHEN** the session manager dispatches `output` or
  `thread_changed`
- **THEN** the view issues no DAP request
- **AND** the rendered buffer is unchanged

#### Scenario: Handler does not block the dispatch loop
- **WHEN** `on_session_event` is invoked
- **THEN** the handler returns before any DAP request is issued
- **AND** the DAP request is issued from a subsequent `vim.schedule`
  callback

## ADDED Requirements

### Requirement: Reuses view-conventions module

The view SHALL obtain tree / expand-collapse / empty-state / loading /
jump-to-source / retry constants by requiring
`nvim-dapper.views.conventions` and SHALL NOT redefine any of the
fields published by that module. The view SHALL use the
view-conventions-published highlight groups (the
`DapperVariables{String,Number,Boolean,Function,Nullish,Object,Error,Name,Meta}`
family) and SHALL NOT introduce a parallel `DapperVariables*`-shaped
local highlight family. Requiring the conventions module at first
mount transitively installs the type-aware highlight defaults via the
conventions module's own install path; the view does not call
`hi default link` itself.

#### Scenario: View source requires the conventions module
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/variables/`
- **THEN** at least one file requires
  `"nvim-dapper.views.conventions"`
- **AND** no file in that directory requires the now-deleted
  `"nvim-dapper.views.variables.conventions"`

#### Scenario: View does not redefine convention fields
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/variables/`
- **THEN** no file in that directory contains a local definition of
  `tree`, `actions`, `empty_states`, `loading`, `jump_to_source`,
  or `retry` shaped to shadow the conventions module's tables

#### Scenario: View does not install the highlight family directly
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/variables/`
- **THEN** no file in that directory calls
  `vim.api.nvim_set_hl(_, "DapperVariables<X>", _)` or
  `vim.cmd("hi default link DapperVariables<X> ...")` for any
  `<X>` in the type-aware family
- **AND** the installs happen via the conventions module's first-
  require side-effect

## REMOVED Requirements

### Requirement: Reusable view-author conventions surfaced explicitly
**Reason**: Variables-view is no longer the owner of the shared
view-author conventions surface. The conventions module has been
extracted into its own `view-conventions` capability at
`nvim-dapper.views.conventions`, where all four Phase 1 views (and any
future view) consume it as a peer. Variables-view's continued ownership
encoded the historical accident that it shipped first into the plugin's
stable `require` path.
**Migration**: The six published conventions (`tree`, `actions`,
`empty_states`, `loading`, `jump_to_source`, `retry`) and the
`DapperVariables*` highlight family are now published by
`nvim-dapper.views.conventions`. Consumers MUST update their
`require("nvim-dapper.views.variables.conventions")` calls to
`require("nvim-dapper.views.conventions")`. The field shapes and
exported names are preserved verbatim; only the require path changes.
The `DapperVariables*` group names are also preserved (renaming them
would break user re-links in colorschemes); they are documented in the
new capability as the shared visual surface, not as a variables-view
concern. See the `view-conventions` capability spec for the full
conventions surface.
