## 1. Config Validation

- [x] 1.1 Add `panel.splits` validation and normalization for `view` and `views`
- [x] 1.2 Reject duplicate configured view ids, empty view lists, non-string ids, and unknown split keys
- [x] 1.3 Reject legacy `layout` and `panes` options with migration-oriented errors
- [x] 1.4 Validate split `size` values: positive integer cells or positive percent strings only
- [x] 1.5 Add tests for default omitted `splits`, valid split configs, invalid split configs, and deferred view id resolution

## 2. Indexed Split State

- [x] 2.1 Replace left/right panel state with indexed split tables for windows, active views, last-active views, and split view order
- [x] 2.2 Remove `pane` validation and ownership from `panel.register_view`
- [x] 2.3 Add indexed accessors `split_view(index)` and `split_win(index)`
- [x] 2.4 Update `list_views(index?)`, `current_view()`, `get_win()`, and `is_open()` for indexed splits
- [x] 2.5 Add accessor tests for default single split and configured multi-split layouts

## 3. Split Window Layout

- [x] 3.1 Replace the fixed two-pane split helper with N-split flat layout creation
- [x] 3.2 Resolve orientation from placement: left-to-right for `bottom` and `float`, top-to-bottom for `right`
- [x] 3.3 Resolve fixed cell, percent, and omitted split sizes after the outer panel window exists
- [x] 3.4 Ensure failed size resolution closes any created panel windows and leaves the panel closed
- [x] 3.5 Apply common window-local options to every split window
- [x] 3.6 Add tests for left-to-right layout, top-to-bottom layout, integer sizes, percent sizes, omitted sizes, and oversized errors

## 4. Switching, Winbar, And Lifecycle

- [x] 4.1 Update `open`, `close`, and `WinClosed` handling to operate on all indexed split windows as one panel unit
- [x] 4.2 Update `show_view(id)` to find the split containing the view id and focus only that split
- [x] 4.3 Update `cycle_view(direction)` to cycle within the focused split and no-op outside panel splits
- [x] 4.4 Track last-active view per split and restore it on reopen and auto-open
- [x] 4.5 Update winbar rendering and click handling to be split-scoped and unambiguous across split windows
- [x] 4.6 Update lifecycle context to expose `ctx.split_id` and the active split window in `ctx.win`
- [x] 4.7 Add tests for split-scoped switching, close-as-unit, last-active restore, auto-open, winbar scope, and lifecycle context

## 5. View Modules And Docs

- [x] 5.1 Remove `pane = "left"` / `pane = "right"` from all bundled view registrations
- [x] 5.2 Update panel tests that currently use `pane_view` and `pane_win` to use indexed split accessors
- [x] 5.3 Update `docs/main-panel.md` to document `panel.splits`, size grammar, orientation, defaults, and indexed accessors
- [x] 5.4 Update any contributing or keymap docs that mention left/right panes or `layout = "split"`

## 6. Verification

- [x] 6.1 Run panel test suite under `tests/panel/main/`
- [x] 6.2 Run affected view tests for registration/setup behavior
- [x] 6.3 Run project lint/static checks
- [x] 6.4 Run `openspec validate configure-main-panel-splits --strict`
