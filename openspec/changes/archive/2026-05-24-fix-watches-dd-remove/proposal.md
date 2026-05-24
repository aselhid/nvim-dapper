## Why

The watches view default keymap binds `dd` to `remove-watch`, but the keymap-driven dispatch path does not provide an explicit watch index. In practice, `dd` can no-op even when the cursor is on a top-level watch row.

## What Changes

- Make `remove-watch` support cursor-derived watch selection when no explicit `ctx.index` is provided.
- Keep `remove-watch` inert on expanded child variable rows, empty-state rows, and any row that is not a top-level watch.
- Preserve the existing explicit-index dispatch path for tests and programmatic callers.
- Add regression coverage for keymap-style removal from the cursor row and no-op behavior on child rows.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `watches-view`: Clarify that `remove-watch` removes the top-level watch under the cursor when invoked through the view keymap dispatch path, and no-ops on non-watch rows.

## Impact

- Affected code: `lua/nvim-dapper/views/watches/init.lua`, and possibly watch tree-node metadata if needed.
- Affected tests: `tests/views/watches/cursor_dispatch_spec.lua` and/or `tests/views/watches/mutations_spec.lua`.
- No public API, persistence schema, DAP protocol, or dependency changes.
