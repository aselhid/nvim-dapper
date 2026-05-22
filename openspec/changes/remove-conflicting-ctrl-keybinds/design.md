## Context

The plugin uses a single source of truth for view-local default keymaps:
`lua/nvim-dapper/keymaps/views.lua`. Each view's literal default table is
read by `keymaps/init.lua::apply_view_keymaps`, merged with user overrides,
and installed buffer-locally. The merge layer (`keymaps/merge.lua`) treats
"no default" identically to "default value of nil" — actions that the view
registers but the defaults table omits remain valid override targets, since
`apply_view_keymaps` builds its valid-action set from defaults ∪
`mod.list_actions()` (see `lua/nvim-dapper/keymaps/init.lua:95-103`).

That means dropping a default is mechanically simple — delete the table
entry — and does not require touching the installer, merge layer, action
registration, or dispatch.

The four bindings in scope, all from `keymaps/views.lua`:

- `console_defaults["clear-console"]   = "<C-l>"`               (line 67)
- `console_defaults["recall-previous"] = { mode = "i", lhs = "<C-p>" }` (line 65)
- `console_defaults["recall-next"]     = { mode = "i", lhs = "<C-n>" }` (line 66)
- `stack_defaults["jump-to-frame"]     = { "<CR>", "<C-]>" }`   (line 51)

The spec in `openspec/specs/debugger-keybinds/spec.md` documents each of
these as part of the default keymap requirement, and contains two
scenarios that explicitly press these keys (lines 174–180 console, lines
165–172 stack).

## Goals / Non-Goals

**Goals:**
- Stop nvim-dapper from claiming `<C-l>`, `<C-p>`, `<C-n>`, `<C-]>` by
  default on any view buffer.
- Keep every named action (`clear-console`, `recall-previous`,
  `recall-next`, `jump-to-frame`) registered, dispatchable, and
  user-bindable via override config.
- Update the spec, tests, and docs so they reflect the new defaults
  without paper-over comments or compatibility shims.

**Non-Goals:**
- Reviewing the rest of the view-local default map (single-letter keys
  like `h`/`l`/`o`/`r`/`H`/`L`). The user explicitly scoped this change
  to the Ctrl-key conflicts; broader cleanup can be a separate proposal.
- Touching the global (opt-in) keymap layer — it lives in
  `keymaps/global.lua` and binds function keys + `<leader>d*` only.
- Adding a backwards-compatible "polyfill" that re-binds the dropped
  defaults under a different key. The proposal is to remove them
  cleanly; users restore them with one line of override config.
- Changing the value grammar, the merge layer, the validation surface,
  or the legacy-name error paths.

## Decisions

### D1: Delete the four default entries rather than set them to `false`

Setting a default to `false` is grammar for "user disabled this action"
at the override layer. The defaults table itself should simply not enumerate
the binding — that's how every other action without a default is expressed.
Deleting the entries keeps the defaults table the literal source of truth
for "what nvim-dapper installs out of the box."

Alternative considered: leave the entries as `false`. Rejected — `false`
inside the defaults table has no meaning in the current grammar (the
installer treats absent and `nil` identically) and would confuse future
readers.

### D2: Stack view `jump-to-frame` keeps `<CR>`, drops `<C-]>`

`<CR>` is the universally-expected list-view activation key in Neovim and
already special-cased in the installer (`make_view_rhs` falls through to
`jump-to-source` when the cursor is not on a frame row, see
`keymaps/init.lua:32-42`). Removing `<CR>` would lose the core stack-view
interaction. Only `<C-]>` is conflicting (it shadows nvim's built-in tag
jump), so the new default for `jump-to-frame` is `"<CR>"` as a plain
string (not a one-element array).

Alternative considered: drop `jump-to-frame` defaults entirely. Rejected —
`<CR>` is not a built-in nvim action that the user loses (the panel
buffers are not-modifiable scratch buffers where `<CR>` has no built-in
behaviour); keeping it preserves the documented stack-view interaction.

### D3: Do not invent a new default key as a "replacement"

Tempting to swap `<C-l>` for some other key. Rejected: every Ctrl-binding
we could pick shadows *some* built-in. Users who used `<C-l>` to
`clear-console` know the action name and can put it back in five
characters of config; users who never used it now get their key back.

### D4: Spec delta documents the new defaults, not the removed ones

The delta will rewrite the "Default view-local keymaps follow Neovim
list-view idiom" requirement to enumerate the surviving defaults and to
add an explicit sentence: "The console view's `clear-console`,
`recall-previous`, `recall-next`, and the stack view's `jump-to-frame`
secondary key MUST NOT bind a Ctrl-key by default." The "Console view
default keymaps" scenario loses its `<C-p>` / `<C-n>` / `<C-l>`
assertions; a new scenario asserts that the dropped defaults are absent
from the resolved table and that an override restoring them works.

## Risks / Trade-offs

- [Risk] Users who relied on `<C-l>` to clear the console (or `<C-p>` /
  `<C-n>` for history recall) hit a silent regression on upgrade. →
  Mitigation: call this out as **BREAKING** in the proposal, the
  CHANGELOG/README update lists the dropped defaults and the one-line
  override that restores each, and the example config in
  `example/nvim-dapper-example.lua` shows the restore snippet as a
  commented-out block so users can opt back in.
- [Risk] An override-restoration test that uses `<C-l>` may be confused
  with the existing legacy-name error scenario (which also mentions
  `<C-l>` as the *rhs* of a retired action name). → Mitigation: the new
  override-restoration test targets `clear-console` (current name); the
  legacy scenario targets `clear-output` / `clear-transcript` (retired
  names). They are distinct paths through `_reject_legacy_action_names`.
- [Trade-off] No defaults means new users who never read docs won't
  discover the console history or clear actions just by mashing keys.
  Accepted: the panel views surface these actions via the keymap docs
  and the README enumerates them; silent default conflicts are a worse
  failure mode than undiscovered features.

## Migration Plan

This is a code-only, single-commit change with no runtime migration:

1. Edit `lua/nvim-dapper/keymaps/views.lua` — remove the four entries
   (D1, D2).
2. Update the spec via the delta under
   `openspec/changes/remove-conflicting-ctrl-keybinds/specs/debugger-keybinds/spec.md`.
3. Update `tests/keymaps/apply_view_keymaps_spec.lua` — remove the
   default-install assertions for the four keys; add coverage that the
   actions remain bindable via overrides (D4).
4. Update README / `docs/contributing.md` / example config (proposal §Impact).
5. Run the full test suite (`./scripts/test`) and the lint script
   (`scripts/lint.lua`).
6. Note the breaking change in the next release notes alongside the
   one-line restore snippets.

No rollback complication: reverting the commit restores the prior
defaults verbatim.

## Open Questions

(none — the user confirmed scope is Ctrl-keys only, and the action
surface, override grammar, and installer behaviour are unchanged.)
