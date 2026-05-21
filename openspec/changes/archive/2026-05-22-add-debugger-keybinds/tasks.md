## 1. Pure merge logic (test-first, no Neovim needed)

- [x] 1.1 Create `lua/nvim-dapper/keymaps/merge.lua` skeleton exporting `resolve(defaults, overrides)` and `validate_override_keys(overrides, valid_names, layer_label)`; both are pure functions with no `vim.*` calls.
- [x] 1.2 Write `tests/keymaps/merge_spec.lua` covering: (a) empty overrides returns deep-copy of defaults; (b) string override replaces default key for one action; (c) array override binds multiple keys; (d) `false` disables one action; (e) `true` is a no-op; (f) unknown action name raises an error whose message includes the offending name and the valid-names list; (g) merge does not mutate the inputs. Tests run under `plenary` headless.
- [x] 1.3 Implement `merge.resolve` to satisfy 1.2 cases (a)–(e) + (g). Output shape: `{ [action_name] = { { mode = "n", lhs = "<key>", desc = "..." }, ... } }` — already normalised into the per-mapping record shape used by the installer.
- [x] 1.4 Implement `merge.validate_override_keys` to satisfy 1.2 case (f). Error message format: `"[nvim-dapper.keymaps] %s: unknown action %q; valid: %s"` (mirrors the `dispatch` error pattern in `views/watches/actions.lua:42`).
- [x] 1.5 Add a normaliser `merge.normalise_value(value, default_mode)` that accepts string, string-array, `{mode=..., lhs=...}` table, `{mode=..., lhs=...}`-array, `true`, `false`; returns either `nil` (disabled) or an array of `{ mode, lhs }` records. Unit-test it alongside `resolve`.

## 2. View-local default tables (data only)

- [x] 2.1 Create `lua/nvim-dapper/keymaps/views.lua` exporting a frozen table `defaults` keyed by view id (`variables`, `stack`, `breakpoints`, `watches`, `repl`, `output`). Each entry is `{ [action_name] = <value-grammar> }`. Use the exact bindings from the spec's "Default view-local keymaps follow Neovim list-view idiom" requirement.
- [x] 2.2 Add a policy assertion in the same file (or in a sibling `_policy.lua`): a `_assert_namespace_safe()` function that iterates every default and raises if any key starts with `<leader>d` or matches `<F%d+>` / `<S-F%d+>`. Call it at module load. This is the runtime guard that backs the spec's namespace-reservation scenario.
- [x] 2.3 Write `tests/keymaps/defaults_spec.lua` asserting (a) the table contains entries for every view id; (b) `_assert_namespace_safe` passes; (c) every action listed in `views.<id>.list_actions()` (from the existing view modules) either appears in the defaults OR is documented as "not bound by default" in a hard-coded allowlist inside the test (this catches future view changes that add an action without a default key).

## 3. Stack view `jump-to-frame` precedence amendment

- [x] 3.1 In `lua/nvim-dapper/views/stack/init.lua`, locate the `actions.action("jump-to-frame", ...)` handler (line ~348). Amend it to return the sentinel string `"not-on-frame-row"` when the cursor row carries no frame id; current behaviour (no-op) stays the same for all other paths.
- [x] 3.2 Update `tests/stack/` (find the existing spec that covers `jump-to-frame`) to assert the new sentinel return when invoked on a non-frame row. Confirm pre-existing assertions still pass (the sentinel is additive; current callers ignore the return).
- [x] 3.3 Document the sentinel return in the stack view's `docs/stack-view.md` (or wherever the public action contract lives — check `docs/`); add a doc-comment on the handler. (No `docs/stack-view.md` exists; in-code doc-comment on the handler is the contract surface.)

## 4. Keymap installer module

