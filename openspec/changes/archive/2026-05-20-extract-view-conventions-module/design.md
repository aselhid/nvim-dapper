## Context

`variables-view`'s "Reusable view-author conventions surfaced explicitly"
requirement currently doubles as the spec for a load-bearing shared
module. The three Phase 1 sibling views consume it; future views will too.
Three forces converge:

1. **Ownership.** The conventions are not variables-specific; their
   continued residence under `views/variables/` is historical. Sibling
   proposals encode the wrong owner into their stable `require` paths.
2. **Highlight-group install ordering.** `DapperVariables*` defaults are
   installed at variables-view's first mount. A user who mounts only the
   stack view (or only watches, or only breakpoints) never triggers the
   install, so the groups render against whatever the colorscheme set
   without the documented defaults. Latent but real.
3. **Spec drift.** The variables-view "Subscribes to a minimal event set"
   requirement uses `terminated` where the canonical name is
   `session_terminated`. Three siblings flag this inline rather than fix
   it. The bug will outlive its discovery if not addressed before the
   siblings archive.

The right moment to extract the conventions module is now: before any of
the three siblings archive and lock in the old path.

## Goals / Non-Goals

**Goals:**

- A `view-conventions` capability whose module path
  (`nvim-dapper.views.conventions`) reflects ownership of the shared
  view-author surface rather than the order in which views shipped.
- Idempotent default-link installation for `DapperVariables*` groups,
  triggered on first `require` of the conventions module, so the install
  no longer depends on which view mounts first.
- A peer relationship between `variables-view` and the conventions module:
  variables-view consumes the module the same way stack/watches/breakpoints
  do, with no privileged status.
- A corrected variables-view event-kind name (`session_terminated`) so the
  three sibling proposals can drop their "previously used `terminated` in
  error" notes after this change archives.
- A coordination story for the three active sibling proposals: their
  in-place `require`-path updates land alongside this change but do not
  affect their own spec deltas.

**Non-Goals:**

- Renaming the `DapperVariables*` highlight family. Names are user-visible
  re-link targets; renaming is a separate cost-benefit conversation.
- Moving the empty-state *wording* into the conventions module (review
  H2). The wording continues to live in `docs/contributing.md` for now.
- Designing per-view convention overrides or extension hooks. The
  conventions surface is frozen and immutable in v1.
- Modifying any session-manager, panel, or extmark-pool requirement.
- Introducing any new highlight group, action name, or empty-state.

## Decisions

### D1. The conventions module is its own capability, not a variables-view sub-feature

`variables-view`'s spec currently carries a load-bearing requirement
("Reusable view-author conventions surfaced explicitly") that defines the
conventions module's entire public surface. That requirement is moved into
a new `view-conventions` capability with its own spec file. Variables-view
is left with a "Reuses view-conventions module" requirement parallel to
the sibling views' "Reuses view-conventions module" requirements (which
this change updates by way of in-place edits to the active proposals).

**Alternative considered:** keep the requirement on variables-view but
move the module file under a different path. **Rejected:** that perpetuates
the ownership confusion — the spec says variables-view owns the
conventions, but in practice no one does. A separate capability is the
honest model.

### D2. The module path is `nvim-dapper.views.conventions`

Two candidate names: `nvim-dapper.views.conventions` and
`nvim-dapper.view_conventions`. The former is preferred because it lives
under the existing `views/` namespace (where all view-related modules
already live) and is one path segment shorter. The latter is a
mild improvement on parsing but a weaker grouping signal.

**Alternative considered:** `nvim-dapper.conventions`. **Rejected:**
"conventions" is too generic at the plugin root — it suggests project-wide
conventions, not view-author ones. The `views/` prefix scopes it
accurately.

### D3. Highlight defaults are installed by the conventions module, not by views

Today variables-view installs the `DapperVariables*` `hi default link`
defaults at first mount. After this change the conventions module installs
them — once, idempotently, on first require. The trigger is module load,
not mount. Consequences:

- Any view that requires the conventions module gets the defaults
  installed for free. The latent ordering issue (mount stack-view first,
  never mount variables-view, see undefined highlight groups) is fixed.
- Repeated requires do not re-install (Lua's `require` cache handles the
  idempotency at the language level; the module's install step is a
  one-shot guarded by an internal flag for clarity).
- `hi default link` is itself idempotent against user re-links: a user
  who has linked `DapperVariablesString` to `@string` in their
  colorscheme is unaffected by re-install.

**Alternative considered:** keep the install on first mount, with each
view installing the family redundantly. **Rejected:** the
contract is then "first view to mount installs"; tests that mount only
one view are coupled to which view "got there first." The conventions
module is the right owner.

