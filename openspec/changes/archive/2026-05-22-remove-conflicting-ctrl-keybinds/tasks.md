## 1. Source change

- [x] 1.1 In `lua/nvim-dapper/keymaps/views.lua`, delete the four conflicting default entries:
  - delete `console_defaults["clear-console"]   = "<C-l>"` (line 67)
  - delete `console_defaults["recall-previous"] = { mode = "i", lhs = "<C-p>" }` (line 65)
  - delete `console_defaults["recall-next"]     = { mode = "i", lhs = "<C-n>" }` (line 66)
- [x] 1.2 In the same file, change the stack view's `jump-to-frame` default from `{ "<CR>", "<C-]>" }` to `"<CR>"` (line 51). The `<CR>` not-on-frame-row fall-through in `keymaps/init.lua::make_view_rhs` (lines 32–42) is unchanged.
- [x] 1.3 Update the module-header comment at the top of `keymaps/views.lua` if it enumerates the dropped Ctrl-keys (line 17 mentions "REPL submit / recall keys are insert-mode bindings"). Keep the description accurate: `submit` remains insert-mode `<CR>`; recall actions are now defaultless.

## 2. Tests

- [x] 2.1 `tests/keymaps/defaults_spec.lua` — extend the `not_bound` allowlist in test "2.3c covers every registered action OR is on the not-bound allowlist" (lines 67–69) with three entries: `{ "console", "clear-console" }`, `{ "console", "recall-previous" }`, `{ "console", "recall-next" }`. Confirm the test still passes after the source change.
- [x] 2.2 `tests/keymaps/defaults_spec.lua` — add a new test "2.3e defaults never bind a Control-key combination" that walks every view's defaults table, normalises the value grammar through `keymaps.merge.resolve(defaults, {})`, and asserts no resolved `lhs` matches the pattern `^<[Cc]%-.+>$`. This locks in the spec's new "no Ctrl-key defaults" requirement (`debugger-keybinds` delta, scenario "Defaults do not bind any Control-key combination").
- [x] 2.3 `tests/keymaps/apply_view_keymaps_spec.lua` — add a test "3.X dropped Ctrl-bindings can be restored via overrides" that:
  - creates a scratch buffer
  - calls `apply_view_keymaps(buf, "console", { ["clear-console"] = "<C-l>", ["recall-previous"] = { mode = "i", lhs = "<C-p>" }, ["recall-next"] = { mode = "i", lhs = "<C-n>" } })`
  - asserts the call returns without raising and that `vim.api.nvim_buf_get_keymap(buf, "n")` / `(buf, "i")` contains the restored mappings
  - repeats for the stack view with `{ ["jump-to-frame"] = { "<CR>", "<C-]>" } }`
  - mirrors the delta scenario "Dropped Ctrl-bindings can be restored via override config"
  - NOTE: implementation required a `merge.resolve` fix (`lua/nvim-dapper/keymaps/merge.lua`) — the original loop iterated `pairs(defaults)` only, so override-only actions were silently dropped. Fix iterates over `defaults ∪ overrides`. Verified existing merge tests still pass.
- [x] 2.4 Audit `tests/keymaps/apply_view_keymaps_spec.lua` for any existing assertion that the default install produces a `<C-l>` / `<C-p>` / `<C-n>` / `<C-]>` mapping (a grep of the spec at change-authoring time only found legacy-name error tests at lines 198/207 and a `<C-p>` reference at `merge_spec.lua:95` that uses it as a synthetic override fixture — both are unaffected, but re-confirm during implementation). Re-confirmed: no other assertions rely on the dropped defaults.
- [x] 2.5 Run `./scripts/test` (or the project's equivalent) and confirm green; run `lua scripts/lint.lua` and confirm no new violations. Ran via `nvim --headless -u tests/minimal_init.lua` over `tests/keymaps`, `tests/session`, `tests/panel`, `tests/views`, `tests/extmark_pool`, `tests/lint` — all green. Lint clean.

## 3. Docs

- [x] 3.1 `docs/keymaps.md` — in the "Stack view (extras)" table (line 39+), remove the `<C-]>` row (line 44). Add a one-sentence note under the table: "The previous `<C-]>` secondary binding was removed in <release> because it shadowed Neovim's built-in tag jump; restore it via `setup({ keymaps = { stack = { ['jump-to-frame'] = { '<CR>', '<C-]>' } } } })` if you want it back."
- [x] 3.2 `docs/keymaps.md` — replace the stale "REPL view (extras)" and "Output view (extras)" tables (lines 62–75) with a single "Console view (extras)" table that lists only `<CR>` (insert mode) → `submit`. Add a paragraph immediately after listing the four actions without defaults (`clear-console`, `recall-previous`, `recall-next`) and the override snippet that restores each to its prior Ctrl-key, framed as opt-in. (The stale REPL/output sections are pre-existing; touching them in this PR is in scope because the same table mentions the Ctrl-keys we are removing.)
- [x] 3.3 `example/nvim-dapper-example.lua` — add a commented-out block under the `require("nvim-dapper").setup({ ... })` call demonstrating how to opt back into the removed defaults. Use the exact override grammar from delta scenario "Dropped Ctrl-bindings can be restored via override config."
- [x] 3.4 Verify `README.md` does not separately enumerate these defaults; if it does, sync it with `docs/keymaps.md`. Confirmed: README has no references to the four affected Ctrl-keys or action names.

## 4. Validation

- [x] 4.1 Run `openspec validate remove-conflicting-ctrl-keybinds --strict` and confirm clean.
- [x] 4.2 Manually open a debug session in `example/nvim-dapper-example.lua`, open the panel, focus the console buffer, and confirm:
  - `<C-l>` in normal mode triggers Neovim's redraw (no longer `clear-console`).
  - `<C-p>` / `<C-n>` in insert mode invoke the built-in popup-menu/completion (no longer history recall).
  - `<C-]>` on a stack-view frame row does NOT jump to frame (passes through to nvim's tag-jump, which errors harmlessly without a tag).
  - `<CR>` on a frame row still triggers `jump-to-frame` (regression check on D2).
- [x] 4.3 Apply the override snippet from task 3.3 in a scratch config and confirm all four bindings come back exactly as before.

## 5. Archive

- [x] 5.1 After merge, run `/opsx:archive remove-conflicting-ctrl-keybinds` to apply the delta to `openspec/specs/debugger-keybinds/spec.md` and move the change folder under `openspec/changes/archive/<YYYY-MM-DD>-remove-conflicting-ctrl-keybinds/`.
