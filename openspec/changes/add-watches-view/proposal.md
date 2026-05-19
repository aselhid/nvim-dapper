## Why

The user needs a small, pinned set of expressions whose values
they want to track across every pause: `this.state.counter`,
`process.env.NODE_ENV`, the variable they just renamed. The
watches view is the surface for that. It is the fourth and last
Phase 1 view (`project.md` §7) and the second view (after
variables-view) that renders DAP variable trees — so it inherits
variables-view's child-fetch and expansion semantics verbatim,
and adds the per-watch evaluation-request layer on top.

Unlike variables-view, the watches view's data are user-owned: the
list of expressions persists across sessions and lives in the
view's own state (writeable via three side-effecting human
actions: `add-watch`, `remove-watch`, `edit-watch-expression`).
Unlike breakpoints-view, the watches' *values* require an
adapter round-trip per pause, so the view also re-evaluates on
`stopped` and `frame_changed`.

## What Changes

- Add a `watches` view module that registers with the main panel
  via `panel.register_view` (`id = "watches"`, `name = "Watches"`)
  and renders a user-curated list of expressions plus each
  expression's current value as a collapsible tree.
- Subscribe to the session manager under subscriber id
  `"watches-view"` for exactly four event kinds: `stopped`,
  `frame_changed`, `continued`, `session_terminated` (the
  canonical event-kind name exported by
  `lua/nvim-dapper/session/events.lua`). All other kinds are
  ignored. (This is the variables-view event set verbatim;
  `thread_changed` is implicitly handled because the focused
  frame changes when the focused thread does, and the manager
  dispatches `frame_changed` after `thread_changed`.)
- Require `nvim-dapper.views.variables.conventions` for the
  tree/expand/empty/loading/jump-to-source/retry conventions and
  the shared `DapperVariables*` highlight groups (including the
  type-aware value-rendering groups — watches render values
  exactly like variables). No new highlight family is introduced.
- Reuse the variables-view's child-fetch policy for expanding
  `variablesReference > 0` results: when a watch's `evaluate`
  response returns `variablesReference > 0`, the row becomes
  expandable and `expand` fetches the children via `variables`
  with `start = 0`, `count = page_size` — the same shape the
  variables-view uses, cross-referenced rather than re-derived.
- Register the six universal named actions plus three view-specific
  side-effecting actions on the watch list itself: `add-watch`,
  `remove-watch`, `edit-watch-expression` plus the variables-
  view-style `load-more` action for paged child fetches.
- Lazy / viewport-aware fetch: one `evaluate` per watch per
  `stopped` / `frame_changed`; child fetches deferred to
  `expand` per variables-view D4; paged child fetching identical
  to variables-view's "Paged fetching for large lists"
  requirement; single in-flight DAP request at a time.
- **Persistence:** the watch list is persisted across Neovim
  sessions via a small JSON file under `vim.fn.stdpath("data")
  /nvim-dapper/watches.json`. The file is read at first
  `setup({})` and rewritten atomically (via `vim.uv` write to a
  temp file plus rename) on every list mutation. Watch list is
  global (not per-session, not per-project) in v1; per-project
  persistence is a follow-up.

## Capabilities

### New Capabilities

- `watches-view`: the watches view as a registered consumer of
  the main panel — pinned-expression list with three side-
  effecting actions, per-watch `evaluate`-on-pause, full reuse
  of the variables-view child-fetch / paging / lazy-presentation
  contracts, JSON-file persistence of the watch list, and the
  standard subscriber-id / extmark-pool / event / CI-lint
  contracts.

### Modified Capabilities

(None.) The session manager exposes everything this view needs;
the variables-view conventions module exposes everything the
view's tree rendering needs. No cross-spec delta is required.

## Coordination with sibling proposals

This proposal ships alongside `add-stack-view` and
`add-breakpoints-view`. Of the three, this proposal has the
*smallest* cross-spec footprint: no `dap-session-manager`
delta. The other two each modify
`dap-session-manager` — `add-stack-view` adds
`focus_frame`/`observe_frames`; `add-breakpoints-view` adds
the `breakpoint` event kind and three breakpoint accessors.
Recommended landing order: `add-stack-view` → this proposal →
`add-breakpoints-view`. `docs/contributing.md` reservations
from all three should follow a single "one subsection per
view in panel registration order" structure to avoid trivial
merge conflicts.

## Impact

- New source tree: `lua/nvim-dapper/views/watches/` and tests
  under `tests/views/watches/`.
- Reserves session-manager subscriber id `"watches-view"` and
  extmark-pool concern name `"watches-view"` (one namespace
  request, `project.md` §3.5).
- Reserves filetype `dapper-watches`.
- Reserves on-disk file `<stdpath('data')>/nvim-dapper/watches.json`
  for the persisted watch list. The directory is created
  on first write.
- No modifications to existing specs. Re-uses the variables-view
  conventions module and the existing
  `dap.session():request(...)` view allowance from the session-
  manager isolation lint (narrowed in `add-variables-view`).
- Out of scope (explicit): per-project / per-workspace watch
  lists, watch-list import/export commands, history of past
  values, inline-virtual-text watch displays
  (`add-inline-virtual-text-values`), keybind wiring
  (`add-debugger-keybinds`), setVariable from inside watch
  expansions (variables-view explicitly defers writes too).
