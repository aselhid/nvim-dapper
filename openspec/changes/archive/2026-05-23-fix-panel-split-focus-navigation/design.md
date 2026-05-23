## Context

The indexed split panel now owns multiple Neovim windows at once. View
switching already tracks `wins[index]`, `active[index]`, and split-local
winbars, but several focus-sensitive paths still behave as if there is only
one panel window or as if a winbar click is the canonical activation path.

Two symptoms follow from that mismatch. First, `H` / `L` cycling can fail in
an apparently focused panel buffer until the user clicks a winbar item, because
the click path re-enters `show_view()` and refreshes the active split. Second,
window navigation from a panel split can be misclassified as outside the panel,
allowing a command path to open another main panel instead of moving to an
adjacent source window.

## Goals / Non-Goals

**Goals:**

- Make every currently open split window identifiable as main-panel owned.
- Make a newly opened panel immediately behave like its active views were
  activated through the same state path as a winbar switch.
- Keep view cycling split-local and focus-driven.
- Let source/window targeting reject every Dapper panel split, not only one
  fallback panel window.
- Prevent normal window navigation such as `<C-k>` from opening a duplicate
  main panel when invoked from any panel split.

**Non-Goals:**

- Adding global `H` / `L` cycling from source buffers.
- Changing user-facing split configuration.
- Supporting nested panel layouts.
- Replacing user window-navigation plugins or defining default `<C-h/j/k/l>`
  mappings.

## Decisions

### Add explicit panel-owned window recognition

The panel should expose a small read-only helper such as
`panel.is_panel_win(win)`. It returns true when `win` is valid and matches any
open entry in the panel's `wins` table. Consumers that need to distinguish
source windows from panel windows should use this helper instead of comparing
against `panel.get_win()`.

Alternative considered: make all consumers compare Dapper filetypes. Filetype
checks are useful as a fallback, but they do not express ownership and can miss
future panel buffers or third-party Dapper views. The panel already owns the
authoritative window list.

### Keep `focused_split()` as the routing source for cycling

`cycle_view(direction)` should continue to cycle only the split that currently
has focus. If focus is outside the panel, it remains a no-op. The bug is not
that outside-panel cycling is unavailable; the bug is that an inside-panel
buffer can fail to be recognized or fully activated until a winbar click.

Alternative considered: fall back to split 1 when focus is outside the panel.
That would make source-buffer `H` / `L` mutate the panel unexpectedly and would
contradict the split-local design.

### Make initial open activation equivalent to switch activation

After `open()` creates split windows, each active split must have complete
active state before the user can press keys: `wins[index]` valid,
`active[index]` set, `ctx.win` and `ctx.split_id` populated, winbars updated,
and view `on_focus` callbacks run with the final split window. The active
buffer in a split should not require a winbar click to make cycling or
navigation behave correctly.

Alternative considered: call `show_view()` for each initial split. That risks
re-focusing windows repeatedly and re-entering open logic while the panel is
partially constructed. A focused internal helper that shares the switch
activation steps without open/closed branching is safer.

### Source navigation should ask the panel about panel windows

`views/source_navigation.lua` should reject a candidate when the main panel
reports it as panel-owned, in addition to the existing Dapper filetype
fallback. The helper should remain tolerant of require failures and invalid
windows so it can be used in tests and during partial setup.

Alternative considered: pass every split window through each view's focus
context. That spreads panel ownership knowledge into individual views and makes
future multi-split changes harder to keep consistent.

## Risks / Trade-offs

- Public helper surface grows slightly -> keep the helper read-only and
  documented as an accessor, matching existing `split_win` / `split_view`.
- Initial activation refactor could double-fire `on_focus` -> add tests that
  opening a multi-split panel focuses each initial active view exactly once.
- Source navigation may reject more windows than before -> keep the Dapper
  filetype fallback and only add rejection for windows the panel explicitly
  owns.
- Window-navigation plugin behavior depends on user config -> test the plugin
  contract indirectly: from any panel split, panel-owned-window detection is
  true and no panel API call opens another panel when the panel is already
  open.

## Migration Plan

1. Add failing panel tests for `is_panel_win`, immediate post-open cycling from
   each split, and no duplicate panel open from panel-window navigation paths.
2. Add failing source-navigation tests that reject every split window in a
   multi-split panel.
3. Implement the panel-owned-window helper and shared activation path.
4. Update source-navigation targeting to use the helper.
5. Run the touched panel, source-navigation, and view jump tests plus lint.

Rollback is a normal code revert. There is no persisted state or user config
migration.

## Open Questions

(none)
