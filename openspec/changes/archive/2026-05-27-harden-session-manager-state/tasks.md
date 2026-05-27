## 1. Regression Tests

- [x] 1.1 Add a focused-thread-exit regression proving `current_thread()` and `current_frame()` both move to the replacement stopped thread's frame.
- [x] 1.2 Add a multi-session known-frame regression proving overlapping `threadId` values do not share `focus_frame()` validation state.
- [x] 1.3 Add `continued` regressions for omitted `allThreadsContinued` and explicit `allThreadsContinued = false`.
- [x] 1.4 Add a threadless `stopped` regression proving the listener dispatches safely and does not index internal tables with nil.
- [x] 1.5 Add breakpoint/function-breakpoint/exception-filter accessor immutability regressions.
- [x] 1.6 Add child-target status regressions proving a focused `about:blank` target uses root debug-profile metadata while running/paused.
- [x] 1.7 Add a root-termination status regression proving `current_status()` reports the stopped root profile when only internal child targets remain.
- [x] 1.8 Add a panel statusline regression proving `session_terminated` refreshes the carrier from running to stopped for the root profile.
- [x] 1.9 Add a type-annotation regression or static check that `dapper.SessionEventKind` includes `breakpoint`.

## 2. Session State Implementation

- [x] 2.1 Track latest stopped frame per thread in each session entry and use it when refocusing after focused-thread exit.
- [x] 2.2 Scope known-frame sets by `session_id` and `thread_id`, including session-specific clear helpers and test hooks.
- [x] 2.3 Normalize DAP optional fields at listener entry for `continued.allThreadsContinued` and `stopped.threadId`.
- [x] 2.4 Track root/top-level session identity for each session entry and use root display metadata in `current_status()` for child target sessions.
- [x] 2.5 Make root/top-level termination authoritative for `current_status()` when no other top-level user session remains live, without dropping internal child entries early.
- [x] 2.6 Clear transient status fields such as stale stop reasons when a session returns to running.
- [x] 2.7 Update `current_breakpoints()`, `current_function_breakpoints()`, and `current_exception_filters()` to return fresh record tables.
- [x] 2.8 Update `dapper.SessionEventKind` annotations to match the runtime event-kind set.
- [x] 2.9 Align dispatch comments/docs with the per-subscriber FIFO and unspecified cross-subscriber ordering contract.

## 3. Verification

- [x] 3.1 Run the focused session test suite for `tests/session/`.
- [x] 3.2 Run the repository's Lua lint/static checks if configured.
- [x] 3.3 Run OpenSpec validation/status checks for `harden-session-manager-state`.

## 4. Terminate Request Regression

- [x] 4.1 Add session-manager and panel statusline regressions proving the
  `dap.terminate()` request-response path moves status from running to stopped
  without requiring `event_terminated`.
- [x] 4.2 Observe `after.terminate` request responses and complete termination
  immediately for status consumers while preserving existing event dedupe for
  adapter `event_exited`/`event_terminated` paths.
- [x] 4.3 Re-run session/panel verification and OpenSpec validation for
  `harden-session-manager-state`.

## 5. Raw Session Close Fallback Regression

- [x] 5.1 Add session-manager and panel statusline regressions proving a raw
  nvim-dap session close without adapter termination events or request-response
  listeners moves status from running to stopped.
- [x] 5.2 Attach a session `on_close` fallback that routes unexpected closes
  through the existing termination-dedupe path.
- [x] 5.3 Re-run session/panel verification and OpenSpec validation for
  `harden-session-manager-state`.