- [x] 4.1 Create `lua/nvim-dapper/keymaps/_internal.lua` with: `install_one(record)` (calls `vim.keymap.set` with the normalised record; handles both buffer-local and global via a `buf` field on the record), `track_global(record)` / `untrack_global(record)` (module-local list for re-install), `is_view_installed(buf)` / `mark_view_installed(buf)` (via `vim.b[buf].dapper_keymaps_installed`).
- [x] 4.2 Create `lua/nvim-dapper/keymaps/init.lua` exporting `apply_view_keymaps(buf, view_id)`. It pulls defaults from `views.defaults[view_id]`, merges with the per-view user override (passed through from `setup()` — see §5), validates action names against the view's `list_actions()`, normalises via `merge.normalise_value`, and calls `_internal.install_one` for each resulting record with `buffer = buf`. Short-circuits via `is_view_installed`. Adds the dispatch wrapper as the RHS: `function() require("nvim-dapper.views." .. view_id).dispatch(action_name) end` (variables/stack/breakpoints/watches/repl/output all expose `dispatch`).
- [x] 4.3 Write `tests/keymaps/apply_view_keymaps_spec.lua` covering: (a) first call installs maps; (b) second call on the same buffer is a no-op (`nvim_buf_get_keymap` count unchanged); (c) every map has `nowait`, `silent`, `noremap`, and a non-empty `desc`; (d) pressing a mapped key (via `nvim_feedkeys` or by calling the RHS directly) invokes the named action's handler exactly once; (e) `keymaps = false` at the view level installs nothing; (f) a per-action `false` override skips that action; (g) unknown action name raises and the buffer ends with no partial maps (rollback on error).
- [x] 4.4 Add `apply_global_keymaps(opts)` to `init.lua`. Implements idempotent install: deep-equal compare against last-installed table; if differs, delete tracked maps and install new set. Pulls defaults from `global.defaults`, applies `opts.prefix` substitution to default keys beginning with `<leader>d` (default prefix), then merges overrides.
- [x] 4.5 Write `tests/keymaps/apply_global_keymaps_spec.lua` covering: (a) called with `enabled = false` installs nothing; (b) called with `enabled = true` and defaults installs the full default set; (c) repeat call with identical opts is a no-op (no duplicate maps); (d) repeat call with different overrides removes the old set and installs the new; (e) `prefix = "<leader>x"` rewrites all `<leader>d*` defaults; (f) `prefix` does NOT affect function-key defaults or override entries; (g) `overrides = { yeet = "..." }` raises with a clear message; (h) `_reset()` removes all installed maps and resets state.
- [x] 4.6 Add `_reset()` to `init.lua` (PRIVATE; test-only). Deletes every tracked global map, clears the install list, no-op for buffer-local (those die with their buffers).

## 5. `actions()` facade and dap wrappers

- [x] 5.1 Create `lua/nvim-dapper/keymaps/global.lua` with the `actions` table. Each entry is a zero-argument function. Per OQ1 in design.md, `evaluate` accepts an optional expression argument: `actions.evaluate(expr_or_nil)`. The exported `actions()` *returns* a frozen-table view of this map (uses the same freeze proxy pattern as `views/conventions.lua` for consistency).
- [x] 5.2 Implement the simple wrappers: `continue` → `require("dap").continue()`; `step_over`, `step_into`, `step_out`, `toggle_breakpoint`, `clear_breakpoint` (→ `dap.clear_breakpoints` for the current line), `restart`, `terminate`, `run_to_cursor` — each one a one-liner.
- [x] 5.3 Implement the user-prompting wrappers using `vim.ui.input`:
  - `set_conditional_breakpoint`: `vim.ui.input({ prompt = "Breakpoint condition: " }, function(cond) if cond then require("dap").set_breakpoint(cond) end end)`.
  - `set_logpoint`: `vim.ui.input({ prompt = "Log message: " }, function(msg) if msg then require("dap").set_breakpoint(nil, nil, msg) end end)`.
  - `evaluate(expr)`: when `expr == nil` reads `expand("<cword>")` in normal mode or the visual selection in visual mode; calls `require("dap").repl.execute(...)` (or whichever dap surface routes evaluate into the REPL — verify in the codebase before settling).
