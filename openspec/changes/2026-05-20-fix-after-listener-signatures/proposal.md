## Why

`dap.listeners.after.<request>` callbacks in `nvim-dapper.session.manager`
are installed with the signature `function(session, body, request_args)`,
but `nvim-dap` invokes request-response listeners as
`function(session, err, body, request_args)`. The signature was likely
copied from event listeners (`after.event_*`), which legitimately are
`function(session, body)`.

The mock DAP adapter under `tests/session/mock_adapter.lua` echoes the
same wrong shape, which is why every existing test passes: the mock
matches the production code, the production code does not match the real
adapter. The bug surfaces only in live debug sessions, where:

- The first positional argument the listener reads as `body` is actually
  the JSON-RPC error envelope (`nil` for success, an error table on
  failure). A non-nil `err` therefore parses as if it were a successful
  response body containing the adapter's error message in unexpected
  fields.
- The actual `body` table is silently dropped on the floor: the listener
  reads its third positional (in production) as `request_args`, missing
  the response body entirely.

This affects six call sites:

| Site (manager.lua) | Request listener |
|----|----|
| 1114 | `after.stackTrace` |
| 1147 | `after.disconnect` |
| 1185 | `after.setBreakpoints` |
| 1205 | `after.setFunctionBreakpoints` |
| 1214 | `after.setExceptionBreakpoints` |
| 1224 | `after.attach` |

`after.event_*` listeners (e.g. `after.event_stopped`, `after.event_thread`)
are unaffected — those are event listeners, not request-response listeners,
and `(session, body)` IS the correct shape for them.

The reviewer of the May 20 view-batch flagged this as out-of-scope for that
PR (pre-existing in the dap-session-manager spec), but recommended a
dedicated follow-up. This is that follow-up.

## What Changes

- **BREAKING (internal)** — `dap-session-manager` capability: rewrite the
  six request-response listener signatures to
  `function(session, err, body, request_args)` and update every internal
  reference to project the response body off `body` (current code already
  references it as the second positional, so the rename is the load-
  bearing change). Add an early-return on non-nil `err` for each listener,
  with a `vim.notify(WARN)` carrying the originating request name and the
  error message — diagnostics that were previously masked become
  observable.
- **BREAKING (internal)** — `tests/session/mock_adapter.lua`: rewrite the
  `fire("after", ...)` helper to dispatch listeners with the
  `(session, err, body, request_args)` shape; expose a new
  `fire_*_error(id, request_args, err)` helper family for tests that
  exercise the error path.
- Add a contract spec (`tests/session/after_listener_signature_spec.lua`)
  that monkey-patches `require("dap").listeners.after.stackTrace` and
  asserts the live `nvim-dap` listener-dispatch path delivers
  `(session, err, body, request_args)`. The test depends only on
  `nvim-dap`'s public listener-dispatch internals — the same internals
  the manager already binds to — and runs in CI under the existing
  plenary harness.
- Add tests for the error-path early-return in each of the six listeners:
  a non-nil `err` MUST be notified (WARN) and MUST NOT mutate session
  state, frame-tracking state, or breakpoint state.

## Capabilities

### Modified Capabilities

- `dap-session-manager`: clarifies that request-response listeners
  consume `(session, err, body, request_args)` and that `err ~= nil`
  surfaces a `vim.notify(WARN)` carrying the request name plus the
  error message, without mutating tracked state. Event listeners
  (`after.event_*`) are unchanged.

## Out of Scope

- Re-issuing the failed request. The early-return is informational only.
  Retry policy is left to the caller (the view or the user).
- Reworking `before.<request>` listeners — those are not in the bug.
- Renaming `LISTENER_KEY` or any other manager-internal identifier.
- Renaming `vim.notify` calls in this batch's other listeners.
- Any behavioural change for `after.event_*` event listeners.

## Impact

- Source: `lua/nvim-dapper/session/manager.lua` — six listener function
  signatures rewritten; six early-return-on-error blocks added.
- Tests: `tests/session/mock_adapter.lua` rewritten dispatch shape; one
  new contract spec; six new error-path specs (one per listener).
- No user-visible API change. The plugin's `require()` surface is
  unchanged. The `M.subscribe(id, handler)` event surface is unchanged
  (handlers receive `event` tables, not raw listener arguments).
- The change is internal and safe to land standalone; it does not
  coordinate with any other active proposal.
