## 1. Rewrite manager listener signatures

- [x] 1.1 `manager.lua:1114` `after.stackTrace`: change signature to
  `function(session, err, body, request_args)`. On non-nil `err`,
  `vim.notify("[nvim-dapper.session] stackTrace failed: " .. tostring(err.message or err), vim.log.levels.WARN)`
  and `return` before any state mutation.
- [x] 1.2 `manager.lua:1147` `after.disconnect`: same treatment.
- [x] 1.3 `manager.lua:1185` `after.setBreakpoints`: same.
- [x] 1.4 `manager.lua:1205` `after.setFunctionBreakpoints`: same.
- [x] 1.5 `manager.lua:1214` `after.setExceptionBreakpoints`: same.
- [x] 1.6 `manager.lua:1224` `after.attach`: same.
- [x] 1.7 Confirm no `after.event_*` listener signatures are touched —
  those are event listeners with the `(session, body)` shape and are
  not in scope.

## 2. Mock adapter shape alignment

- [x] 2.1 `tests/session/mock_adapter.lua` — locate the `fire("after", ...)`
  dispatch helper and rewrite to invoke listeners with
  `(session, err, body, request_args)`. The existing
  `fire_set_breakpoints_response(id, request_args, response_body)`
  helper continues to pass `err = nil`; no caller change is required.
- [x] 2.2 Add `fire_set_breakpoints_error(id, request_args, err)`,
  `fire_set_function_breakpoints_error(id, request_args, err)`,
  `fire_set_exception_breakpoints_error(id, request_args, err)`,
  `fire_stack_trace_error(id, request_args,querquerqueryyy err)`,
  `fire_disconnect_error(id, err)`, `fire_attach_error(id, err)`
  to cover the new error path.

## 3. Contract spec

- [x] 3.1 New file `tests/session/after_listener_signature_spec.lua`.
  Replace `require("dap").listeners.after.stackTrace[<key>]` with a
  recording probe that records `select("#", ...)` and the type of each
  positional argument. Drive a real `dap.session():request("stackTrace", ...)`
  through nvim-dap's `request` path with a stub adapter. Assert the
  probe saw four positional arguments and that arg #2 is `nil` (or a
  table) and arg #3 is a table.

## 4. Error-path specs

- [x] 4.1 `setBreakpoints` error: fire the after listener with `err ~= nil`;
  assert no `bp_by_path` mutation and exactly one WARN notify naming
  "setBreakpoints" and the error message.
- [x] 4.2 `setFunctionBreakpoints` error: as above.
- [x] 4.3 `setExceptionBreakpoints` error: as above.
- [x] 4.4 `stackTrace` error: no frame-tracking mutation; one WARN.
- [x] 4.5 `disconnect` error: tracked-session removal still proceeds (the
  session is gone whether or not the disconnect ack succeeded); WARN
  carries the error.
- [x] 4.6 `attach` error: no `expected_sessions` mutation; one WARN.

## 5. Spec updates

- [x] 5.1 In `openspec/specs/dap-session-manager/spec.md`, add a
  requirement to the "Listener installation" section that documents the
  `(session, err, body, request_args)` shape for request-response
  listeners and the WARN-on-error / no-state-mutation policy.
- [x] 5.2 Cross-reference the new requirement from the existing
  "Observes only — does not initiate" requirement.

## 6. CI & release

- [x] 6.1 Run the full plenary suite locally: `tests/session/`,
  `tests/panel/`, `tests/views/*`. All existing tests must continue to
  pass (the on-success behaviour is identical; only `err`-path tests
  are new).
- [x] 6.2 `nvim -l scripts/lint.lua lua` clean.
- [x] 6.3 Commit with a body that names the bug and the six call sites
  by line, plus the mock-adapter dispatch helper.
