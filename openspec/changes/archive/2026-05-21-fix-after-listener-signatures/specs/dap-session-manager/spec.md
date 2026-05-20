## MODIFIED Requirements

### Request-response listeners use the `(session, err, body, request_args)` shape

`dap.listeners.after.<request>` is invoked by nvim-dap with the signature
`function(session, err, body, request_args)` for every command listener.
This is distinct from event listeners (`after.event_*`), which use
`function(session, body)`. The session manager MUST install request-
response listeners with the four-positional signature, and MUST early-
return on non-nil `err` with a `vim.notify(level = WARN)` carrying:

1. the originating request command name,
2. `err.message` if present, otherwise `tostring(err)`.

A non-nil `err` MUST NOT result in mutation of `bp_by_path`,
`fn_bps`, `exception_filters`, `current_frame`, `current_thread`,
`focused_session`, `expected_sessions`, or any subscriber dispatch.
The diagnostic is informational only; retry policy is the caller's
responsibility.

#### Scenario: stackTrace request with adapter error

- **GIVEN** a paused session and a focused thread
- **WHEN** the after.stackTrace listener receives `err = { message = "no such frame" }`
- **THEN** the manager emits one `vim.notify` at level WARN containing
  the string `"stackTrace"` and the substring `"no such frame"`
- **AND** `current_frame()` is unchanged
- **AND** no `frame_changed` event is dispatched

#### Scenario: setBreakpoints request with adapter error

- **GIVEN** an armed source path `/tmp/a.ts` with one tracked breakpoint
- **WHEN** the after.setBreakpoints listener receives `err = { message = "invalid line" }`
- **THEN** the manager emits one WARN notify naming `"setBreakpoints"`
  and the substring `"invalid line"`
- **AND** `current_breakpoints()` returns the previously-tracked list
  unchanged
- **AND** no `breakpoint` event is dispatched

#### Scenario: event listeners are unaffected

- **GIVEN** the session manager has been initialized
- **WHEN** `dap.listeners.after.event_stopped` is invoked with
  `(session, body)`
- **THEN** the listener accepts both positionals and dispatches the
  `stopped` event as before; no `err` parameter is read or expected
  for event listeners.
