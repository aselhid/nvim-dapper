## Why

Enabling the breakpoints view's caught/uncaught exception filters does not
currently cause thrown exceptions to pause the active debug session. Users can
see and toggle exception filters in the panel, but the mutation path is not
aligned with `nvim-dap`'s session-local exception breakpoint API.

## What Changes

- Update the breakpoints view's exception-filter mutation path so toggling an
  exception filter arms the active session's exception breakpoints through
  `nvim-dap`'s session helper.
- Keep exception breakpoint changes session-local only: Dapper must not mutate
  `dap.defaults`, adapter defaults, project configuration, or any persistent
  store.
- Keep the session manager observational. It continues to update
  `current_exception_filters()` only after observing a successful
  `setExceptionBreakpoints` response.
- Preserve the existing breakpoints view contract that source/function
  breakpoint mutations remain serialized with exception-filter mutations.
- Add regression coverage proving an enabled caught/uncaught filter issues the
  session-local exception breakpoint request and that Dapper's rendered state is
  driven by the observed response.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `breakpoints-view`: exception-filter `toggle-enabled` and
  `edit-condition` actions must arm exception breakpoints for the active
  session only, using `nvim-dap`'s session-local exception breakpoint helper
  rather than changing defaults or persistent configuration.
- `dap-session-manager`: clarify that exception-filter state is updated only
  from observed `setExceptionBreakpoints` responses, preserving the manager's
  no-request-orchestration boundary while supporting the fixed view behavior.

## Impact

- Affected code:
  - `lua/nvim-dapper/views/breakpoints/init.lua`
  - `lua/nvim-dapper/session/manager.lua`
  - `tests/views/breakpoints/mutations_spec.lua`
  - `tests/session/breakpoints_spec.lua`
  - possibly `tests/helpers/dap_stub.lua` or
    `tests/session/mock_adapter.lua` if test helpers need to model the
    `nvim-dap` session helper.
- No public configuration changes.
- No persistence or default-setting changes.
- No new runtime dependencies.
