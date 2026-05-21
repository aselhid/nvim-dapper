## Why

When paused at a breakpoint, developers must context-switch to the Variables panel to
inspect the current values of local variables. Showing values as inline virtual text
directly in the source buffer eliminates that context switch and mirrors the experience
offered by VS Code and IntelliJ debuggers.

## What Changes

- **New module** `nvim-dapper.views.inline_values` that subscribes to the session
  manager, fetches scopes/variables for the focused frame on `stopped`, and renders
  value annotations as `virt_text` extmarks in the active source buffer.
- Annotations are cleared on `continued`, `terminated`, and `disconnected` events and
  re-populated on the next `stopped` event.
- The module registers one extmark namespace via the central pool under concern name
  `"inline-values"`.
- A single user-facing configuration option `enabled` (default `true`) lets users opt
  out without removing the `setup` call.

## Capabilities

### New Capabilities

- `inline-values`: Renders the values of in-scope variables as inline virtual text
  extmarks in source buffers while the debugger is paused.

### Modified Capabilities

<!-- No existing spec-level requirements change. -->

## Impact

- New file: `lua/nvim-dapper/views/inline_values/init.lua`
- New test files: `tests/views/inline_values/`
- Reads `extmark_pool` and `session.manager` (same pattern as panel views)
- No changes to the panel, existing views, or conventions module
- No breaking changes
