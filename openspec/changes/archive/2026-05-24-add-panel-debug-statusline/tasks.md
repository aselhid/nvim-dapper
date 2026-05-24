## 1. Session Status Snapshot

- [x] 1.1 Add status metadata fields to the session manager's internal session entry shape.
- [x] 1.2 Extract profile, request, target, connection, and pid hints from `before.launch` and `before.attach` request args.
- [x] 1.3 Track running, paused, stopped, and idle status transitions across initialized, stopped, continued, failed, terminated, teardown, and reset paths.
- [x] 1.4 Derive compact paused location strings from observed current-frame source path/name and line without issuing DAP requests.
- [x] 1.5 Expose `session.current_status()` from the public session API and return a fresh copy on every call.

## 2. Panel Statusline

- [x] 2.1 Add a panel-local statusline formatter that consumes only `session.current_status()`.
- [x] 2.2 Select exactly one status carrier split: leftmost for wide layouts and bottom-most for tall layouts.
- [x] 2.3 Install the formatted window-local debug `statusline` only on the carrier split and blank custom statuslines on non-carrier splits.
- [x] 2.4 Refresh carrier and non-carrier split statuslines after session events and panel window/view lifecycle changes.
- [x] 2.5 Preserve existing winbar rendering, click handling, active-view highlighting, and split-scoped switching behavior.

## 3. Tests

- [x] 3.1 Add session-manager tests for idle, running launch metadata, running attach metadata, paused location, continued location clearing, stopped metadata retention, new-session replacement, copy semantics, and no DAP request on missing location.
- [x] 3.2 Update the session mock adapter to support launch/attach request args and frame source/line data needed by status tests.
- [x] 3.3 Add panel tests for scratch statusline replacement, wide-layout leftmost carrier behavior, tall-layout bottom-most carrier behavior, blank non-carrier statuslines, running/profile/connection formatting, paused location formatting, pid preference, stopped formatting, synchronous session-event refresh, and winbar preservation.

## 4. Documentation And Verification

- [x] 4.1 Update `docs/session-manager.md` with `current_status()` fields and lifecycle semantics.
- [x] 4.2 Update `docs/main-panel.md` with the panel debug statusline behavior.
- [x] 4.3 Run the focused session-manager and panel tests.
- [x] 4.4 Run project lint/static checks.
- [x] 4.5 Run `openspec validate add-panel-debug-statusline --strict`.
