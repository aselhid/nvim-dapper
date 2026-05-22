## Why

Four of nvim-dapper's default view-local keymaps shadow keys that Neovim users
rely on every day. The motivating example: `<C-l>` is bound buffer-locally in
the console view to `clear-console`, which silently steals the user's standard
window-navigation/redraw shortcut whenever the cursor is in that buffer.
`<C-p>` / `<C-n>` (insert mode in the console) collide with built-in
keyword/popup completion, and `<C-]>` (stack view) collides with the built-in
tag jump. None of these collisions are necessary — the actions remain
reachable through the documented override surface — so the defaults should
not claim those keys.

## What Changes

- **BREAKING**: drop `<C-l>` as the default keymap for the console view's
  `clear-console` action. The action remains registered and overridable.
- **BREAKING**: drop `<C-p>` (insert-mode) as the default for the console
  view's `recall-previous` action.
- **BREAKING**: drop `<C-n>` (insert-mode) as the default for the console
  view's `recall-next` action.
- **BREAKING**: drop `<C-]>` from the stack view's `jump-to-frame` default
  key list; `<CR>` remains the default (with the existing
  not-on-frame-row fall-through to `jump-to-source`).
- Update the README/contributing docs and example config to reflect that
  these four actions ship without a default key and to suggest user-side
  bindings for callers who want the prior behaviour.

The merge layer and installer contract are unchanged: callers who want the
removed bindings restore them with one line of override config, e.g.
`setup({ keymaps = { console = { ["clear-console"] = "<C-l>" } } })`.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `debugger-keybinds`: the "Default view-local keymaps follow Neovim
  list-view idiom" requirement (and its scenarios) drops the four Ctrl-key
  bindings from the documented defaults. Override grammar, validation, and
  the legacy-name error scenarios are unaffected.

## Impact

- **Code**: `lua/nvim-dapper/keymaps/views.lua` — remove four entries from
  the `console_defaults` / `stack_defaults` literals.
- **Tests**:
  - `tests/keymaps/apply_view_keymaps_spec.lua` — any assertion that the
    default install produces a `<C-l>` / `<C-p>` / `<C-n>` / `<C-]>`
    mapping must be updated or removed; add coverage proving the actions
    remain bindable via overrides.
  - Spec scenarios in `openspec/specs/debugger-keybinds/spec.md` that assert
    these keys (lines 124–139, 178–180) move to the new delta.
- **Docs**: `docs/contributing.md`, README sections that enumerate default
  keymaps, and `example/nvim-dapper-example.lua` if it documents these
  defaults.
- **Users**: anyone relying on the previous defaults must add an override.
  The override grammar is already documented; the migration is a one-line
  edit.
- **No API or dispatch changes**: every named action (`clear-console`,
  `recall-previous`, `recall-next`, `jump-to-frame`) stays registered and
  reachable.
