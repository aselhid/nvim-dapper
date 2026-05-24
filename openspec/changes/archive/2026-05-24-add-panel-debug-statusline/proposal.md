## Why

The main panel currently uses unnamed scratch buffers, so Neovim's default
statusline exposes `[Scratch]` instead of useful debugger context. The panel
should use that space to show the focused debug session's state, profile, and
target/process information.

## What Changes

- Add a focused-session debug status snapshot to the public session-manager
  API, suitable for display by UI code without importing or inspecting
  `nvim-dap` directly.
- Capture launch/attach profile and target hints from DAP start request args,
  including `name`, `request`, `program`, `url`, `cwd`, `host`, `address`,
  `port`, and `processId` when present.
- Track the focused session display state as `IDLE`, `RUNNING`, `PAUSED`, or
  `STOPPED`.
- Track paused source location as a compact display string such as
  `@ auth.js:18` when the stopped or focused frame exposes source and line
  information.
- Preserve the most recent session's status after termination so the panel can
  show `STOPPED` with its last profile/target until a new session starts or
  the session manager is reset.
- Replace the main panel window-local default statusline with a compact debug
  statusline on exactly one status carrier split: the leftmost split for wide
  panel layouts and the bottom-most split for tall panel layouts. For example:
  `● RUNNING | Profile: Remote-Docker (✈ 192.168.1.50)`.
- Give non-carrier panel splits a blank custom statusline so they do not show
  duplicate debug status or fall back to `[Scratch]`.
- Format known process/connection details as `PID: 12345`, `✈ host:port`, or
  another concise target hint, depending on available data.
- Keep statusline formatting read-only from the panel's point of view: panel
  code consumes the session-manager snapshot and does not read raw
  `dapper.SessionEvent.data` or call `dap.session()`.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `dap-session-manager`: expose a public focused-session debug status
  snapshot and maintain the normalized fields needed by UI consumers.
- `main-panel`: replace the default scratch-buffer statusline in panel windows
  with one anchored debug statusline derived from the session-manager snapshot,
  leaving other panel split statuslines blank.

## Impact

- Code: `lua/nvim-dapper/session/manager.lua`,
  `lua/nvim-dapper/session/init.lua`, `lua/nvim-dapper/session/types.lua`, and
  `lua/nvim-dapper/panel/main/init.lua`.
- Tests: session-manager tests for status snapshot state transitions and
  profile/target extraction; panel tests for statusline installation,
  rendering, and session-event refresh.
- Specs: `openspec/specs/dap-session-manager/spec.md` and
  `openspec/specs/main-panel/spec.md`.
- Docs: `docs/session-manager.md` and `docs/main-panel.md`.
- Out of scope: user-configurable statusline format callbacks, per-session
  non-focused status display, new debugger views, and direct process
  introspection beyond metadata already present in DAP launch/attach request
  args and observed frame state.
