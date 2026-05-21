## Context

Phase 1 of nvim-dapper has, as of this proposal, six bundled main-panel
views (`variables`, `stack`, `breakpoints`, `watches`, `repl`, `output`),
each registering an `action / dispatch / list_actions` triple through the
view-conventions module (see `lua/nvim-dapper/views/conventions.lua` for
the universal action names and per-view docs for the rest). The panel
itself exposes four user commands (`:DebugPanel`, `:DebugPanelToggle`,
`:DebugPanelClose`, `:DebugView`). No buffer-local keymaps are installed
anywhere; no global keymaps are installed anywhere; the README does not
mention keybinds. To drive any view today, the user must invoke
`require("nvim-dapper.views.X").dispatch("expand")` by hand, which is
worse than nvim-dap-ui's status quo and contradicts `project.md` §3.10's
promise that "the best ergonomic keybind slots go to debugger
operations."

The user has chosen the following policy for this change (recorded during
proposal intake):

- **View-local keybinds are always-on**: the plugin's own scratch
  buffers carry no collision risk, so installing maps on them by
  default trades one config field for working ergonomics out of the
  box. Disabling requires the explicit `keymaps = false` opt-out.
- **Global keybinds are opt-in only**: prime slots like `<F5>` belong
  to the user until they ask. A single flag
  (`opts.keymaps.global.enabled = true`) is the only switch needed to
  enable the recommended defaults.

The four constraints in `project.md` that frame this change:

1. **§2.4 latency**: dispatch wrappers cannot block.
2. **§3.10 conservative defaults**: AI namespace `<leader>d?` is
   *reserved*, but the human debugger surface deserves prime slots —
   i.e. the global layer is allowed to *use* `<leader>d` keys (and
   function keys), but ONLY when the user opts in.
3. **§3.2 firm tool-surface split**: the human debugger keymap layer is
   independent of any AI surface. Nothing in this change touches the
   investigation panel or any agent tool.
4. **CI lint rules** (`scripts/lint.lua`): `dap-isolation` only forbids
   `dap.listeners` and `dap.session`/`require("dap").session` outside
   the session module. `dap.continue`, `dap.step_*`, etc. are allowed.
   `window-ownership` and the panel-no-dap rule are not implicated
   because the keymaps module owns neither windows nor session
   listeners.

## Goals / Non-Goals

**Goals:**

- A single `lua/nvim-dapper/keymaps/` module is the sole owner of every
  `vim.keymap.set` / `nvim_buf_set_keymap` call in the plugin. Enforced
  by a new lint rule (`keymap-isolation`).
- Buffer-local default keymaps install on every view's `on_mount` with
  one keymap per registered action, idempotently per buffer, scoped to
  that buffer (no global state to clean up on unmount).
- A small `actions()` facade exposes named debugger operations
  (`continue`, `step_over`, …) so users can build their own keymaps
  without depending on the dap API surface directly. This is the
  documented contract; the dap call sites are an implementation
  detail.
- Opt-in global keymap installer that takes a default table, applies
  user overrides + an optional prefix substitution, and is idempotent
  across repeat `setup()` calls (a re-call with new overrides cleanly
  swaps the bindings).
- Configurable per-view via `setup({ <view> = { keymaps = ... } })`
  using the same value grammar as the global layer (string key, array
  of keys, `false` to disable, `true` to keep default).
