## Why

Today the panel ships two adjacent debugger views — `output` (program stdout/stderr/console/telemetry) and `repl` (interactive `evaluate` transcript) — and the user must context-switch between them to follow what the program is doing and what they typed into the REPL. The two streams are causally interleaved (you `console.log("x")`, then ask the REPL `x.foo`), but rendered in separate buffers with separate scroll positions. This violates the "debugger UI must be excellent on its own" identity in `project.md` §2.1: a user with AI disabled is paying ergonomic cost for an artificial separation. We are merging them into a single `console` view that renders both streams chronologically in one scroll region, with a category pill distinguishing the source, and a prompt pinned at the last line. The prompt's REPL semantics (history, expand-on-`variablesReference > 0`, retry, paged children) are preserved verbatim.

## What Changes

- **NEW**: A `console` view, registered with the main panel at `id = "console"`, `name = "Console"`. It owns subscriber id `"console-view"` and a single extmark namespace `"console-view"` from the central pool.
- **NEW**: One chronological transcript region containing two kinds of entries — *output entries* (one per DAP `OUTPUT` event sub-line; rendered with the existing `[out]`/`[err]`/`[con]`/`[tel]` virtual-text pills) and *repl entries* (echoed-expression line + value or expandable subtree, with the existing `> ` glyph). Entries are appended in event-arrival order; no per-stream sub-section.
- **NEW**: A prompt region at the last line, always present. Disabled placeholders (`> (session running)`, `> (no active session)`) when submit is not allowed; active `> ` glyph otherwise. The disabled prompt does NOT disappear — it remains pinned so output continues to scroll above it predictably.
- **NEW**: `clear-console` named action (replaces `clear-output` and `clear-transcript`) discards every entry in one shot. History ring buffer is preserved.
- **PRESERVED VERBATIM** from `repl-view`: submission semantics (`evaluate` with `context = "repl"`, captured frameId, accessor-gated pre-checks), per-entry loading placeholder, error rows with retry, `variablesReference > 0` expand/collapse re-using variables-view groups and `load-more` paging, history ring buffer (recall-previous / recall-next), single-in-flight DAP request queue, generation-counter staleness contract (with `clear-console` as a bump event).
- **PRESERVED VERBATIM** from `output-view`: `OUTPUT` event handling with `show_categories` gating, multi-line splitting, category pill virtual-text prefixes via `DapperOutputStdout`/`DapperOutputStderr`/`DapperOutputConsole`/`DapperOutputTelemetry`, `clear_on_terminate` semantics (now applied to the merged entry list).
- **BREAKING**: `output` and `repl` are removed from `panel.list_views()`. View ids `"output"` and `"repl"`, view names `"Output"` and `"REPL"`, subscriber ids `"output-view"` and `"repl-view"`, and extmark concern names `"output-view"` and `"repl-view"` are released. Their named actions (`clear-output`, `clear-transcript`) and view-source directories are removed.
- **BREAKING**: `add-debugger-keybinds` keymap targets that referenced view ids `"output"` or `"repl"`, or the actions `clear-output` / `clear-transcript`, must be retargeted to `"console"` / `clear-console`. All other action names (`submit`, `recall-previous`, `recall-next`, `expand`, `collapse`, `expand-all-children`, `collapse-all-children`, `jump-to-source`, `retry`, `load-more`) are preserved on the new view.
- **CONFIG**: `setup(opts)` on the console view accepts the union of today's two configs — `max_entries` (default 500, replacing `max_lines = 1000` and `max_transcript_entries = 500` with a single transcript-entry bound), `clear_on_terminate` (default false), `debounce_ms` (default 16), `show_categories` (default `{ stdout=true, stderr=true, console=true, telemetry=false }`), `page_size` (default 100), `history_size` (default 100). Unknown keys raise.

## Capabilities

### New Capabilities
- `console-view`: a single panel view that renders DAP `OUTPUT` events and `evaluate`-driven REPL transcript entries in one chronological scroll region, with a pinned prompt at the last line. Composes the existing variables-view type-aware highlight family for value rendering, the existing `DapperOutput*` family for category pills, and the existing view-conventions fetch policy / staleness contract / jump-to-source contract. Reserves view id `"console"`, subscriber id `"console-view"`, extmark concern `"console-view"`, filetype `"dapper-console"`.

### Modified Capabilities
- `output-view`: every requirement is REMOVED. The capability is retired in favour of `console-view`. View id `"output"`, subscriber id `"output-view"`, extmark concern `"output-view"`, filetype `"dapper-output"`, and the `clear-output` action are released.
- `repl-view`: every requirement is REMOVED. The capability is retired in favour of `console-view`. View id `"repl"`, subscriber id `"repl-view"`, extmark concern `"repl-view"`, filetype `"dapper-repl"`, and the `clear-transcript` action are released.
- `debugger-keybinds`: keymaps previously dispatching `clear-output` on view `"output"` and `clear-transcript` on view `"repl"` MUST be retargeted to `clear-console` on view `"console"`. All other REPL/output action keymaps MUST be retargeted to the `"console"` view id without renaming the action.

## Impact

- **Code removed**: `lua/nvim-dapper/views/output/` (init.lua, placement.lua, fetch.lua, tree.lua) and `lua/nvim-dapper/views/repl/` (init.lua, prompt.lua, tree.lua, fetch.lua).
- **Code added**: `lua/nvim-dapper/views/console/` (init.lua, prompt.lua, tree.lua, fetch.lua, entries.lua — entries.lua is the new chronological-entry-store module that holds the union timeline).
- **Code modified**: `lua/nvim-dapper/init.lua` (replace `views.output.setup` and `views.repl.setup` with `views.console.setup`); `lua/nvim-dapper/keymaps/` (retarget keymaps per the keybinds capability delta).
- **Tests removed**: `tests/views/output/`, `tests/views/repl/` (replaced by `tests/views/console/`).
- **Specs removed**: `openspec/specs/output-view/spec.md`, `openspec/specs/repl-view/spec.md` (after archive, the empty-deltas leave behind retired capability directories that the archive command tombstones).
- **Specs added**: `openspec/specs/console-view/spec.md`.
- **User-visible**: `:DapperPanel` now shows a single "Console" tab in cycle order where there were two; existing user configs that pass `{ output = {...}, repl = {...} }` to `setup` MUST be migrated to `{ console = {...} }` (migration is a hard cut — no compatibility shim per the "don't add backwards-compatibility hacks" rule).
- **Out of scope**: a configuration knob to restore the split views; persisted history; per-stream filtering of the merged timeline (today's `show_categories` still gates which OUTPUT events are appended at all, but there is no post-hoc UI filter).
