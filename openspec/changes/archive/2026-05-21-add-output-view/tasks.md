## 1. Scaffolding & lint surface

- [x] 1.1 Create `lua/nvim-dapper/views/output/` with three files:
  `init.lua` (panel registration, lifecycle, named-action registry),
  `fetch.lua` (in-memory state: entries array, append/clear/trim),
  `tree.lua` (render the buffer from state).
- [x] 1.2 Create `tests/views/output/` test directory with a shared
  reload helper `tests/helpers/reload_output.lua` (mirrors the pattern
  of `reload_repl.lua` etc.).
- [x] 1.3 Add the output-view lint rules to the existing
  `scripts/lint.lua` CI pass: ban `nvim_create_namespace`,
  `nvim_open_win`, `nvim_create_buf`, `nvim_win_set_buf`,
  `vim.keymap.set`, `nvim_buf_set_keymap`, `nvim_set_keymap`,
  `:split`, `:vsplit` inside `lua/nvim-dapper/views/output/`.
- [x] 1.4 Add a `docs/contributing.md` entry reserving subscriber id
  `"output-view"`, extmark concern `"output-view"`, filetype
  `dapper-output`, and the named action names (`jump-to-source`,
  `clear-output`).

## 2. State module (fetch.lua)

- [x] 2.1 Implement the entries array and mutation helpers in
  `fetch.lua`: `append(entry)` (splits multi-line text on `\n`,
  trims oldest when count exceeds `max_lines`), `clear()` (empties
  the array), `snapshot()` (returns a shallow copy of the array for
  the renderer), `_inject(deps)` and `_reset()` (test hooks).
- [x] 2.2 Implement the `debounce_ms` render-request mechanism: after
  `append`, schedule a `vim.schedule`-based callback that calls the
  injected panel re-render, coalescing multiple same-tick appends
  into a single redraw.
- [x] 2.3 Test (`scaffold_spec`): `setup({})` reaches `setup` without
  error; no buffer or namespace is created; `panel.list_views()`
  contains `"output"`.
- [x] 2.4 Test (`fetch_spec`): `fetch.append` splits newline-embedded
  text into multiple entries; entries beyond `max_lines` are trimmed
  from the front; `fetch.clear` empties the list; `fetch.snapshot`
  returns a copy (mutations to the copy do not affect internal state).

## 3. Named-action surface

- [x] 3.1 Implement `view.action(name, handler)` and
  `view.dispatch(name, ctx, node)` in `init.lua` (same pattern as
  repl-view).
- [x] 3.2 Register the two named actions at module setup:
  `jump-to-source` and `clear-output`.
- [x] 3.3 Test (`actions_spec`): `view.list_actions()` returns exactly
  `{"clear-output", "jump-to-source"}` (sorted) after `setup({})`.
- [x] 3.4 Test (`actions_spec`): dispatching an unknown action raises a
  clear error message.
- [x] 3.5 Test (`actions_spec`): the view installs zero keymaps after
  mount and focus.

## 4. Panel registration & lifecycle

- [x] 4.1 Register the view with `panel.register_view` in `init.setup`:
  `id = "output"`, `name = "Output"`, all five lifecycle callbacks
  (`on_mount`, `on_unmount`, `on_focus`, `on_blur`,
  `on_session_event`).
- [x] 4.2 Implement `on_mount`: request the extmark namespace from the
  pool (`concern("output-view")`), call `pool.track(ns, buf)`,
  inject deps into `fetch`, subscribe to the session manager under
  `"output-view"`, set buffer options (`buftype = "nofile"`,
  `bufhidden = "hide"`, `swapfile = false`, `filetype = "dapper-output"`,
  `modifiable = false`), and run the initial render.
- [x] 4.3 Implement `on_unmount`: unsubscribe from the session manager,
  call `pool.clear("output-view")`, clear the namespace and buffer
  references.
- [x] 4.4 Implement `on_focus`: record the previous window as
  `source_win_candidate` (same pattern as repl-view).
- [x] 4.5 Implement `on_blur`: no-op (output view has no prompt state
  to preserve).
- [x] 4.6 Define highlight groups at module setup via
  `vim.api.nvim_set_hl(0, name, { default = true, link = fallback })`
  for all four `DapperOutput*` groups.
- [x] 4.7 Test (`lifecycle_spec`): first mount subscribes under
  `"output-view"`; unmount unsubscribes; re-mount re-subscribes.
- [x] 4.8 Test (`lifecycle_spec`): first mount calls
  `extmark_pool.concern("output-view")` exactly once; no namespace
  created on setup.
- [x] 4.9 Test (`lifecycle_spec`): highlight groups exist after `setup({})`.

## 5. Session-event handler

