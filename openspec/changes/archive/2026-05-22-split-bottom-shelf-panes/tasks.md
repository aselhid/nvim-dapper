## 1. Config & validation

- [x] 1.1 Add `layout` option (`"single"` default, `"split"`) to `panel.setup` schema in `lua/nvim-dapper/panel/main/init.lua`; reject unknown values with a clear error
- [x] 1.2 Validate `panes` config under the new rules: nil OR one entry (any layout) OR two entries (only with `layout = "split"`); reject mismatches with clear errors at `setup` time
- [x] 1.3 Write tests for layout/panes validation (single, split, malformed combinations)

## 2. Pane-aware view registration

- [x] 2.1 Extend `panel.register_view(spec)` to accept optional `pane = "left" | "right"`; record it on the registration entry
- [x] 2.2 Maintain per-pane insertion-order lists alongside the existing global order in the registry
- [x] 2.3 Reject `register_view` without `pane` when `layout = "split"` is active; raise on invalid `pane` values at any layout
- [x] 2.4 Write tests for registration with/without `pane`, mismatch errors, and per-pane ordering

## 3. Split-layout placement layer

- [x] 3.1 In `lua/nvim-dapper/panel/main/placement.lua`, keep existing adapters as the outer-window builders; do not add a fourth placement
- [x] 3.2 Add a `split_layout` helper in `panel/main/` that, given the outer window, runs `:vsplit`, attaches the right pane's buffer in one step, and balances to 50/50
- [x] 3.3 Apply `apply_common_options` (signcolumn/number/cursorline) to both pane windows; preserve `winfixheight`/`winfixwidth` semantics on the outer window
- [x] 3.4 Write tests asserting no one-frame buffer flash in either pane and 50/50 widths (±1 column)

## 4. Panel state refactor (single → wins map)

- [x] 4.1 Replace `panel.win` storage with `panel.wins = { left = ..., right = ... }`; gate split fields by `layout`
- [x] 4.2 Update `panel.get_win()` to return the focused-pane window in split mode (or `wins.left` as fallback), keeping single-mode behavior identical
- [x] 4.3 Add `panel.pane_win(pane)` accessor (returns window handle or nil)
- [x] 4.4 Add `panel.pane_view(pane)` accessor (returns active view id of named pane or nil)
- [x] 4.5 Extend `panel.current_view()` to return the focused pane's active view in split mode, with deterministic left-pane fallback when focus is outside both panes
- [x] 4.6 Extend `panel.list_views(pane?)` with optional pane argument; raise on unknown pane name
- [x] 4.7 Track per-pane `last_active_id` independently across panel close/reopen within a Neovim session
- [x] 4.8 Write tests for all accessors in both layouts (closed, single open, split open, focus inside/outside panes)

## 5. Open / close lifecycle (split-aware)

- [x] 5.1 In split mode, `panel.open()` MUST raise with a clear pane-named error if either pane has zero registered views
- [x] 5.2 Resolve initial views per pane: configured `panes` entry → per-pane `last_active_id` → first id in that pane's insertion order; emit a single warn-level `vim.notify` per unresolved id
- [x] 5.3 Raise at `open` time when a configured `panes` id's declared `pane` mismatches the entry's index
- [x] 5.4 Open sequence: mount left view → outer placement creates window with left buffer attached → split_layout creates right window with right buffer attached → on_focus on the configured-initial-focus pane (default: left)
- [x] 5.5 Update `panel.close()` to close every owned pane window and clear both `wins` entries; preserve buffers (`bufhidden = "hide"`) and skip `on_unmount`
- [x] 5.6 Extend the existing `WinClosed` autocmd (under the panel's `{ clear = true }` augroup) so closing either pane window closes the other in the same tick and invokes `on_blur` on both panes' active views
- [x] 5.7 Write tests for open/close-as-unit, half-close detection, and reopen-restores-both

## 6. Pane-scoped view switching

- [x] 6.1 Update `panel.show_view(id)` to look up the owning pane in split mode, focus that pane's window, then run the existing blur → (maybe mount) → attach → focus sequence on that pane only
- [x] 6.2 In split mode, opening a closed panel via `show_view` MUST open both panes (current pane to requested id, other pane to its last-active or first-registered view)
- [x] 6.3 Update `panel.cycle_view(direction)` to operate only on the focused pane's view list in split mode; no-op when focus is outside both panes
- [x] 6.4 Preserve all existing single-layout switching behavior bit-for-bit
- [x] 6.5 Write tests for cross-pane `show_view`, focused-pane cycling, no-op cycle from outside panes, and wrap-around per pane

## 7. Session-event re-dispatch

- [x] 7.1 Update the panel's session handler so every mounted view across both panes receives `on_session_event` in global registration order
- [x] 7.2 Verify the subscription remains idempotent across `setup()` calls (existing unsubscribe-then-subscribe + `{ clear = true }` augroup pattern is preserved)
- [x] 7.3 Write tests covering split-mode dispatch ordering and unmounted-view exclusion across both panes

## 8. View modules declare pane membership

- [x] 8.1 Update `lua/nvim-dapper/views/stack/...` `register_view` call to include `pane = "left"`
- [x] 8.2 Update `lua/nvim-dapper/views/variables/...` to include `pane = "left"`
- [x] 8.3 Update `lua/nvim-dapper/views/watches/...` to include `pane = "left"`
- [x] 8.4 Update `lua/nvim-dapper/views/breakpoints/...` to include `pane = "left"`
- [x] 8.5 Update `lua/nvim-dapper/views/console/...` to include `pane = "right"`
- [x] 8.6 Verify single-layout users still get all five views in one switcher (per-view tests unchanged)

## 9. Winbar switcher (per-pane)

- [x] 9.1 Render the winbar switcher independently per pane in split mode, showing only that pane's view list and highlighting that pane's active view
- [x] 9.2 Preserve single-layout winbar behavior unchanged
- [x] 9.3 Write tests / snapshot the winbar text for left-only, right-only, and split layouts

## 10. Documentation & integration check

- [x] 10.1 Update `docs/contributing.md` (or equivalent) to document the new `layout` and `pane` registration field, including the split-mode `pane` requirement
- [x] 10.2 Run the full test suite (plenary or busted, per project) and confirm all single-layout tests still pass
- [x] 10.3 Verify project.md §5 compliance (no fifth UI primitive introduced; multi-pane is configuration of primitive #1) in the change's archive notes
