## Why

Go-to-definition / jump-to-source actions can currently target the next
non-panel buffer, which may be the console view instead of the user's source
editing buffer. This breaks the expected debugging workflow because source
navigation should return to editable code, not another Dapper panel buffer.

## What Changes

- Tighten source-navigation target selection so go-to-definition /
  jump-to-source actions prefer the previously focused editing source window.
- Exclude Dapper-owned panel/view windows, including the console buffer, from
  fallback target selection.
- Preserve existing behavior of opening/loading the referenced source path and
  placing the cursor at the reported line/column.

## Capabilities

### New Capabilities

- `source-navigation-targeting`: Shared behavior for Dapper actions that open a
  source location from a view.

### Modified Capabilities

- `stack-view`: `jump-to-source` target selection must use an editing source
  window and must not target the console buffer.
- `variables-view`: `jump-to-source` target selection must use an editing source
  window and must not target the console buffer.
- `watches-view`: `jump-to-source` target selection must use an editing source
  window and must not target the console buffer.
- `breakpoints-view`: `jump-to-source` target selection must use an editing
  source window and must not target the console buffer.

## Impact

- Affected implementation is expected around view-level source navigation in
  `lua/nvim-dapper/views/{stack,variables,watches,breakpoints}/init.lua`.
- Tests should cover a layout with both an editing source window and a console
  view/window, ensuring navigation targets the editing source window.
- No public API or dependency changes are expected.