- [x] 5.1 Implement `on_session_event(event)` in `init.lua`: ignore
  events whose `kind ~= events.OUTPUT`; check `show_categories` and
  skip if the category is disabled; delegate to `fetch.append` with
  `{ category, text, source, line, column }` extracted from the
  event's `data` body (per `body.category`, `body.output`,
  `body.source`, `body.line`, `body.column`).
- [x] 5.2 Handle `SESSION_TERMINATED` event: when
  `clear_on_terminate = true`, call `fetch.clear()` and trigger a
  re-render showing the empty state.
- [x] 5.3 Test (`session_events_spec`): an `OUTPUT` event with an
  enabled category appends one entry and triggers a render call.
- [x] 5.4 Test (`session_events_spec`): an `OUTPUT` event with a
  disabled category (`telemetry` by default) is ignored.
- [x] 5.5 Test (`session_events_spec`): a multi-line `output` field
  produces multiple entries.
- [x] 5.6 Test (`session_events_spec`): `SESSION_TERMINATED` with
  `clear_on_terminate = true` clears entries; with `false` (default)
  entries are preserved.

## 6. Rendering & tree

- [x] 6.1 Implement `tree.render(buf, ns, entries, config)` in
  `tree.lua`: set `modifiable = true`, replace all buffer lines with
  one line per entry (raw `text`), set extmarks for the category
  pill (`virt_text`, `virt_text_pos = "inline"` prepended), restore
  `modifiable = false`. When `entries` is empty, render the
  conventions `empty_states.no-session` or a view-specific
  `"No output."` line.
- [x] 6.2 Implement `tree.transcript_lines(entries)` returning the
  total rendered line count (used by jump-to-source to map row → entry
  index).
- [x] 6.3 Implement `tree.entry_at_line(entries, row)` returning the
  entry table for a given 1-based buffer line number.
- [x] 6.4 Test (`rendering_spec`): render with two entries produces
  exactly two buffer lines; `nvim_buf_get_lines` returns the raw
  text without prefix.
- [x] 6.5 Test (`rendering_spec`): extmarks on line 1 include a
  `virt_text` tuple matching `{"[out] ", "DapperOutputStdout"}` for
  a stdout entry.
- [x] 6.6 Test (`rendering_spec`): render with empty entries shows the
  empty-state line.
- [x] 6.7 Test (`rendering_spec`): buffer `modifiable` is `false` after
  render completes.

## 7. Named-action implementations

- [x] 7.1 Implement `jump-to-source` handler: resolve the entry at the
  current cursor row via `tree.entry_at_line`; if the entry has a
  source path, open the file in `source_win_candidate` (falling back
  to the first non-panel window on the tabpage) and position the
  cursor; if no source, call `vim.notify` with `INFO`.
- [x] 7.2 Implement `clear-output` handler: call `fetch.clear()` and
  re-render the buffer to the empty state.
- [x] 7.3 Test (`actions_spec`): `jump-to-source` on an entry with a
  source path opens the correct file at the correct line in the
  target window.
- [x] 7.4 Test (`actions_spec`): `jump-to-source` on an entry without a
  source path calls `vim.notify` with `INFO` and does not raise.
- [x] 7.5 Test (`actions_spec`): `clear-output` empties the entry list
  and re-renders the buffer to the empty state.

## 8. Configuration & reset hook

- [x] 8.1 Implement `validate_and_apply_opts(opts)` in `init.lua`:
  accept `max_lines`, `clear_on_terminate`, `debounce_ms`,
  `show_categories`; reject unknown keys; validate types and ranges;
  apply to the module-local `config` table.
- [x] 8.2 Expose `M.config()` returning a deep copy of the active
  configuration.
- [x] 8.3 Implement `M._reset()` (test-only): unsubscribes, clears
  pool and namespace, resets `fetch`, clears action registry, resets
  `registered` flag, restores config defaults.
- [x] 8.4 Test (`config_spec`): `setup({ max_lines = 50 })` sets
  `config().max_lines == 50`.
- [x] 8.5 Test (`config_spec`): `setup({ unknown = true })` raises an
  error naming the unknown key.
- [x] 8.6 Test (`config_spec`): `setup({ max_lines = 0 })` raises an
  error.
- [x] 8.7 Test (`config_spec`): `setup({})` twice does NOT register a
  second view (idempotent).

## 9. Integration & end-to-end

- [x] 9.1 Test (`integration_spec`): full mount → OUTPUT event → render
  → unmount → re-mount cycle verifies entries survive unmount/remount
  (since `clear_on_terminate = false` and state lives in `fetch.lua`
  module-level).
- [x] 9.2 Test (`integration_spec`): `max_lines = 3` with 5 appended
  events results in 3 buffer lines after render.
- [x] 9.3 Test (`integration_spec`): `show_categories.stderr = false`
  — `OUTPUT` events with `reason = "stderr"` are never rendered.
