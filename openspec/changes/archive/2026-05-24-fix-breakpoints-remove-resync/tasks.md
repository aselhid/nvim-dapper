## 1. Regression Coverage

- [x] 1.1 Add or extend a breakpoint test helper so `dap.breakpoints` can model removing a source breakpoint by adapter id and by buffer/line.
- [x] 1.2 Add a regression test for removing a source breakpoint from the breakpoints view and then re-syncing from `session.sync_breakpoints()` without the removed breakpoint returning.
- [x] 1.3 Keep or update existing request-shape coverage proving `remove` still issues one `setBreakpoints` request with the removed row excluded.

## 2. Source Breakpoint Removal

- [x] 2.1 Add a narrow helper in the breakpoints view to remove a source row from `require("dap.breakpoints")`, preferring `remove_by_id(id)` and falling back to resolving source path plus line.
- [x] 2.2 Invoke the local `dap.breakpoints` removal helper from the source-breakpoint `remove` action before enqueueing the existing `setBreakpoints` mutation.
- [x] 2.3 Preserve existing no-session, function-breakpoint, exception-filter, request-queue, and failure-rendering behavior.

## 3. Verification

- [x] 3.1 Run the focused breakpoints view mutation tests.
- [x] 3.2 Run the broader breakpoints view test set.
- [x] 3.3 Run project lint/static checks if available.
- [x] 3.4 Run `openspec status --change "fix-breakpoints-remove-resync"` and confirm all required artifacts are complete.
