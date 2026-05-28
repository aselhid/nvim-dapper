## Context

Dapper already has a shared source-navigation helper and an opt-in
`nvim-dap` `switchbuf` function. Those pieces prevent the most visible panel
clobbering case, but they still assume that any non-Dapper window is safe to
reuse and that a DAP source can be opened from a plain local path.

That assumption is weak for real debug layouts. Users can have REPL, terminal,
quickfix, help, nofile scratch, and unnamed windows in the same tab as Dapper.
DAP sources can also be session-scoped `sourceReference` entries, URI paths,
or generated source-map buffers. `nvim-dap` also supports adapter-scoped
defaults, so replacing only `dap.defaults.fallback.switchbuf` does not
guarantee that Dapper-managed targeting is active for every session type.

## Goals / Non-Goals

**Goals:**

- Make fallback source-window selection reuse only real editing/source windows.
- Preserve Dapper panel buffers and other special debug/helper windows.
- Route explicit view `jump-to-source` through DAP-aware source handling.
- Keep source-reference buffers isolated by DAP session.
- Make managed stopped-frame targeting effective for fallback and
  adapter-scoped `nvim-dap` defaults.
- Make opt-in setup robust when `dap` becomes requireable after
  `nvim-dapper.setup()`.
- Reinstall default highlight links after colorscheme reloads without
  overriding user relinks.

**Non-Goals:**

- Do not change DAP protocol requests other than source retrieval needed for
  `sourceReference` display.
- Do not introduce a new source viewer UI.
- Do not change default `setup({})` behavior.
- Do not make Dapper own every possible user-defined `switchbuf` policy when
  Dapper-managed targeting is disabled.

## Decisions

1. Split source eligibility into "can display source" and "can be replaced".

   The existing filetype/panel checks stay as a floor. A reusable fallback
   target must also have normal editing buffer characteristics: valid current
   tabpage window, not a Dapper/main-panel window, empty `buftype`, and a named
   buffer or a recognized DAP source buffer. This rejects REPL, terminal,
   quickfix, help, prompt, nofile scratch, and unnamed buffers during fallback
   scans.

   Alternative considered: keep broad eligibility and add deny-list checks only
   for known `dap-repl` and terminal filetypes. Rejected because new helper
   windows would keep appearing as edge cases.

2. Introduce a DAP-aware source-location helper.

   Add a source-navigation entry point that accepts a location record rather
   than only `path, line, column`. The record carries `source`, `line`,
   `column`, and optionally the DAP session. For local paths and URIs, the
   helper normalizes to the appropriate buffer. For `sourceReference > 0`, the
   helper requires session context, uses a session-scoped buffer identity, and
   obtains content through the DAP source request path.

   Alternative considered: keep `open_source(path, ...)` and require each view
   to handle DAP source references itself. Rejected because it would duplicate
   subtle session-scoped behavior across variables, watches, stack,
   breakpoints, and console.

3. Keep backward-compatible wrappers for path-only call sites.

   `open_source(target, panel_win, path, line, column)` may remain as a wrapper
   around the new location helper for source locations that are definitely local
   paths. Existing tests can migrate incrementally while richer call sites move
   to the location record.

   Alternative considered: remove the path-only helper immediately. Rejected
   because that creates unnecessary churn for call sites that only ever open
   source breakpoints with local paths.

4. Manage adapter-scoped switchbuf values lazily and reversibly.

   When enabled, Dapper installs the managed function for fallback defaults and
   for any existing adapter-specific defaults that define their own
   `switchbuf`. It also registers a lightweight `dap.listeners.on_session`
   hook that applies the managed policy for the session's config type before
   stopped-frame jumps can use adapter-scoped defaults. Each replaced value is
   recorded by scope and restored on disable only if it is still the Dapper
   managed value.

   Alternative considered: mutate the metatable on `dap.defaults` to intercept
   future adapter default tables. Rejected because it couples Dapper to
   nvim-dap internals more tightly than needed.

5. Defer setup until `dap` is available.

   If managed targeting is enabled before `dap` can be required, the module
   records pending intent and registers a bounded retry surface using scheduled
   callbacks and low-cost editor events. Once `dap` is available, installation
   proceeds normally and the retry surface is removed. Disabling the option
   clears any pending retry.

   Alternative considered: keep the current warning-only behavior. Rejected
   because lazy-loaded plugin setups can make the option non-deterministic.

6. Recover visibly if the managed switchbuf path fails.

   The managed `switchbuf` must not let nvim-dap believe a jump succeeded while
   no source is visible. On error, it notifies and then attempts a deterministic
   fallback: reuse a valid target if possible, otherwise open a split for the
   requested buffer when the buffer is valid. If a prior user function is
   available for the relevant scope, it may be tried before the final split.

   Alternative considered: rethrow the error. Rejected because nvim-dap invokes
   custom `switchbuf` functions as full-control callbacks and does not provide
   another fallback after the function returns or errors.

7. Reapply highlight default links on colorscheme changes.

   The conventions module should register a `ColorScheme` autocmd that reruns
   the same `hi default link` loop. The `default` modifier preserves explicit
   user relinks, so the autocmd repairs cleared groups without clobbering
   configured highlights.

   Alternative considered: expose only `_reset()` for users. Rejected because
   colorscheme reloads are normal runtime events, not test-only state resets.

## Risks / Trade-offs

- Stricter source-window eligibility may stop reusing an unnamed buffer a user
  expected to be replaced. Mitigation: when no reusable source window exists,
  Dapper still opens a split rather than failing.
- DAP source-reference support needs session context from view rows. Mitigation:
  migrate call sites incrementally and keep path-only wrappers for existing
  local-path flows.
- Adapter-scoped switchbuf management touches nvim-dap defaults. Mitigation:
  record and restore only values Dapper replaced, and cover fallback plus
  session config type rather than mutating the defaults metatable.
- Retrying setup before `dap` loads can create background work. Mitigation:
  keep retries bounded and unregister all retry hooks after install or disable.

## Migration Plan

1. Add failing tests for strict fallback eligibility, DAP source forms,
   adapter-scoped switchbuf, delayed `dap` load, failure recovery, and
   colorscheme highlight reinstall.
2. Extend source-navigation with strict reusable-window checks and the
   DAP-aware location entry point.
3. Update view `jump-to-source` handlers to pass source records and session
   context where available.
4. Extend stopped-source targeting setup, scope recording, restore, delayed
   install, and failure fallback.
5. Add the `ColorScheme` reinstall autocmd in conventions.
6. Run the targeted view/source-navigation tests, stopped-source tests, and
   lint checks.

Rollback is disabling `stopped_frame_source_targeting` for stopped-frame
management; source-navigation and highlight changes are internal behavior
hardening and should remain backward compatible.

## Open Questions

- Should DAP source-reference buffers be implemented by calling the existing
  nvim-dap session source request directly, or by reusing an existing nvim-dap
  buffer when one already exists and only issuing a request on cache miss?
- Should documentation expose adapter-scoped switchbuf restoration details, or
  only state that managed targeting applies to fallback and active session
  adapter scopes while enabled?
