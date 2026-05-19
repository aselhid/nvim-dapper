## MODIFIED Requirements

### Requirement: Downstream isolation enforced by CI

A CI lint MUST reject:
- any import of `dap.listeners` from any file under `lua/nvim-dapper/`
  outside `lua/nvim-dapper/session/`;
- any access to `require("dap").session` (the function itself, or any
  field on its result) from any file under `lua/nvim-dapper/` outside
  `lua/nvim-dapper/session/`, **except** for calls of the exact shape
  `require("dap").session():request(command, args, callback)` from
  files under `lua/nvim-dapper/views/`. Views MAY use this shape to
  issue DAP requests (e.g. `scopes`, `variables`) for the data they
  render. All other field access on `require("dap").session()` from
  view files remains rejected;
- any read of the `data` field on a `dapper.SessionEvent` from any file
  under `lua/nvim-dapper/` outside `lua/nvim-dapper/session/`.

The session manager itself MUST NOT issue DAP requests — the existing
"No UI, no DAP request orchestration" requirement is unchanged. The
narrowing above grants only views the right to issue requests; it does
not introduce a request-proxy API on the manager.

#### Scenario: Downstream view importing dap.listeners fails CI
- **WHEN** a file under `lua/nvim-dapper/views/` calls
  `dap.listeners.after.event_stopped[...] = ...`
- **THEN** the CI lint step fails identifying the file and the disallowed
  access

#### Scenario: Downstream view reading event.data fails CI
- **WHEN** a file under `lua/nvim-dapper/views/` reads `event.data` from
  a session-manager event
- **THEN** the CI lint step fails identifying the file and the disallowed
  read

#### Scenario: View issuing a DAP request via session:request passes CI
- **WHEN** a file under `lua/nvim-dapper/views/variables/` calls
  `require("dap").session():request("scopes", { frameId = 1 }, cb)`
- **THEN** the CI lint step passes for that call site

#### Scenario: View accessing a non-request field on dap.session fails CI
- **WHEN** a file under `lua/nvim-dapper/views/variables/` reads
  `require("dap").session().capabilities` or any field other than
  invoking `:request(...)`
- **THEN** the CI lint step fails identifying the file and the disallowed
  access

#### Scenario: Non-view downstream module attempting dap.session:request fails CI
- **WHEN** a file under `lua/nvim-dapper/panel/` calls
  `require("dap").session():request(...)`
- **THEN** the CI lint step fails identifying the file and the disallowed
  access (the narrow allowance is scoped to `lua/nvim-dapper/views/`
  only)
