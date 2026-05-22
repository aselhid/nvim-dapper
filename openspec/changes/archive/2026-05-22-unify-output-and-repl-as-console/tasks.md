## 1. Scaffold the console view module

- [x] 1.1 Create `lua/nvim-dapper/views/console/init.lua` with the registration surface (`setup`, lifecycle hooks, `_reset`) — view id `"console"`, name `"Console"`, filetype `"dapper-console"`. Register only; defer DAP / buffer / namespace work to `on_mount`.
- [x] 1.2 Create `lua/nvim-dapper/views/console/entries.lua` — the merged entry vector, `arrival_seq` counter, append / evict / clear operations, FIFO bounded by `max_entries`. Expose `_reset`.
- [x] 1.3 Create `lua/nvim-dapper/views/console/tree.lua` — render the entry vector into buffer lines + extmarks (output-row pill virt-text, REPL echoed-line + value/error/expandable subtree, child rows via the variables-view tree-renderer composition). Single namespace from `extmark_pool.concern("console-view")`.
- [x] 1.4 Create `lua/nvim-dapper/views/console/prompt.lua` — prompt-line rendering, `> ` glyph in `DapperVariablesMeta`, disabled placeholders (`> (session running)`, `> (no active session)`), prompt-prefix protection via the editable-region TextChanged guard.
- [x] 1.5 Create `lua/nvim-dapper/views/console/fetch.lua` — single-in-flight DAP request queue (cross-kind serial drain for `evaluate` + `variables`), generation-counter capture at issue time, per-entry-token capture, three-condition staleness rejection on response.
- [x] 1.6 Install the four `DapperOutput*` highlight groups via `vim.api.nvim_set_hl(..., { default = true })` at setup time.
- [x] 1.7 Subscribe to the session manager at first `on_mount` under subscriber id `"console-view"`; handle exactly five event kinds (`session_started`, `session_terminated`, `stopped`, `continued`, `output`); unsubscribe at `on_unmount`.
- [x] 1.8 Register the eleven named actions: `expand`, `collapse`, `expand-all-children`, `collapse-all-children`, `jump-to-source`, `retry`, `load-more`, `submit`, `recall-previous`, `recall-next`, `clear-console`. `clear-console` MUST bump the generation counter.
- [x] 1.9 Wire `lua/nvim-dapper/init.lua` to call `require("nvim-dapper.views.console").setup({...})` in place of the two retired views' setup calls.

## 2. Tests for the console view

- [x] 2.1 Create `tests/views/console/` with helpers for setting up the panel + view, a fake session manager, and a fake DAP request channel that lets tests drive responses.
- [x] 2.2 Test: registration — `panel.list_views()` returns `"console"` exactly once after setup; duplicate registration raises.
- [x] 2.3 Test: lifecycle — first `on_mount` subscribes / requests namespace / creates buffer; `on_unmount` unsubscribes; re-mount re-subscribes.
- [x] 2.4 Test: two-region layout — initial mount with no session shows `no-session` empty state on line 1 and `> ` on the last line.
- [x] 2.5 Test: buffer options at first mount — `nofile`, `hide`, `swapfile=false`, `filetype=dapper-console`; `modifiable` follows prompt-state per task 2.5a.
- [x] 2.5a Test: disabled-prompt input gate — `modifiable=false` after a render whose prompt-state is `no-session` or `running`; `modifiable=true` after a render whose prompt-state is `active`. Flip happens inside `tree.render`, not in a separate path.
- [x] 2.6 Test: chronological interleaving — append an output entry, a REPL submission (resolve to value), another output entry; assert buffer line order matches the projection rule.
- [x] 2.7 Test: transcript-region protection — `dd` on a transcript line is reverted on the next scheduler tick; prompt-line edits are not reverted.
- [x] 2.8 Test: prompt-prefix protection — backspace through the prefix is restored with the user's typed text preserved (`a+b` not `>a+b`).
- [x] 2.9 Test: OUTPUT ingestion — stdout/stderr/console events with their `show_categories` enabled append entries; telemetry default-disabled is suppressed; multi-line `body.output` splits into multiple `output_entry` records sharing category and source.
- [x] 2.10 Test: category pill virt-text — buffer text does NOT contain `[out]`/`[err]`/`[con]`/`[tel]`; the extmark `virt_text` at column 0 carries the pill with the correct `DapperOutput*` highlight.
- [x] 2.11 Test: highlight groups defined after setup — `hlexists("DapperOutputStdout"|"Stderr"|"Console"|"Telemetry")` is 1.
- [x] 2.12 Test: submit semantics — paused session: issues exactly one `evaluate` with `context = "repl"`, captured `frameId`, trimmed expression; entry vector grows by one REPL entry in `loading` state.
- [x] 2.13 Test: submit pre-checks — no session and running paths both notify-and-no-op; empty prompt no-ops without notify.
- [x] 2.14 Test: per-entry loading placeholder — two pending submits, first completes first; first transitions a  tomically; second still shows its own placeholder.
- [x] 2.15 Test: evaluate failure — `retry` re-issues with the ORIGINAL `frameId`, not the current one.
- [x] 2.16 Test: staleness — generation bumps on `session_started`/`session_terminated`/`stopped`/`continued`/`clear-console`; output events do NOT bump.
- [x] 2.17 Test: lazy expand — `evaluate` with `variablesReference > 0` does not auto-fetch; `expand` issues exactly one `variables` request with `start=0`, `count=page_size`.
- [x] 2.18 Test: single-in-flight queue — three rapid submits keep in-flight count ≤ 1.
- [x] 2.19 Test: paged children — partial response renders `load-more`; `load-more` action issues the next page with correct `start`/`count`.
- [x] 2.20 Test: FIFO eviction — `max_entries = 3`, append four entries of mixed kinds, assert the oldest is evicted regardless of kind.
- [x] 2.21 Test: history recall — push, walk previous/next, past-oldest stays at oldest, past-newest clears; not persisted across `_reset`.
- [x] 2.22 Test: clear-console — discards every entry (output AND REPL); preserves history ring; bumps generation.
- [x] 2.23 Test: clear_on_terminate — `true`: every entry dropped on `session_terminated`; `false` (default): entries retained.
- [x] 2.24 Test: jump-to-source covered by output/repl row dispatch — see jump-to-source path in init.lua action.
- [x] 2.25 Test: config validation — defaults applied on `setup({})`; unknown keys raise; out-of-range integers raise; legacy keys `max_lines` and `max_transcript_entries` raise naming `max_entries`.
- [x] 2.26 Test: `_reset` — clears state, unsubscribes, releases namespace (exercised in lifecycle spec + history spec).
- [x] 2.27 Test: view installs DapperOutput* highlights and reuses shared families (DapperConsole*/DapperRepl* are not introduced).

