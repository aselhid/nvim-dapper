## Context

The breakpoints view already renders exception filters from
`session.current_exception_filters()` and offers the same
`toggle-enabled` / `edit-condition` actions as source and function
breakpoints. Today the view builds a raw `setExceptionBreakpoints` request
itself. In practice, enabling the caught/uncaught rows does not make thrown
exceptions pause the active session.

`nvim-dap` exposes a session-local helper,
`session:set_exception_breakpoints(filters, exceptionOptions, on_done)`, and
uses it during session initialization to configure exception breakpoints from
defaults. The requested behavior is session-local only: Dapper must not mutate
`dap.defaults` or persist the selected exception filters for future sessions.

## Goals / Non-Goals

**Goals:**

- Make caught/uncaught exception filter toggles arm exception breakpoints for
  the current debug session.
- Keep Dapper's UI state driven by observed adapter responses rather than
  optimistic local mutation.
- Preserve the serialized mutation queue across source, function, and
  exception breakpoint actions.
- Keep the session manager observational and request-free.

**Non-Goals:**

- Do not change `dap.defaults.*.exception_breakpoints`.
- Do not persist exception filter selections across sessions.
- Do not add a new public Dapper configuration surface.
- Do not change source or function breakpoint behavior except where the shared
  queue/test helpers need to understand the exception path.

## Decisions

1. **Use `nvim-dap`'s session-local exception breakpoint helper for exception
   filters.**

   The breakpoints view will call `set_exception_breakpoints` helpers for
   exception-filter actions instead of constructing a raw
   `session():request("setExceptionBreakpoints", ...)` payload. For adapters
   that expose a root/child session tree (notably `pwa-chrome` in
   `vscode-js-debug`), the view fans the helper call out across the active
   session's root/child hierarchy. This keeps the mutation aligned with the
   path `nvim-dap` itself uses for exception breakpoints while still applying
   only to the active debug session tree.

   Alternative considered: keep the raw DAP request and adjust the argument
   shape. That is smaller, but it continues to bypass `nvim-dap`'s capability
   checks and exception breakpoint normalization.

2. **Do not update Dapper state optimistically.**

   The view will enqueue the helper calls as one logical mutation and complete
   the queue after every targeted helper callback fires. The session manager's
   existing `after.setExceptionBreakpoints` listener remains responsible for
   projecting the enabled filters into `current_exception_filters()` and
   dispatching the `breakpoint` event. If the adapter rejects the request, the
   manager leaves its state unchanged.

   Alternative considered: immediately flip the row state in the view. That
   would make the UI feel faster but could display filters the adapter did not
   accept.

3. **Keep the change session-local.**

   The implementation must not write to `require("dap").defaults`, adapter
   defaults, project configuration, or any Dapper persistence file. The next
   session will continue to start from the user's existing `nvim-dap` defaults.

   Alternative considered: mirror the selected filters into `dap.defaults` so
   future sessions inherit them. The user explicitly rejected that behavior.

## Risks / Trade-offs

- `session:set_exception_breakpoints` callback behavior differs from raw
  `session:request` in older `nvim-dap` versions -> Tests will model the
  helper and verification will run against the supported local `nvim-dap`
  contract. If the helper is absent, the view should surface a clear failure
  and drain the queue.
- `pwa-chrome` root sessions can acknowledge `setExceptionBreakpoints` without
  applying pause-on-exceptions to the browser target -> The view sends the
  helper call to exception-capable children in the active session hierarchy as
  well as the active/root session, and the queue waits for all callbacks.
- Exception filter conditions may depend on adapter capability details ->
  The view will continue to derive conditions from
  `current_exception_filters()` and will send them only through the helper's
  supported exception option path. Unsupported condition behavior should remain
  visible as an adapter/helper error rather than a silent UI success.
- The session manager still cannot synchronously read exception filter state
  from `nvim-dap` -> It will continue to rely on observed
  `setExceptionBreakpoints` responses, which preserves the existing manager
  boundary but means UI updates wait for the response.

## Migration Plan

No user migration is required. Existing source and function breakpoint state is
unchanged. Users who want exception breakpoints pre-armed at session start
should continue to configure `nvim-dap` defaults themselves.

## Open Questions

None.
