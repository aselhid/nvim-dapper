## Context

The main panel owns one or more Neovim windows backed by unnamed scratch
buffers. Because those buffers have no names, Neovim's default statusline can
show `[Scratch]` in panel windows. The panel already owns the windows and
winbars, and it already subscribes to the session manager under
`subscriber_id = "main-panel"` for session-event redistribution.

The repository also enforces session-state isolation: downstream UI modules
must consume debug state through `lua/nvim-dapper/session/` and must not import
`dap.listeners`, inspect `dap.session()` fields, or read raw
`dapper.SessionEvent.data`. The debug statusline therefore needs a normalized
session-manager API, not panel-local DAP inspection.

## Goals / Non-Goals

**Goals:**

- Replace `[Scratch]` in panel windows with debugger state that is useful at a
  glance, shown only once per panel.
- Expose a public session-manager status snapshot for the focused session.
- Include state, profile, target/process/connection hints, and paused source
  location when available.
- Keep panel statusline rendering deterministic, synchronous, and side-effect
  free.
- Preserve the existing winbar view switcher behavior.

**Non-Goals:**

- No user-configurable statusline formatter in this change.
- No display of every non-focused live session.
- No new DAP requests from the session manager.
- No process discovery beyond values already available in launch/attach args
  or observed session/frame state.
- No direct panel access to `nvim-dap` or raw event data.

## Decisions

### Status data lives in the session manager

Add `session.current_status()` as the public API. It returns a fresh table
describing the focused session or the last terminated session:

- `state`: `"idle"`, `"running"`, `"paused"`, or `"stopped"`
- `label`: `"IDLE"`, `"RUNNING"`, `"PAUSED"`, or `"STOPPED"`
- `profile`: DAP config `name`, when present
- `request`: `"launch"` or `"attach"`, when known
- `target`: concise program/url/cwd-style target hint, when present
- `connection`: host/address/port display, when present
- `pid`: process id, when present
- `location`: compact paused source display such as `@ auth.js:18`
- `reason`: stopped/failure/termination reason, when useful

The accessor returns a copy so callers cannot mutate manager state.

Alternative considered: have the panel maintain status from session events.
That keeps the patch local to the panel but either omits profile/target data
or pushes forbidden raw DAP access into UI code. The session manager is already
the single source of truth, so the boundary should remain there.

### Capture profile and target hints at session start

The existing `before.launch` and `before.attach` listeners receive the request
args used by `nvim-dap`. The manager will project those args into a small,
display-oriented metadata table and store it on the session entry. It will not
keep the full request body for downstream display.

Extraction is best-effort:

- profile: `body.name`
- target: first useful value among `program`, `url`, `cwd`, `processName`
- pid: numeric or string `processId`
- connection: `host` or `address`, plus `port` when present

The formatter can omit absent fields without warning.

### Paused location comes from observed frame state

On `stopped` and `frame_changed`, the manager will update the status location
from the current frame object when `session.current_frame` exposes
`source.path` or `source.name` and a line. The display uses the basename of the
path where possible, producing strings like `@ auth.js:18`.

If no source/line is available, the statusline still shows `PAUSED` and may
show the stop reason. The manager will not issue a `stackTrace` request merely
to improve the statusline, preserving the existing "No UI, no DAP request
orchestration" contract.

### Panel owns formatting, not status derivation

The panel will set `vim.wo[win].statusline` for every panel split window when
opening and after relevant session events. Exactly one split is the status
carrier:

- wide panel layouts use the leftmost split;
- tall panel layouts use the bottom-most split.

The status carrier gets the debug statusline. Other panel splits get a blank
custom statusline so they neither duplicate the debug status nor display
Neovim's default `[Scratch]` text. The formatter consumes
`session.current_status()` and builds one compact line for the carrier:

- `IDLE`
- `● RUNNING | Profile: Remote-Docker (✈ 192.168.1.50)`
- `⏸ PAUSED @ auth.js:18 | Profile: Remote-Docker (✈ 192.168.1.50)`
- `✕ STOPPED | Profile: Remote-Docker`

Process/connection detail preference is `PID: <pid>` first, then
`✈ <host[:port]>`, then target. Profile is shown as `Profile: <name>` when
known. Long values are kept as plain text and left to Neovim's statusline
truncation.

Alternative considered: statusline syntax generated entirely by the session
manager. That would couple session state to Neovim UI formatting and make the
manager less reusable.

Alternative considered: render the same debug statusline in every split. That
removes the need to choose an anchor, but it is visually noisy in multi-split
panels and wastes repeated statusline space. A single anchored carrier keeps
the status visible while preserving room for future split-local status if
needed.

## Risks / Trade-offs

- **DAP configs are heterogeneous** -> Metadata extraction is best-effort and
  tolerant of missing fields.
- **Frame objects may lack source/line** -> Show `PAUSED` without a location
  rather than issuing a DAP request.
- **Unicode symbols may not render in every font** -> Keep state labels in the
  snapshot so a future formatter option can choose ASCII without changing the
  data model.
- **Stopped status could look stale** -> Preserve it intentionally as "last
  session" context until the next start/reset; `IDLE` remains reserved for no
  current or remembered session.

## Migration Plan

This is an additive API and a panel-local display change. No user config
migration is required. Rollback is removing the custom panel `statusline` and
the `current_status()` accessor plus its tests.

## Open Questions

(none)
