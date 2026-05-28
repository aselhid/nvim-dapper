## 1. Regression Tests

- [x] 1.1 Add source-navigation fallback tests proving `dap-repl`, terminal,
  help/quickfix/nofile, and unnamed scratch windows are not selected when a
  real editing source window exists.
- [x] 1.2 Add source-navigation fallback tests proving a new split is opened
  when only special helper windows or unnamed scratch windows are available.
- [x] 1.3 Add DAP source-form tests for URI paths, positive
  `sourceReference`, missing session context, and same sourceReference values
  from different sessions.
- [x] 1.4 Add stopped-source targeting tests for adapter-specific
  `dap.defaults.<type>.switchbuf` installation and restoration.
- [x] 1.5 Add stopped-source targeting tests for setup before `dap` is
  requireable and later installation once `dap` becomes available.
- [x] 1.6 Add stopped-source targeting tests proving managed switchbuf failures
  warn and still display a valid requested buffer without replacing panel or
  helper windows.
- [x] 1.7 Add conventions tests proving a `ColorScheme` event restores cleared
  default links and preserves a colorscheme/user relink.

## 2. Source Navigation Implementation

- [x] 2.1 Tighten reusable source-window eligibility in
  `lua/nvim-dapper/views/source_navigation.lua` to reject special buffers and
  unnamed scratch buffers while preserving Dapper/main-panel rejection.
- [x] 2.2 Add a DAP-aware source-location helper that accepts source, line,
  column, and optional session context.
- [x] 2.3 Implement URI source-path handling through Neovim URI buffers instead
  of raw `:edit` on the URI string.
- [x] 2.4 Implement positive `sourceReference` handling with session-scoped
  buffer identities and DAP source retrieval.
- [x] 2.5 Keep the existing path-only `open_source` call shape as a
  backward-compatible wrapper for local-file source locations.
- [x] 2.6 Update variables, watches, stack, breakpoints, and console
  `jump-to-source` callers to pass DAP source records and session context where
  available.

## 3. Stopped-Source Targeting Implementation

- [x] 3.1 Track replaced switchbuf values by scope so fallback and
  adapter-specific defaults can be restored independently.
- [x] 3.2 Apply the managed switchbuf policy to fallback defaults and to
  adapter-specific defaults for active/new session config types while enabled.
- [x] 3.3 Register and clear the needed `dap.listeners.on_session` hook for
  lazy adapter-scope application.
- [x] 3.4 Add pending-install state and bounded retry hooks for the case where
  Dapper setup runs before `dap` can be required.
- [x] 3.5 Clear pending install state and restore managed scopes when the option
  is disabled.
- [x] 3.6 Add deterministic recovery in `switchbuf` error handling so a valid
  requested source buffer is still displayed in an eligible target or split.

## 4. View Conventions Implementation

- [x] 4.1 Register an idempotent `ColorScheme` autocmd from
  `lua/nvim-dapper/views/conventions.lua` that reruns the default-link install.
- [x] 4.2 Ensure the colorscheme reinstall path uses `hi default link` and does
  not override explicit user or colorscheme relinks.
- [x] 4.3 Keep `_reset()` behavior compatible with existing tests while also
  resetting any conventions-owned autocmd state.

## 5. Documentation And Verification

- [x] 5.1 Update README/docs text for managed stopped-frame targeting to mention
  adapter-scoped switchbuf handling and delayed `dap` load behavior.
- [x] 5.2 Run targeted tests for source navigation, stopped-source targeting,
  and view conventions.
- [x] 5.3 Run repository Lua lint/static checks.
- [x] 5.4 Run OpenSpec validation/status checks for
  `harden-source-navigation-targeting`.
