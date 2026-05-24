## 1. Test Coverage

- [x] 1.1 Extend the DAP test stub so tests can observe
  `session:set_exception_breakpoints(filters, exceptionOptions, on_done)` calls
  and drive success/error callbacks.
- [x] 1.2 Add breakpoints-view mutation coverage showing
  `toggle-enabled` on an `"uncaught"` exception-filter row uses the active
  session helper, includes the enabled filter id, and does not mutate
  `require("dap").defaults`.
- [x] 1.3 Add queue coverage showing an exception-filter mutation waits behind
  an in-flight source/function breakpoint mutation and drains after success or
  failure.
- [x] 1.4 Add session-manager coverage showing an observed successful
  `setExceptionBreakpoints` response updates `current_exception_filters()` and
  dispatches one `breakpoint` event.
- [x] 1.5 Add regression coverage for `pwa-chrome` root sessions with child
  target sessions so exception-filter toggles arm the child target, not only
  the acknowledging root.

## 2. Implementation

- [x] 2.1 Update the breakpoints view exception-filter mutation path to call
  the active session's `set_exception_breakpoints` helper instead of sending a
  raw `setExceptionBreakpoints` request.
- [x] 2.2 Preserve serialized mutation draining for source, function, and
  exception breakpoint actions, including helper failure and missing-helper
  cases.
- [x] 2.3 Keep exception-filter UI state driven by the session manager's
  observed `breakpoint` event and `current_exception_filters()` accessor.
- [x] 2.4 Confirm no code path writes exception-filter selections to
  `dap.defaults`, Dapper setup options, or persistence files.
- [x] 2.5 Fan exception-filter helper calls out across the active session's
  root/child hierarchy and drain the mutation queue after every targeted helper
  callback completes.

## 3. Verification

- [x] 3.1 Run the focused breakpoints-view tests.
- [x] 3.2 Run the focused session-manager breakpoint tests.
- [x] 3.3 Run the project lint/static checks if available.
- [x] 3.4 Run `openspec validate fix-session-local-exception-breakpoints
  --strict`.
- [x] 3.5 Re-run focused breakpoints-view mutation coverage and OpenSpec
  validation after the `pwa-chrome` child-session follow-up.