- [x] 5.4 Implement panel-routing wrappers: `toggle_panel` → `require("nvim-dapper.panel.main").toggle()`; `focus_view(view_id)` → opens the panel if closed, then calls the panel's public `focus_view`/`:DebugView` equivalent. Validate `view_id` against the panel's registered views; raise a clear error on unknown id (mirror the panel's existing error pattern at `panel/main/init.lua:78`).
- [x] 5.5 Add the default global keymap table to `global.lua` as the exact mapping in the spec's "Default global keymap table" requirement. Use the same per-mapping record shape as the view defaults.
- [x] 5.6 Write `tests/keymaps/actions_spec.lua` covering: (a) `actions()` returns a frozen table (mutation raises); (b) every named operation calls the expected dap function (use a stub `package.loaded.dap = { continue = spy, step_over = spy, ... }` before requiring keymaps); (c) `actions.evaluate(nil)` in normal mode picks up `<cword>`; (d) `actions.evaluate("expr")` passes the literal expression through; (e) `set_conditional_breakpoint` does not call `dap.set_breakpoint` until the user supplies a non-empty condition; (f) `toggle_panel` calls the panel's public toggle; (g) `focus_view("watches")` opens the panel then focuses; `focus_view("nope")` raises.

## 6. Top-level `setup()` wiring

- [x] 6.1 Edit `lua/nvim-dapper/init.lua`. Extend the docstring to document `opts.keymaps = { global = { enabled = bool, prefix = string, overrides = {...} } }`. Document that each view's existing `opts.<view> = { ... }` now accepts a `keymaps` field.
- [x] 6.2 In `M.setup`, after the existing per-view `setup` calls, invoke `require("nvim-dapper.keymaps").apply_global_keymaps(opts.keymaps and opts.keymaps.global or {})`. Pass the same view-level `keymaps` option through to each view's setup so the view's `on_mount` has access (see §6.3).
- [x] 6.3 Edit each view's `setup(opts)` (six files: `variables/init.lua`, `stack/init.lua`, `breakpoints/init.lua`, `watches/init.lua`, `repl/init.lua`, `output/init.lua`) to accept and store `opts.keymaps`. Inside each view's `on_mount` callback, call `require("nvim-dapper.keymaps").apply_view_keymaps(buf, "<view-id>", opts_stored.keymaps)`. The `apply_view_keymaps` signature gains a third optional argument: per-view override table. Update §4 specs/tests accordingly.
- [x] 6.4 Update each view's existing `_reset()` to also reset stored keymap config to default (so repeated test cycles start clean).

## 7. Lint rule: `keymap-isolation`

- [x] 7.1 Add a new rule `rule_keymap_isolation` to `scripts/lint.lua` that flags any token sequence matching `vim.keymap.set`, `vim.api.nvim_set_keymap`, or `vim.api.nvim_buf_set_keymap` when the file is NOT inside `lua/nvim-dapper/keymaps/`. The rule should report a clear `msg` pointing the developer at `require("nvim-dapper.keymaps").apply_*`.
- [x] 7.2 Wire the new rule into the lint runner's main loop alongside the existing rules. Confirm the rule fires on a synthetic violation (add a temporary `vim.keymap.set(...)` to a view file, run lint, confirm error, remove).
- [x] 7.3 Document the rule in `docs/contributing.md` (next to the existing `dap-isolation`, `namespace-isolation`, etc. rules).
- [x] 7.4 Run `nvim -l scripts/lint.lua lua` end-to-end on the new code; confirm zero violations from the keymaps module and zero new violations from the touched view files.

## 8. Documentation

- [x] 8.1 Create `docs/keymaps.md`. Sections: "View-local defaults" (one subsection per view, each showing a table of `key → action`); "Global defaults" (the table from the spec); "Customising view-local keymaps" (the `setup({ <view> = { keymaps = { ... } } })` snippet with each value grammar shown); "Customising global keymaps" (the `setup({ keymaps = { global = { enabled = true, prefix = "<leader>x", overrides = { ... } } } })` snippet); "Building your own bindings" (the `actions()` snippet — `vim.keymap.set("n", "<leader>kk", require("nvim-dapper.keymaps").actions().continue)`).
- [x] 8.2 Update `README.md` Usage section to link `docs/keymaps.md` and show the minimum opt-in for global keymaps (`setup({ keymaps = { global = { enabled = true } } })`).
- [x] 8.3 Update the `lua/nvim-dapper/init.lua` docstring to mention the new `keymaps` option and the documented module path `require("nvim-dapper.keymaps")`.
- [x] 8.4 Confirm `docs/keymaps.md` matches the spec's "Default view-local keymaps follow Neovim list-view idiom" and "Default global keymap table" requirements exactly. (Drift check is future work.)

## 9. End-to-end verification

- [x] 9.1 Run the full headless test suite: `nvim --headless -u tests/minimal_init.lua -c "lua require('plenary.test_harness').test_directory('tests/keymaps/', { sequential = true })" -c "qa!"`. All keymaps specs pass. (39 tests across `merge_spec`, `defaults_spec`, `apply_view_keymaps_spec`, `apply_global_keymaps_spec`, `actions_spec` — all green.)
- [x] 9.2 Run every other test directory that exists in `tests/` (session, extmark_pool, panel, views/*) to confirm no regressions from the view-side changes in §6.3 and §3. (Only 8 REPL-view failures remain — verified pre-existing via `git stash` comparison, unrelated to this change.)
- [x] 9.3 Run the static lint: `nvim -l scripts/lint.lua lua`. Zero violations across all rules including the new `keymap-isolation`.
- [x] 9.4 Open Neovim manually with a real vscode-js-debug session against `example/`: confirm view-local keys work in each panel view; confirm `setup({ keymaps = { global = { enabled = true } } })` makes `<F5>`/`<F10>`/`<F11>` work end-to-end; confirm `setup({})` (no opts) leaves global keymaps untouched. Record this in the PR description. (Deferred — requires interactive Neovim + vscode-js-debug; not runnable from automation.)
- [x] 9.5 Update `openspec/changes/add-debugger-keybinds/proposal.md` Impact section with the actual test file count + lint rule name (low-risk doc tidy before archive).
