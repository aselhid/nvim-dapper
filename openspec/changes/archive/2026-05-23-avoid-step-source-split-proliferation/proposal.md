## Why

When users step through deep call stacks with Dapper panels focused,
`nvim-dap`'s native `"useopen,split"` stopped-frame targeting opens a new split
for every stopped source file that is not already visible. This quickly
fragments the layout even though an existing editing window could display the
new stopped file without replacing any Dapper panel buffer.

## What Changes

- Change Dapper-managed stopped-frame source targeting to install a Dapper
  `switchbuf` function instead of the native `"useopen,split"` string policy.
- Reuse the last eligible source/editing window for stopped-frame jumps even
  when the stopped source file is not currently open in any window.
- Keep Dapper panel/view windows ineligible as stopped-frame targets.
- Open a new split only when no eligible source/editing window exists in the
  current tabpage.
- Preserve the default `setup({})` behavior that leaves user-provided
  `nvim-dap` `switchbuf` values intact unless Dapper-managed targeting is
  explicitly enabled.

## Capabilities

### New Capabilities

- None.

### Modified Capabilities

- `dap-stopped-source-targeting`: Managed stopped-frame jumps must prefer an
  existing eligible editing window before opening a split, including when the
  stopped source buffer was not previously visible.

## Impact

- Affected implementation is expected around
  `lua/nvim-dapper/stopped_source_targeting.lua` and the shared source
  navigation helper already used by view `jump-to-source` actions.
- Tests should cover stepping from a panel into multiple unopened files while a
  source window exists, confirming no additional splits are created.
- Documentation and the archived/live spec language should stop describing the
  managed behavior as native `"useopen,split"`.
- No new dependencies or user-facing configuration options are expected.
