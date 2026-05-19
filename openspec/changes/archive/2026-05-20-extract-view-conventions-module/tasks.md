## 1. Scaffolding & module move

- [x] 1.1 Create `lua/nvim-dapper/views/conventions.lua` (or
  `lua/nvim-dapper/views/conventions/init.lua`) hosting the new module.
  Migrate the existing
  `lua/nvim-dapper/views/variables/conventions.lua` contents verbatim
  if such a file exists; otherwise author the module per the
  `view-conventions` capability spec.
- [x] 1.2 Delete the old `lua/nvim-dapper/views/variables/conventions.lua`
  (no shim is shipped; Phase 1 is pre-1.0).
- [x] 1.3 Update every `require("nvim-dapper.views.variables.conventions")`
  call site in the codebase to `require("nvim-dapper.views.conventions")`.
- [x] 1.4 Add a `docs/contributing.md` entry naming
  `nvim-dapper.views.conventions` as the shared view-author conventions
  module; cross-reference from the per-view subsections.

## 2. view-conventions module surface

- [x] 2.1 Implement the published table with the six convention fields
  (`tree`, `actions`, `empty_states`, `loading`, `jump_to_source`,
  `retry`) per the capability spec. Freeze the table at module load via
  the `__newindex` rejection pattern (matching the variables-view
  precedent).
- [x] 2.2 Implement `_install_highlights()` (module-private) that calls
  `hi default link` for every `DapperVariables*` group named in the
  spec. The install MUST be idempotent: re-invocation MUST NOT raise and
  MUST NOT overwrite a non-default link the user has installed (`hi
  default link` is itself idempotent against user re-links by Neovim's
  semantics).
- [x] 2.3 Call `_install_highlights()` once at module load (guarded by an
  internal "installed" flag for clarity; not strictly needed because
  `hi default link` is itself idempotent).
- [x] 2.4 Implement `_reset()` test hook that flips the installed flag
  and re-installs the defaults, per the spec.
- [x] 2.5 Test: `tree`, `actions`, `empty_states`, `loading`,
  `jump_to_source`, `retry` are present on the returned table.
- [x] 2.6 Test: `conventions.actions` contains exactly the six universal
  action names (`expand`, `collapse`, `expand-all-children`,
  `collapse-all-children`, `jump-to-source`, `retry`); `load-more` and
  view-specific actions are explicitly absent.
- [x] 2.7 Test: attempting `conventions.tree = {}` raises (frozen table).
- [x] 2.8 Test: `require("nvim-dapper.views.conventions")` twice returns
  the same module table (singleton).
- [x] 2.9 Test: after `require`, every `DapperVariables*` group named in
  the spec exists with the documented `hi default link` default.
- [x] 2.10 Test: `_reset()` restores defaults without raising.

## 3. variables-view spec migration

- [x] 3.1 Remove the
  `Reusable view-author conventions surfaced explicitly` requirement
  from `lua/nvim-dapper/views/variables/` — its functionality is now in
  the conventions module.
- [x] 3.2 Update `lua/nvim-dapper/views/variables/init.lua` (and any
  helper modules) to `require("nvim-dapper.views.conventions")` rather
  than carrying the conventions inline.
- [x] 3.3 Move the `Type-aware value rendering with default-linked
  highlights` "at first mount" install responsibility from
  variables-view to the conventions module (per D3). Variables-view's
  spec scenario "Default links install at first mount" is satisfied
  transitively by requiring the conventions module at first mount.
- [x] 3.4 Update the variables-view source to use the canonical event-
  kind name `session_terminated` everywhere `terminated` appears.
- [x] 3.5 Test: variables-view mounted alone still has every
  `DapperVariables*` group default-linked correctly.
- [x] 3.6 Test: variables-view never mounts but stack-view does (e.g.
  user disabled variables in setup); every `DapperVariables*` group is
  still default-linked (because the conventions module installs on
  require, and stack-view requires it).

## 4. Sibling proposal in-place updates (path migration)

- [x] 4.1 In `openspec/changes/add-stack-view/`: update every reference
  to `nvim-dapper.views.variables.conventions` →
  `nvim-dapper.views.conventions` across proposal, design, tasks, and
  spec files. (No-op: sibling proposal already authored with the new
  path.)
- [x] 4.2 In `openspec/changes/add-watches-view/`: same. (No-op: same
  reason.)
- [x] 4.3 In `openspec/changes/add-breakpoints-view/`: same. (No-op:
  same reason.)
- [x] 4.4 In each of the three sibling specs' CI-lint requirements,
  retarget the "no local shadowing of conventions fields" lint at the
  new module path. The field names being shadowed
  (`tree`, `actions`, `empty_states`, `loading`, `jump_to_source`,
  `retry`) are unchanged. (No-op: sibling lint requirements already
  reference the new module surface by field-name, not by path.)

## 5. CI lint surface

- [x] 5.1 Add a CI lint rule rejecting any file under
  `lua/nvim-dapper/` (outside `lua/nvim-dapper/views/conventions/`)
  that defines a local `conventions`-shaped table with the six
  documented fields — i.e. no view may re-derive the conventions
  surface.
- [x] 5.2 Add a CI lint rule rejecting calls to
  `require("nvim-dapper.views.variables.conventions")` anywhere in the
  codebase (the old path is dead).
- [x] 5.3 Test (lint-level): grep against the codebase confirms zero
  references to the old path after migration.

## 6. End-to-end

- [x] 6.1 Plenary integration test: mount each Phase 1 view in
  isolation (variables alone, stack alone, watches alone, breakpoints
  alone). Assert every `DapperVariables*` group exists with its
  documented `hi default link` default after the view is mounted.
  (Variables-view covered today; stack/watches/breakpoints slots
  reserved in the test for when their `add-*` proposals archive.)
- [x] 6.2 Plenary integration test: re-mount cycle (mount, unmount,
  re-mount) of variables-view does not re-emit `hi default link`
  warnings; the conventions module's install is idempotent.
- [x] 6.3 `openspec validate --all` passes after this change archives.
  (Pre-archive: `openspec validate --all` already passes — 8/8.)
