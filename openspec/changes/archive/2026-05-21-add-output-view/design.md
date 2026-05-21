## Context

The plugin's session manager already dispatches `OUTPUT` events (kind `"output"`) to all subscribers whenever nvim-dap fires `event_output`. Each event carries a `reason` (DAP category: `"stdout"`, `"stderr"`, `"console"`, `"telemetry"`) and a `text` string, plus an optional source location. No existing view consumes these events; they are silently dropped.

The panel view system (main-panel spec) supplies a stable lifecycle: `register_view → on_mount → render/on_session_event → on_unmount`. The extmark pool provides namespaced rendering. The conventions module provides shared tree/empty-state constants.

## Goals / Non-Goals

**Goals:**
- Append DAP output lines to a read-only buffer in arrival order.
- Render per-category prefixes (`[out]`, `[err]`, `[con]`, `[tel]`) as extmarks with highlight groups, keeping buffer text clean.
- Support `jump-to-source` for lines that carry a DAP source location.
- Provide a `clear-output` action and optional `clear_on_terminate` config.
- Allow per-category suppression via `show_categories` config.
- Mirror the three-file module layout used by every other view (`init.lua`, `fetch.lua`, `tree.lua`).

**Non-Goals:**
- Interactive input / prompt (that is the REPL view's job).
- Variable tree expansion (output lines are plain text, not structured variables).
- Pagination — output lines are capped at `max_lines` (rolling drop of oldest), not lazily fetched.
- Syntax highlighting of the output text (out of scope for v1).

## Decisions

### D1 — Append-only state list with a rolling cap

State is a simple Lua array of entry tables `{ category, text, source?, line?, column? }`. When `#entries > max_lines` the oldest entries are trimmed. This avoids unbounded memory growth for long sessions and keeps rendering O(entries) without a pager.

**Alternative considered**: Lazy paging (like REPL/watches). Rejected: output lines have no fetch cost; the only risk is memory, which a rolling cap addresses at constant overhead.

### D2 — Category prefix rendered entirely as extmarks

The buffer lines contain only the raw `text` from the event. A virtual-text extmark prepends the category pill (`[out] ` etc.) in the view's extmark namespace. This keeps `:redir` / copy-paste clean and avoids polluting undo history.

**Alternative considered**: Embedding the prefix as literal buffer text. Rejected: the repl-view and conventions module deliberately avoid polluting buffer content with decoration; output-view should follow suit.

### D3 — Per-category highlight groups

Four highlight groups are defined (not created — fallbacks via `vim.fn.hlexists`):
- `DapperOutputStdout`  → links to `Normal` by default
- `DapperOutputStderr`  → links to `DiagnosticError` by default
- `DapperOutputConsole` → links to `Comment` by default
- `DapperOutputTelemetry` → links to `NonText` by default

Views apply these to the virtual-text extmark. Users can override via `vim.api.nvim_set_hl`.

**Alternative considered**: A single `DapperOutput` group with no category differentiation. Rejected: stderr vs stdout distinction is the single most common reason users look at an output pane.

### D4 — No dedicated `fetch.lua` network call

Unlike watches/stack/repl, the output view does not issue DAP requests. `fetch.lua` holds only the in-memory state (the entries array) and mutation functions (`append`, `clear`, `trim`). `on_session_event` in `init.lua` calls `fetch.append` directly. This keeps the module split consistent with other views without inventing unnecessary abstraction.

### D5 — `show_categories` config is a set, not booleans per key

```lua
show_categories = { stdout = true, stderr = true, console = true, telemetry = false }
```

A single table is easier to pass and validate than four separate boolean keys. The view skips `fetch.append` when the event's category is not in the enabled set, so suppressed categories never touch the buffer.

## Risks / Trade-offs

- **High-frequency output**: Rapidly firing output events (e.g. a tight loop printing to stdout) will queue many re-renders. Mitigation: schedule a `vim.schedule` debounce in `fetch.append` (same pattern as repl's `debounce_ms` config), so the buffer is only redrawn once per editor tick even if ten events arrive in the same callback batch.
- **Rolling drop is destructive**: Trimming oldest entries when `max_lines` is exceeded is irreversible. Mitigation: document clearly; default `max_lines = 1000` is generous for typical sessions.
- **Multi-line `text` fields**: DAP permits `body.output` to contain embedded newlines. Mitigation: `fetch.append` splits on `\n` and stores each sub-line as a separate entry (sharing the same category and source).
