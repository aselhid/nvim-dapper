## Why

The plugin has no dedicated panel view for DAP output events (`stdout`, `stderr`, `console`, `telemetry`). Users currently have to rely on nvim-dap's own floating log window or manually inspect `:DapMessages`, which is not integrated with the panel and disappears between sessions.

## What Changes

- Add a new panel view (`id = "output"`, `name = "Output"`) that subscribes to `OUTPUT` session events and renders them as an append-only, categorised log.
- Each output line is displayed with a category prefix (`[out]`, `[err]`, `[con]`, `[tel]`) rendered via extmarks so the buffer text stays clean.
- Lines that carry a DAP source location support `jump-to-source`.
- An optional `clear_on_terminate` config key (default `false`) purges the log when the session ends.
- A `clear-output` named action flushes the log on demand.
- Category visibility is user-configurable: each category can be individually suppressed via `show_categories`.

## Capabilities

### New Capabilities

- `output-view`: Read-only panel view that appends DAP `OUTPUT` events and renders them with per-category highlights and jump-to-source support.

### Modified Capabilities

<!-- none -->

## Impact

- New files: `lua/nvim-dapper/views/output/init.lua`, `lua/nvim-dapper/views/output/fetch.lua`, `lua/nvim-dapper/views/output/tree.lua`
- New tests: `tests/views/output/`
- No changes to existing views, session manager, or extmark pool API.
- Depends on `nvim-dapper.views.conventions`, `nvim-dapper.extmark_pool`, `nvim-dapper.panel.main`, and `nvim-dapper.session`.
