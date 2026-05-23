## Why

Configurable main-panel splits introduced multiple owned panel windows, but
some focus-sensitive behavior still treats only one window as the panel or
depends on a winbar click to finish activation. As a result, `H` / `L`
cycling can fail in an already-focused panel buffer until the winbar is
clicked, and normal window navigation such as `<C-k>` can create another main
panel instead of moving to the upper editor window.

## What Changes

- Make every open panel split recognizable as a panel-owned window.
- Make panel open initialize active split state so keyboard cycling works
  immediately in focused panel buffers, without requiring a winbar click.
- Preserve split-local cycling: `H` / `L` cycle only the currently focused
  panel split and remain a no-op outside panel windows.
- Ensure source/window navigation helpers exclude every panel split when
  choosing source targets.
- Ensure user window navigation from any panel split can leave the panel
  normally and never opens a duplicate main panel.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `main-panel`: clarify split-owned window recognition, initial activation,
  and split-local cycling after panel open.
- `source-navigation-targeting`: require source-window selection to treat all
  main-panel split windows as ineligible panel windows.

## Impact

- Affected modules:
  - `lua/nvim-dapper/panel/main/init.lua`
  - `lua/nvim-dapper/views/source_navigation.lua`
  - view modules that depend on source-window targeting through focus hooks
- Affected tests:
  - `tests/panel/main/*`
  - source-navigation and jump-to-source tests for variables, stack, watches,
    and breakpoints where needed
- API impact: may add a read-only panel helper such as `panel.is_panel_win(win)`;
  no breaking user-facing configuration changes.
