## Why

Source jumps currently protect Dapper panel buffers in the common path, but the
eligibility rules and DAP source handling are still loose enough to behave
inconsistently in richer debug layouts. Multi-pane panels, REPL/terminal/helper
windows, adapter-specific `switchbuf` defaults, source-map sources, web-worker
sources, and lazy-loaded `dap` can still produce surprising or divergent source
navigation.

## What Changes

- Tighten source-window eligibility so fallback targeting only reuses real
  editing/source windows and does not replace special buffers such as REPL,
  terminal, help, quickfix, nofile, or unnamed scratch windows.
- Make view `jump-to-source` behavior understand DAP source semantics instead
  of treating every `source.path` as a local filename.
- Extend Dapper-managed stopped-frame targeting beyond the fallback
  `nvim-dap` switchbuf path when adapter-specific defaults would otherwise
  bypass the managed policy.
- Make managed stopped-frame setup resilient when `dap` is loaded after
  `nvim-dapper.setup()`.
- Add a fallback path for managed `switchbuf` failures so nvim-dap is not left
  with a swallowed warning and no visible source jump.
- Reinstall shared highlight defaults after colorscheme changes while still
  respecting user relinks.

## Capabilities

### New Capabilities

- None.

### Modified Capabilities

- `source-navigation-targeting`: Source navigation must only target real
  source/editing windows and must respect DAP source-reference and URI source
  forms.
- `dap-stopped-source-targeting`: Managed stopped-frame targeting must cover
  adapter-specific switchbuf defaults, tolerate lazy `dap` load order, and have
  a deterministic recovery path if the managed jump fails.
- `view-conventions`: Shared highlight defaults must be restorable across
  colorscheme reloads without overriding user customizations.

## Impact

- Affected implementation is expected around
  `lua/nvim-dapper/views/source_navigation.lua`,
  `lua/nvim-dapper/stopped_source_targeting.lua`, and
  `lua/nvim-dapper/views/conventions.lua`.
- View `jump-to-source` callers may need to pass richer source/session context
  to the shared helper instead of only a path string.
- Tests should add REPL/terminal/scratch-window fallback coverage,
  source-reference or URI source coverage, adapter-scoped switchbuf coverage,
  lazy `dap` setup coverage, managed-failure fallback coverage, and
  colorscheme highlight reinstallation coverage.
- No new runtime dependency is expected.