### D4. The conventions table is read-only at runtime

Sibling views must not mutate the table. The module returns a frozen
view: `vim.tbl_deep_extend("force", {}, conventions_internal)` at access
time (or the `__newindex` metatable rejection pattern), so an accidental
write from a misbehaving sibling cannot corrupt the shared surface.
This rule already lived in the variables-view spec and carries over
unchanged.

### D5. The conventions surface is exactly six fields plus the action set

The published surface is:

- `tree` — indent step, expand markers (`▸`/`▾`).
- `actions` — the six universal action names
  (`expand`, `collapse`, `expand-all-children`, `collapse-all-children`,
  `jump-to-source`, `retry`).
- `empty_states` — the three empty-state names
  (`no-session`, `session-pending`, `no-data`). Per-view wording continues
  to live in `docs/contributing.md`.
- `loading` — the loading-placeholder convention shape.
- `jump_to_source` — the policy and fallback order shape.
- `retry` — the retry convention shape.

Per-view-specific actions like `load-more`, `add-watch`, `remove-watch`,
`edit-watch-expression`, `toggle-enabled`, `remove`, `edit-condition`,
`jump-to-frame` remain on their owning views' action modules and are
NOT added to `conventions.actions`. The line between "universal" and
"per-view-specific" is unchanged by this extraction.

### D6. `_reset()` is part of the new capability

Following the precedent set by `extmark_pool._reset()` and every view's
`_reset()`, the conventions module exposes a private `_reset()` test hook
that re-runs the default-link install (so a test that mucks with highlight
groups can return the module to its pristine state).

### D7. Event-kind name fix is bundled, not deferred

Both H1 and C1 (review items) touch the variables-view spec. Bundling
them is cheap because both changes are textual; splitting them adds
review overhead with no benefit. The proposal calls the bundling out
explicitly so future readers see one change with two intent threads, not
a buried side-fix.

## Risks / Trade-offs

- **[Risk] In-place edits to the three sibling proposals' `require` paths
  could conflict with whatever editing those proposals are still
  undergoing.** → **Mitigation:** the three siblings are pre-archive and
  their tasks are not yet executed (0/95, 0/93, 0/96 per `openspec list`).
  The path string is mechanical to update and unlikely to overlap with
  other edits in flight. If conflicts surface, the canonical resolution
  is: this change's new path wins; sibling text adapts.

- **[Risk] The `DapperVariables*` highlight family is no longer named for
  its owner.** A user reading `DapperVariablesString` may reasonably
  assume it belongs to the variables view. → **Mitigation:** documented
  in the new capability's spec text and in `docs/contributing.md`. The
  names are preserved because renaming them is a user-visible API break;
  the cost of the documentation note is small.

- **[Risk] The latent highlight-install ordering issue may have masked
  real-world bugs that surface only after this change.** A user with a
  custom colorscheme who happened to mount variables-view first and then
  stack-view may now see different defaults if the conventions module's
  install runs before their `colorscheme` command. → **Mitigation:** `hi
  default link` is by definition overridden by any later `hi link` or
  colorscheme directive. User colorschemes loaded after plugin setup are
  unaffected. Users who set highlights before plugin setup are an edge
  case documented in `docs/contributing.md`.

- **[Risk] Splitting one capability into two doubles the number of CI
  lint surfaces that mention "conventions module path".** Future changes
  must update both. → **Mitigation:** the lint pattern is centralised in
  the panel-view CI baseline; each view's spec only inherits the rule. If
  drift becomes a real concern, follow-up H12 (lint deduplication) is the
  remediation path.

- **[Risk] The bundled event-kind name fix changes a textual contract
  that downstream readers may have copied verbatim.** → **Mitigation:** no
  active proposal copies the buggy text; all three siblings already wrote
  `session_terminated` correctly in their own specs and flagged the
  variables-view text as wrong. Fixing the source matches what the
  siblings already document.

## Open Questions

- **Should the conventions module also own the highlight group install
  for `DapperPanelActiveView` / `DapperPanelInactiveView`?** Those are
  currently installed by the main panel. The argument for is "one install
  authority"; the argument against is "the panel owns its own visuals."
  Deferred — out of scope for the H1 motion.
- **Should the new module expose a `_get_highlights()` accessor for
  introspection?** Useful for tests; unclear if users need it. Deferred to
  a follow-up.
- **Should `view-conventions` formally absorb the empty-state wording
  (H2)?** This change deliberately defers H2 to keep scope tight. The
  question is left open for a follow-up change to answer.
