## Why

Removing a source breakpoint from the breakpoints view with `dd` currently
excludes it from the immediate `setBreakpoints` request but leaves the
canonical `nvim-dap` breakpoint entry and source-buffer sign in place. A later
Dapper sync from `require("dap.breakpoints").get()` can therefore make the
removed breakpoint reappear when another breakpoint is added or the view is
re-rendered from the canonical store.

## What Changes

- Update the breakpoints view `remove` action for source-breakpoint rows so it
  also removes the matching breakpoint from `nvim-dap`'s local breakpoint
  store/signs.
- Keep the existing serialized `setBreakpoints` request behavior so the active
  debug adapter receives the replacement source-breakpoint list with the row
  excluded.
- Add regression coverage showing a removed source breakpoint does not return
  after a later `session.sync_breakpoints()` / `dap.breakpoints.get()` re-seed.
- Preserve existing behavior for function breakpoints and exception filters;
  this bug concerns source breakpoints because they are re-seeded from
  `dap.breakpoints`.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `breakpoints-view`: the `remove` action for source breakpoints must delete
  the matching breakpoint from both the active adapter breakpoint set and
  `nvim-dap`'s canonical local breakpoint store/signs so future syncs cannot
  resurrect it.

## Impact

- Affected code:
  - `lua/nvim-dapper/views/breakpoints/init.lua`
  - `tests/views/breakpoints/mutations_spec.lua`
  - possibly `tests/session/mock_adapter.lua` or `tests/helpers/dap_stub.lua`
    if test helpers need to model mutable `dap.breakpoints` state.
- No public API or user configuration changes.
- No new runtime dependencies.
