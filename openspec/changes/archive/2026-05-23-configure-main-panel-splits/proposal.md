## Why

The main panel currently has two layout models: a default single-window
switcher and an unreleased left/right split mode. Before release, replace
that transitional left/right model with one configurable flat split model so
users can keep multiple debugger views visible without learning separate pane
APIs.

## What Changes

- Add `panel.splits` to `require("nvim-dapper").setup({ panel = ... })`.
  It defines a flat list of sibling panel splits.
- Each split SHALL declare either `view = "id"` or
  `views = { "id", ... }`; `view` is shorthand for a one-entry `views`
  list.
- Each split SHALL own its active view, last-active view, scoped winbar, and
  scoped `cycle_view` behavior.
- Split sizing SHALL support integer cell counts and explicit percentage
  strings such as `"45%"`. Numeric ratios such as `0.45` are invalid.
- Orientation SHALL follow panel shape: wide placements (`"bottom"` and
  `"float"`) split left-to-right; tall placements (`"right"` and any future
  `"left"`) split top-to-bottom.
- Omitting `panel.splits` SHALL remain the default setup behavior: one panel
  split with all registered views available.
- **BREAKING**: remove the current `layout = "single" | "split"` panel
  option.
- **BREAKING**: remove the current `panes = ...` initial-view option.
- **BREAKING**: remove view registration ownership by
  `pane = "left" | "right"`.
- **BREAKING**: replace public left/right pane accessors with indexed split
  accessors.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `main-panel`: panel layout configuration, view assignment, split sizing,
  switching, accessors, and close/open lifecycle move from left/right panes
  to indexed flat splits.

## Impact

- Code: `lua/nvim-dapper/panel/main/init.lua`,
  `lua/nvim-dapper/panel/main/split_layout.lua`, bundled view registration
  calls under `lua/nvim-dapper/views/**/init.lua`, tests under
  `tests/panel/main/`, and docs in `docs/main-panel.md`.
- APIs: `panel.setup`, `panel.register_view`, `panel.list_views`,
  `panel.current_view`, `panel.get_win`, split-specific accessors, and view
  cycling semantics.
- Tests: replace left/right split tests with indexed split tests covering
  config validation, sizing, orientation, switching, lifecycle, winbar, and
  default single-split behavior.
- Out of scope: nested layouts, new debugger views, source annotations,
  inline values, and investigation/chat surfaces.
