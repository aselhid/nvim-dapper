## 1. Panel Focus Contract

- [x] 1.1 Add panel tests for identifying every open split window as panel-owned and rejecting source/closed windows.
- [x] 1.2 Add panel tests that `cycle_view("next")` works immediately from a focused split after `panel.open()` without a winbar click.
- [x] 1.3 Add panel tests that user window-navigation from any panel split does not create an additional main-panel region.
- [x] 1.4 Add panel regression coverage that closing a non-panel window does not clear main-panel split ownership.

## 2. Source Navigation Contract

- [x] 2.1 Add source-navigation tests that reject every split window in a multi-split panel during fallback target selection.
- [x] 2.2 Add source-navigation tests that reject a stored candidate panel split even when it is not the current `panel.get_win()` fallback window.

## 3. Implementation

- [x] 3.1 Add a read-only panel-owned-window helper, such as `panel.is_panel_win(win)`, backed by the indexed split window table.
- [x] 3.2 Refactor initial panel open activation so active split buffers, contexts, winbars, and focus callbacks are complete before user input.
- [x] 3.3 Update `views/source_navigation.lua` to reject windows reported as main-panel owned while preserving Dapper filetype rejection.
- [x] 3.4 Keep `cycle_view(direction)` split-local and no-op outside panel splits.

## 4. Verification

- [x] 4.1 Run the panel main tests.
- [x] 4.2 Run source-navigation and affected jump-to-source tests.
- [x] 4.3 Run Lua lint/static checks.
- [x] 4.4 Run OpenSpec validation/status for this change.