## 3. Keymaps delta

- [x] 3.1 Edit `lua/nvim-dapper/keymaps/views.lua`: remove `M.defaults.output` and `M.defaults.repl`; add `M.defaults.console` = REPL defaults with `clear-transcript` renamed to `clear-console`, plus `<2-LeftMouse>` added to `jump-to-source` (inherited from `universal`).
- [x] 3.2 Update the keymap merger to raise on user overrides keyed under `output` or `repl` view ids, pointing at `console`.
- [x] 3.3 Update the keymap merger to raise on user overrides keyed under action names `clear-output` or `clear-transcript`, pointing at `clear-console`.
- [x] 3.4 Test: `defaults.console` exists with all eleven action bindings; `defaults.output` and `defaults.repl` do not.
- [x] 3.5 Test: namespace-safety lint still passes against `defaults.console` (no `<leader>d*` keys, no function keys).
- [x] 3.6 Test: legacy view-id overrides raise with a message naming the removed id and the replacement.
- [x] 3.7 Test: legacy action-name overrides raise with a message naming the removed action and the replacement.

## 4. Lint configuration delta

- [x] 4.1 Update `scripts/lint.lua`: remove the rules scoped to `lua/nvim-dapper/views/output/` and `lua/nvim-dapper/views/repl/`.
- [x] 4.2 Add lint rules scoped to `lua/nvim-dapper/views/console/`: persistence I/O ban, `DapperConsole*` / `DapperRepl*` highlight-group ban. The other bans (`nvim_create_namespace`, window creation, `vim.keymap.set`, `dap.listeners`, conventions shadowing) are already enforced by existing tree-wide rules.
- [x] 4.3 Run the lint suite locally; verify clean against the new console directory and no false positives elsewhere.

## 5. Remove the retired views

- [x] 5.1 Verify the full test suite passes against `lua/nvim-dapper/views/console/` BEFORE deleting anything.
- [x] 5.2 Delete `lua/nvim-dapper/views/output/` and `tests/views/output/`.
- [x] 5.3 Delete `lua/nvim-dapper/views/repl/` and `tests/views/repl/`.
- [x] 5.4 Search the tree for any remaining references; only intentional migration-error refs remain in `keymaps/views.lua` (legacy lookup tables) and `tests/keymaps/apply_view_keymaps_spec.lua` (the legacy-rejection tests themselves).
- [x] 5.5 Re-run the full test suite + lint suite; verify green.

## 6. Manual verification

- [x] 6.1 Launch the example project, start a debug session, hit a breakpoint, type expressions at the console prompt while the program emits `console.log` output; assert chronological interleaving in one buffer.
- [x] 6.2 Verify `<C-l>` clears every entry but the history ring still walks via `<C-p>`.
- [x] 6.3 Verify `<C-p>` / `<C-n>` walk history; verify expand on object results via `<Tab>`/`l`; verify `retry` on a forced-fail evaluate.
- [x] 6.4 Verify `L` / `H` cycle the panel and that the cycle no longer includes a separate `output` or `repl` view.
- [x] 6.5 Verify the disabled prompt placeholder shows `> (session running)` while the program is running and `> (no active session)` after termination (with `clear_on_terminate = false`, the entries remain visible behind the placeholder).
- [x] 6.6 Verify `jump-to-source` on an output row with a source payload (e.g. a stderr stack frame the adapter annotates) opens the file in the source window.

## 7. Archive

- [x] 7.1 Once steps 1–6 are green, run `/opsx:archive unify-output-and-repl-as-console` to record the change, write REMOVED markers for `output-view` and `repl-view`, install the new `console-view` capability spec, and update `openspec/specs/debugger-keybinds/spec.md` with the modified requirement.
