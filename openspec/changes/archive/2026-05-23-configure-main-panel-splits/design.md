## Context

The main panel currently owns either one window in the default mode or two
hard-coded left/right windows in `layout = "split"`. Bundled views declare
their pane ownership through `pane = "left" | "right"` at registration time,
and `panes = ...` only seeds each pane's initial view. This model was useful
as a prototype, but the project is unreleased, so a breaking cleanup is
acceptable before users depend on the API.

The replacement model is one indexed flat split system. `panel.splits`
defines zero or more sibling split groups; each split owns a list of view ids,
an active view, a last-active view, a window, and a winbar switcher. Omitting
`panel.splits` keeps the conservative default: one split containing all
registered views.

## Goals / Non-Goals

**Goals:**

- Provide one declarative layout grammar for the main panel.
- Support one or more flat sibling splits.
- Let each split contain either one view or a scoped list of switchable views.
- Make absolute sizing and percentage sizing visually distinct in config.
- Remove the unreleased left/right pane API instead of preserving it.
- Keep view modules independent of layout assignment.

**Non-Goals:**

- Nested layouts.
- Per-view window creation.
- New debugger views.
- Persisting layout state across Neovim restarts.
- Changing session-event dispatch, DAP fetching policy, or view rendering
  contracts beyond the split ownership model.

## Decisions

### `panel.splits` owns layout assignment

`panel.splits` is the only user-facing multi-split layout option. Each entry
declares exactly one of `view = "id"` or `views = { "id", ... }`; `view` is
normalized to a one-entry `views` list. The panel validates duplicate view ids
across configured splits because a registered view has one scratch buffer and
one lifecycle context.

Alternative considered: keep `layout = "split"` and add sizing knobs. That
would preserve a transitional API and keep special cases for left/right
ownership. Since the project is not released, removing it gives a simpler
contract.

### Omitted `splits` means one split with all views

No config should be required for the normal single-panel workflow. Internally,
the panel can model this as a default split whose view list is filled from
global registration order at open/switch time. This preserves today's
ergonomics while letting the runtime use one code path.

Alternative considered: require users to list all views explicitly. That is
too much config for the default case and makes bundled view additions
needlessly disruptive.

### Indexed split state replaces left/right state

All pane state becomes indexed by split number: `wins[1..N]`,
`active[1..N]`, `last_active[1..N]`, and `order_by_split[1..N]`. Public
read-only accessors use numeric split indexes:
`panel.split_view(index)`, `panel.split_win(index)`, and
`panel.list_views(index)`. `panel.current_view()` and `panel.get_win()` keep
their focused-window semantics.

Alternative considered: keep left/right aliases over indexes 1 and 2. That
would preserve an API the project does not need to support yet and would make
three or more splits harder to reason about.

### Numbers are cells; percentages are strings

`size = 20` means an absolute integer cell count in the split orientation.
`size = "45%"` means a percentage of the available split dimension. Numeric
ratios such as `0.45` are invalid. Omitted sizes divide the remaining cells
after fixed and percentage sizes resolve.

Alternative considered: accept numeric ratios. That makes `0.45` and `45`
easy to confuse. Explicit percent strings make proportional sizing obvious.

### Orientation follows placement shape

Wide placements (`"bottom"` and `"float"`) split left-to-right. Tall
placements (`"right"` and any future `"left"`) split top-to-bottom. The split
layout helper should resolve orientation from placement rather than requiring
users to specify it separately in the first version.

Alternative considered: add an explicit `orientation` config. That is useful
later, but it expands the first version and introduces invalid combinations
that are not yet needed.

## Risks / Trade-offs

- Configured percentages plus fixed cell sizes can exceed available space ->
  validate at open after the panel window exists and raise a clear error
  before creating child split windows.
- Very small editor dimensions can leave no room for omitted-size splits ->
  require each split to receive at least one cell, or raise clearly.
- Removing `pane` from bundled view registration touches every view setup ->
  keep the edit mechanical and verify with existing per-view registration
  tests.
- Session-event dispatch still uses global registration order, not visual
  split order -> document this explicitly because dispatch order is a
  lifecycle contract, not a layout affordance.
- Neovim split commands can briefly focus intermediate windows -> mount target
  buffers before window attachment and reapply common options to every split
  window before returning from `open`.

## Migration Plan

1. Add tests for the new `panel.splits` grammar, including invalid legacy
   `layout`, `panes`, and `pane` usage.
2. Replace left/right internal state with indexed split state.
3. Remove `pane` from bundled view registrations.
4. Replace two-window split helper behavior with N-window flat splitting and
   size resolution.
5. Update docs and specs to describe indexed split accessors.
6. Run panel tests, view registration tests, lint, and OpenSpec validation.

Rollback is straightforward before release: revert this change and restore the
archived two-pane implementation. No persisted user data migration is needed.

## Open Questions

(none)