- Comprehensive test coverage of merge logic, dispatch routing,
  idempotency, override semantics, prefix substitution, and the
  policy invariants ("no `<leader>d*` or `<F*>` in view-local
  defaults"; "zero global maps without opt-in").
- A `docs/keymaps.md` reference page listing every default and the
  override snippet for both layers; a `:help` stub deferred to vimdoc
  generation in a follow-up.

**Non-Goals:**

- A `which-key`-style hint UI. Discoverability is via `docs/keymaps.md`,
  Neovim's `:map` listing (the `desc` field is set on every mapping),
  and `<view>.list_actions()`. A floating popup is a future
  enhancement, not in scope for v1.
- Mapping the investigation panel or any AI feature. Phase 1 only.
- Cross-platform mouse mappings beyond `<2-LeftMouse>` for
  jump-to-source. Drag-to-select, scroll-to-load-more, etc. are not in
  scope.
- A user-facing "rebind by command" UI (e.g.
  `:DebugRebind <action> <key>`). Configuration is via `setup()`.
- Keymap support for the inline-values feature (it has no
  user-actionable surface today; future work).
- Modifying nvim-dap's own keymap recommendations or interfering with
  any plugin that uses `dap.set_keymaps` (we don't touch global maps
  unless the user opts in, and the recommended prefix is
  `<leader>d` — a collision is on the user to resolve).

## Decisions

### D1. Single module owns all `vim.keymap.set` calls

The module path is `lua/nvim-dapper/keymaps/init.lua`. Sub-files for
defaults: `lua/nvim-dapper/keymaps/views.lua` (one table per view),
`lua/nvim-dapper/keymaps/global.lua` (the global default table and the
`actions()` facade), and `lua/nvim-dapper/keymaps/merge.lua` (pure
merge / validate logic, easy to unit-test without Neovim).

**Why centralise**: enforcement. The existing lint rules (`dap-isolation`,
`namespace-isolation`, `window-ownership`, `panel-no-dap`) all follow
the same pattern — one module owns a primitive, every other module
goes through it. Keymaps fit the same shape. A new lint rule
`keymap-isolation` rejects calls to `vim.keymap.set`,
`vim.api.nvim_set_keymap`, and `vim.api.nvim_buf_set_keymap` from
files outside `lua/nvim-dapper/keymaps/`. Files outside the module
that need to install a keymap go through `keymaps.apply_*`. View
files that want to expose extra keymaps to their own consumers do
so by registering more *actions* (the existing `actions.action(...)`
API), not by binding keys directly — keys are the keymap layer's
concern, actions are the view's.

**Alternatives considered**:

- *Decentralised: each view binds its own keys in `on_mount`.* Fast
  to write but it means six places to audit, no single place to
  apply policy ("no `<leader>d*` defaults"), and the override
  schema would have to be implemented six times. Rejected.
- *Inline `vim.keymap.set` inside `on_mount` with a shared `defaults`
  table.* Same complaints minus the merging code duplication. Still
  rejected: the lint enforcement is the real prize.

### D2. View-local install is idempotent per buffer via `b:` flag

The installer sets `vim.b[buf].dapper_keymaps_installed = true` on
first install and short-circuits on every subsequent call. The flag
disappears when the buffer is deleted, so a `panel._reset()` cycle
(which wipes view buffers) starts fresh on the next mount.

**Why not a Lua-side table of `bufnr → true`?** Two reasons:
(1) buffer deletion in Neovim is observable but stale entries in a
Lua-side table linger until manually cleaned; the `b:` variable
disappears for free. (2) Storing the flag on the buffer makes the
state debuggable with `:lua print(vim.b[buf].dapper_keymaps_installed)`
without exposing any internal table.

### D3. Stable operation names, dap calls are an implementation detail

The keys of `keymaps.actions()` (returned by the facade) are the
*stable, documented* names users can rely on:
`continue`, `step_over`, `step_into`, `step_out`, `toggle_breakpoint`,
`set_conditional_breakpoint`, `set_logpoint`, `clear_breakpoint`,
`evaluate`, `restart`, `terminate`, `run_to_cursor`, `toggle_panel`,
`focus_view`.

The corresponding dap calls — e.g. `set_conditional_breakpoint` →
`require("dap").set_breakpoint(<cond>)` — are an *implementation
detail* of the wrapper. If nvim-dap renames or restructures a method
in the future, we update the wrapper in one place. Users who built
keymaps off `actions().continue` are unaffected.

The wrappers for `set_conditional_breakpoint`, `set_logpoint`, and
`evaluate` use `vim.ui.input` (non-blocking, replaceable by Noice /
dressing / vim.ui shims) with a callback that calls the underlying
dap operation. This is explicit in the spec's "All dispatched actions
are non-blocking" requirement.

**Alternatives considered**:

- *Expose the raw `require("dap")` table*. Loses the rename-safety
  story and forces users to learn the dap API. Rejected.
- *Build the facade around the panel's view dispatch surface so the
  global keymaps also go through actions.* Tempting (one dispatch
  paradigm everywhere), but the global layer's operations don't
  correspond to view actions — `dap.continue()` is a session-level
  operation, not a view action. Forcing them through a view would
  require fabricating a "session view" abstraction that doesn't exist.
  Rejected.

### D4. Merge grammar: string, array, `false`, `true`

The value grammar for both view-local and global override tables is
identical:

| Value type     | Meaning                                                |
|----------------|--------------------------------------------------------|
| `string`       | Replace the default key for this action with this one. |
| `string[]`     | Replace the default key(s) with this list.             |
| `false`        | Disable this action's default key(s); install nothing. |
| `true` / `nil` | Keep the default(s) unchanged.                         |

The merge step is implemented in `keymaps/merge.lua` and is pure
(takes `defaults`, `overrides`; returns a resolved table of
`{ action_name = { key, key, ... } }`). It is unit-tested in
isolation in `tests/keymaps/merge_spec.lua`.

Unknown action / operation names in the override table are an error
at `setup()` time. The error message lists the valid names so the
user can fix the typo without consulting docs. (Mirrors the pattern
each view's `dispatch` already uses for unknown action names — see
`views/watches/actions.lua:51` and friends for `list_actions()`.)

### D5. Prefix substitution applies only to defaults

`opts.keymaps.global.prefix` (default `"<leader>d"`) is a string
substitution that runs over the *default* table before the merge.
Override entries that supply literal keys are unaffected; the user's
literal is what the user means. This prevents the surprising
behaviour where a user who sets `prefix = "<leader>x"` and provides
`overrides = { evaluate = "<leader>de" }` would otherwise either get
their literal silently rewritten or get a confusing collision.

The default table is shaped so that prefix substitution does exactly
what users expect: every `<leader>d*` default is rewritten to
`<prefix>*`; nothing else (function keys, etc.) is touched.

### D6. Global installer tracks installed maps for clean re-install

The installer keeps a module-local list of `{ mode, lhs }` pairs it
has installed. On a repeat `apply_global_keymaps(opts)`:

1. Resolve the new table.
2. If identical to the previously-resolved table (deep-equal), no-op.
3. Otherwise, `nvim_del_keymap` each entry in the previous list, then
   install the new set, then update the list.

This makes `setup()` safe to call from a lazy-loader on every
buffer-enter (a common Lazy.nvim pattern) without leaking duplicate
maps or stale bindings.

The view-local layer needs no analogous tracking because buffer
deletion clears the maps for free (D2).

### D7. Stack view: `<CR>` precedence

The stack view has two row types — frame rows and source rows.
`<CR>` dispatches `jump-to-frame` first; if the dispatch returns a
"not on a frame row" sentinel (returned by `views/stack/init.lua`'s
existing `jump-to-frame` handler when the cursor row carries no
frame id), the wrapper falls through to `jump-to-source`.

The sentinel-return shape is added to the stack view's `jump-to-frame`
handler as a minor amendment in this change (see tasks.md §3). The
amendment is backwards-compatible: any current caller that ignores
the return value continues to work.

**Alternative considered**: two separate keys. `<CR>` for source,
`<C-]>` for frame. Already in the defaults as the explicit
secondary binding — but `<CR>` on a frame row, in a list-view UX,
*has* to mean "go there" or users will hit it and bounce out to
source. The precedence rule fixes the ambiguity. Both keys remain
available (single-purpose `<C-]>` for users who dislike overloads).

### D8. Mode of the REPL view bindings

The REPL view has a user-editable line at the bottom of the buffer.
`submit`, `recall-previous`, `recall-next` are insert-mode bindings;
`clear-transcript` is normal-mode. The installer accepts a mode
specifier per action (default `n`) in the defaults table so the same
merge code works for all six views. Users overriding the REPL keys
specify mode explicitly if they care (string defaults to `n`; a
table `{ mode = "i", lhs = "<C-j>" }` overrides both).

This is a localised wrinkle, not a general feature. The four
non-text-editing views all default to `n`-mode; only REPL needs
mixed-mode bindings.

### D9. Stable file layout

```
lua/nvim-dapper/keymaps/
├── init.lua            — public API (apply_view_keymaps, apply_global_keymaps, actions, _reset)
├── merge.lua           — pure merge / validate logic
├── views.lua           — per-view default tables (one big literal table, indexed by view_id)
├── global.lua          — global default table + the dap call wrappers
└── _internal.lua       — shared helpers (mode-and-lhs normaliser, install tracking)
```

`docs/keymaps.md` is the documentation source of truth; a CI drift
check is *future work*, noted but not implemented in this change.

### D10. `focus_view` is the panel's responsibility, surfaced via actions()

`keymaps.actions().focus_view(view_id)` calls
`require("nvim-dapper.panel.main").focus_view(view_id)`. The panel's
public surface already supports this (it's how `:DebugView <id>`
works). The keymaps module is therefore only *exposing* an existing
operation, not creating a new one. The wrapper handles the
"panel-closed-when-called" case by opening the panel first; this
matches the user-friendly semantics of nvim-dap-ui's `dapui.open()`.

## Risks / Trade-offs

- **Risk**: Always-on view-local defaults shadow user habits. Some
  users have `l` bound to something in their global config and may be
  surprised when `l` collapses a tree row in a debugger view.
  → **Mitigation**: every default has a `desc` field, so `:map l`
  inside the view buffer is self-documenting. The `docs/keymaps.md`
  page is linked from the README. `setup({ <view> = { keymaps = { l = false } } })`
  disables an unwanted default in one line.
- **Risk**: Always-on view-local defaults are a behavioural change
  vs. the current (no-keymaps) plugin state. Existing users with
  in-progress workflows will see new bindings on next `setup()`.
  → **Mitigation**: Phase 1 is explicitly in progress; the README
  status says "Phase 1 in progress." There is no stable API
  commitment to "no view-local keymaps." The change is announced in
  the README and `docs/keymaps.md`.
- **Risk**: The opt-in global keymap defaults may collide with
  nvim-dap-ui or with a user's existing dap config (many users bind
  `<F5>` already). The user must opt in; collisions are their job to
  resolve.
  → **Mitigation**: documentation snippet explicitly states "by
  enabling global keymaps you replace any prior binding on these
  keys." `apply_global_keymaps` uses `nvim_set_keymap` (not
  `nvim_buf_set_keymap`) — it overrides cleanly; the user can
  disable individual operations with `overrides = { continue = false }`.
