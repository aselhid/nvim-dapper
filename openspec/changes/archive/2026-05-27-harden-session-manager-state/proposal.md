## Why

The session manager currently has several state-scoping and contract gaps that can make downstream views observe inconsistent debug state, such as a focused thread paired with a stale frame, a continued event that leaves old paused threads behind, or a statusline showing an internal target profile after the user-facing debug session has moved on. These issues are brittle because they appear only with multi-thread, multi-session, child-target, or adapter-specific DAP event shapes, where the UI can look plausible while being wrong.

## What Changes

- Scope frame-validation state by both session and thread so one debug session cannot validate frames observed in another session.
- Track stopped-thread frame state per thread so refocusing after focused-thread exit reports the replacement thread's frame.
- Interpret DAP `continued` events according to protocol defaults: omitted `allThreadsContinued` means all threads continued; only explicit `false` means a single-thread continue.
- Handle `stopped` events without `threadId` defensively instead of raising from table indexing.
- Separate user-facing status metadata from internal target-session focus so child sessions such as browser targets do not make the statusline show `about:blank` as the active profile.
- Ensure root/top-level session termination is reflected in `current_status()` even when an internal child target remains temporarily live.
- Return copied breakpoint, function-breakpoint, and exception-filter records from accessors so consumers cannot mutate manager-owned state.
- Align the typed event annotations with the runtime event-kind set, including `breakpoint`.
- Clarify subscriber ordering semantics so implementation and spec agree.

## Capabilities

### New Capabilities

- None.

### Modified Capabilities

- `dap-session-manager`: Harden session/thread/frame/breakpoint state contracts and DAP event edge-case handling.

## Impact

- Affected runtime code: `lua/nvim-dapper/session/manager.lua`, `lua/nvim-dapper/session/types.lua`.
- Affected tests: `tests/session/manager_spec.lua`, `tests/session/focus_frame_spec.lua`, `tests/session/breakpoints_spec.lua`, `tests/panel/main/init_spec.lua`, and the mock DAP harness as needed.
- Public API shape remains the same; behavior becomes more deterministic and better isolated across sessions and threads.
- No new runtime dependencies are expected.
