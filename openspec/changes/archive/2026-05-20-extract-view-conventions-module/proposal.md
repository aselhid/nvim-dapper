## Why

`variables-view`'s spec elevated its conventions table to "SINGLE SOURCE OF
TRUTH" for tree glyphs, named-action shapes, empty-state names, loading
placeholders, and jump-to-source/retry contracts — the shared vocabulary
sibling views in Phase 1 are required to consume rather than re-derive.
Three sibling proposals (`add-stack-view`, `add-watches-view`,
`add-breakpoints-view`) now hard-depend on this surface and import it from
the path `nvim-dapper.views.variables.conventions`.

That path misrepresents ownership: the conventions are not a variables-view
concern, they are the shared view-author surface that happens to live under
`variables/` because variables-view shipped first. Locking three siblings —
and any future view — to that path encodes the historical accident into the
plugin's stable API. The longer it sits, the more painful the rename
becomes. Doing it now, as a single coordinated change before the three
siblings archive, is the cheapest moment.

Two latent issues are fixed in the same change because both touch the
variables-view spec and the three sibling deltas:

1. The variables-view "Subscribes to a minimal event set" requirement uses
   the event-kind name `terminated`. The canonical name is
   `session_terminated`. All three sibling proposals already flag this with
   in-line notes ("the spec previously used `terminated` in error"). Left
   alone, the bug survives the archive of the three siblings and remains a
   trap for any future view that mirrors variables-view's text.
2. `DapperVariables*` highlight groups are currently installed by
   variables-view at its first mount. Sibling views that mount without
   variables-view ever mounting would render against groups whose
   `hi default link` defaults do not exist. Hoisting the install
   responsibility into the new conventions module fixes this latent
   ordering hazard without renaming the user-visible group names.

## What Changes

- Introduce a new capability `view-conventions` whose module lives at
  `nvim-dapper.views.conventions`. The module publishes the six conventions
  (tree, expand/collapse actions, empty states, loading, jump-to-source,
  retry) as a frozen table and owns idempotent installation of the
  `DapperVariables*` `hi default link` defaults on first require.
- **BREAKING (additive) for `variables-view`:** remove the "Reusable
  view-author conventions surfaced explicitly" requirement from the
  variables-view spec (the conventions are no longer variables-view's
  responsibility) and add a "Reuses view-conventions module" requirement
  parallel to the sibling views, so variables-view becomes a peer consumer.
- **BREAKING (additive) for `variables-view`:** fix the
  `terminated` → `session_terminated` event-kind name in the "Subscribes to
  a minimal event set" requirement and the matching scenario.
- Update the three active sibling proposals
  (`add-stack-view`, `add-watches-view`, `add-breakpoints-view`) in-place
  to require `nvim-dapper.views.conventions` instead of
  `nvim-dapper.views.variables.conventions`. Their spec text, tasks, and
  proposals all reference the new path. The CI lint patterns that ban
  shadowing the conventions surface in each view directory are updated to
  reference the new module path.
- The `DapperVariables*` highlight group names are preserved. Renaming them
  would break user re-links in colorschemes and is out of scope. The names
  are documented in the new capability as the shared visual surface.

## Capabilities

### New Capabilities

- `view-conventions`: a tiny shared module owning (a) the six published
  view-author convention surfaces, (b) idempotent default-link installation
  for the `DapperVariables*` highlight family, and (c) a `_reset()` test
  hook. The module has no coupling to `dap`, the session manager, or any
  view's runtime state.

### Modified Capabilities

- `variables-view`: stops publishing the conventions table; becomes a peer
  consumer of `nvim-dapper.views.conventions`. Fixes the
  `terminated` → `session_terminated` event-kind name. No behavioural
  change for end users.

## Coordination with sibling proposals

The three active sibling proposals (`add-stack-view`,
`add-watches-view`, `add-breakpoints-view`) reference
`nvim-dapper.views.variables.conventions` today. In-place edits in this
change update those references to `nvim-dapper.views.conventions`. The
three sibling proposals remain otherwise unmodified by this change.

Landing order: this change MUST land before any of the three siblings is
archived, so that the path the siblings reference is the path that
actually exists in the applied specs.

## Impact

- New source tree: `lua/nvim-dapper/views/conventions/` (or a single
  `lua/nvim-dapper/views/conventions.lua`) hosting the module. The exact
  file layout is an implementation detail; the spec only constrains the
  `require` path.
- Migrates the existing `lua/nvim-dapper/views/variables/conventions.lua`
  (if present in the codebase) to the new location, leaving no shim. Phase
  1 is pre-1.0 — no third-party consumers exist outside the four panel
  views — so no compatibility shim is shipped.
- The `DapperVariables*` highlight family is unchanged in name and default
  links. Users with re-links in their colorschemes are unaffected.
- The `terminated` → `session_terminated` fix is purely textual in the
  variables-view spec; the implementation already uses the canonical name
  (per the existing `dap-session-manager` spec, the manager only ever
  dispatches `session_terminated`).
- CI lint patterns in each view directory are updated to reference the new
  module path. The "no local shadowing of conventions fields" lint is
  retargeted from the old path's field names to the new module's exported
  table.
- Out of scope (explicit): renaming the `DapperVariables*` highlight
  family; per-view convention overrides; runtime mutation of the
  conventions table; bundling H2 (empty-state wording in the spec) or any
  other High-tier review item.
