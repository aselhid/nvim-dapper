## Why

Today the main panel is a single-window switcher: only one view (Variables,
Stack, Watches, Breakpoints, Console) is visible at a time, so debugging
involves "whack-a-mole" cycling — checking a value while the stack is hidden,
or evaluating in the console without seeing variables update. project.md §5
explicitly allows multi-pane *via config*, and we now have enough stable
views (and a merged `console`) to make a deliberate two-pane layout pay off
without becoming the default.

This change adds a config-opt-in two-pane layout for the main panel: a
left pane that hosts the structural views (Stack, Variables, Watches,
Breakpoints) as peers, and a right pane permanently dedicated to the
existing `console` view. Variables update on the left while you evaluate on
the right, with source above and any chat surface untouched.

## What Changes

- Add an opt-in `layout = "split"` configuration to the main panel's
  placement, in addition to the existing single-window placements
  (`"bottom"`, `"right"`, `"float"`). The default placement remains
  single-window — multi-pane is never the default (project.md §5).
- When `layout = "split"` is active, the main panel SHALL own **two**
  windows arranged as a horizontal 50/50 split inside the chosen placement
  region. Each window is a **pane** with its own active view and its own
  set of registered views.
- Introduce pane-scoped view registration: every registered view declares
  which pane it belongs to (`"left"` or `"right"`). View ids remain
  globally unique. The existing single-window layout treats all registered
  views as one switcher (no behavior change for default users).
- Left pane hosts the four structural views — `stack`, `variables`,
  `watches`, `breakpoints` — as peers, switchable via tabs/accordion
  affordance using the existing view-switcher mechanics, scoped to that
  pane.
- Right pane hosts exactly the existing `console` view (already merges
  REPL + Output per the recent change). No new view is introduced for the
  right pane.
- Cycle and `show_view` commands SHALL operate per pane: `cycle_view` acts
  on the focused pane's view list; `show_view(id)` focuses the pane that
  owns `id` and switches that pane to it.
- `panel.current_view()` SHALL return the active view of the focused
  pane; a new accessor SHALL report each pane's active view independently
  for statusline and tests.
- Closing either pane window SHALL close the panel (both panes) as a unit;
  reopening SHALL restore the split layout with each pane's last-active
  view.

## Capabilities

### New Capabilities

(none — this change extends existing capabilities only)

### Modified Capabilities

- `main-panel`: placement gains an opt-in split layout, view registration
  becomes pane-aware, switching/cycling/accessors become pane-scoped, and
  the single-window window lifecycle extends to a two-window lifecycle
  bound as one unit.

## Impact

- Code: `lua/nvim-dapper/panel/main.lua` (placement, window lifecycle,
  view registry, switcher, accessors, session re-dispatch into both
  panes), the four left-pane view modules (declare pane membership at
  registration), `console` view (declare pane membership), keybind module
  if it currently assumes a single active view.
- APIs: `panel.register_view` gains an optional `pane` field;
  `panel.show_view` / `panel.cycle_view` gain pane-aware semantics; new
  read-only accessor for per-pane active view. Default-layout consumers
  see no signature break.
- Config: new `layout` option on panel setup, defaulting to the current
  single-window behavior.
- Tests: new pane-scoped scenarios for registration, switching, focus,
  session re-dispatch, and close-as-unit; existing single-window tests
  remain valid because default behavior is unchanged.
- Out of scope: any change to inline values, investigation surface, or
  source annotations (§5 primitives 2–4 are untouched); no new UI
  primitive is introduced — this is a configuration of primitive #1.