- **Trade-off**: The `actions()` facade duplicates surface that exists
  on `require("dap")`. If nvim-dap adds a new operation we want to
  surface, we have to extend the facade. This is the price of the
  rename-safety / discoverability story (D3). Accepted.
- **Trade-off**: The mixed-mode REPL bindings (D8) make the merge
  grammar a hair more complex (a value can be a string OR a
  `{ mode, lhs }` table). Localised to REPL only; users of the four
  tree views never see mode tables.
- **Risk**: The `:DebugView` command and the `toggle_panel` action
  could be discovered as redundant. They are: `actions().toggle_panel`
  is sugar over `:DebugPanelToggle`. We expose both because users
  building keymaps from `actions()` should not have to remember the
  user-command spellings.
- **Risk**: The view-local `<C-l>` binding for `clear-transcript` /
  `clear-output` collides with Neovim's default `<C-l>` (refresh
  screen / clear search-highlight in some configs). Inside the
  plugin's scratch buffers this is acceptable; users who care can
  remap. Documented in `docs/keymaps.md`.

## Migration Plan

This is a new capability; nothing to migrate. The behavioural change
for existing in-tree users is the addition of view-local default
keymaps. Documented in:

1. `docs/keymaps.md` (new) — the reference table.
2. `README.md` — a new "Keybinds" subsection under "Usage" linking
   to (1) and showing the global-layer opt-in.
3. `openspec/changes/add-debugger-keybinds/proposal.md` — the
   contract under which the change shipped (archived after merge per
   the openspec lifecycle).

Rollback: revert the merge; the view modules continue to dispatch
through their public API as before. No persistent state to clean up
(no JSON / cache file).

## Open Questions

- **OQ1**: Should `actions().evaluate` accept an *expression argument*
  in addition to its normal-mode (word under cursor) and visual-mode
  (selection) behaviour, so users can call
  `actions().evaluate("process.env.NODE_ENV")` from a custom keymap?
  Inclination: yes, low cost. Resolution: tasks.md will include a
  task to expose `actions().evaluate(expr_or_nil)` and the default
  global wrappers call it with `nil` to get the existing behaviour.
- **OQ2**: Should the global layer's `prefix` substitution support
  per-key opting-out (i.e. "rewrite all `<leader>d*` defaults EXCEPT
  `<leader>de`")? Current design says no — if a user wants a custom
  arrangement they should use `overrides`. Resolution: defer until a
  user complains; the `overrides` mechanism already covers the case
  at the cost of two extra lines.
- **OQ3**: Should the lint rule `keymap-isolation` apply to
  `tests/` as well? Inclination: no — tests sometimes need to set
  ad-hoc keymaps for assertion. Resolution: lint runs on `lua/` only
  (consistent with the existing rules).
- **OQ4**: The view-conventions module currently lists six universal
  actions; the docs hint that views may register additional actions
  (`load-more`, `add-watch`, etc.). Should the view-local default
  table live inside each view's source file (next to its
  action-registration code), or be centralised in
  `lua/nvim-dapper/keymaps/views.lua`? Decision: centralised
  (`views.lua`) so the lint rule "no `vim.keymap.set` outside
  keymaps/" stays tight and so policy assertions ("no `<leader>d*`
  defaults") inspect one file. Cross-referenced from each view's
  spec via doc-comment.
