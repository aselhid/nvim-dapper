## ADDED Requirements

### Requirement: Focused debug status snapshot

The session manager SHALL expose `current_status()` on
`require("nvim-dapper.session")`. The accessor SHALL return a fresh table that
summarizes the focused debug session for UI display without requiring callers
to inspect `nvim-dap`, `dap.session()`, `dap.listeners`, or raw
`dapper.SessionEvent.data`.

The returned table SHALL contain at least:

- `state`: one of `"idle"`, `"running"`, `"paused"`, or `"stopped"`;
- `label`: one of `"IDLE"`, `"RUNNING"`, `"PAUSED"`, or `"STOPPED"`;
- optional `profile`, `request`, `target`, `connection`, `pid`, `location`,
  and `reason` fields when known.

`IDLE` SHALL mean there is no active session and no remembered terminated
session. `STOPPED` SHALL mean the last focused session terminated or failed and
the manager is retaining its last display metadata until a new session starts
or the manager is reset.

The manager SHALL derive `profile`, target, process, and connection metadata
from launch/attach request args observed by its existing start listeners,
including request-envelope shapes that carry the debug configuration under
`arguments` or `configuration`. The manager SHALL derive paused `location` from
observed frame state when a focused frame exposes source path/name and line,
formatting it as a compact string such as `@ auth.js:18`. The manager MUST NOT
issue a DAP request solely to populate or improve the status snapshot.

#### Scenario: Idle status before any session

- **WHEN** no debug session has started
- **THEN** `session.current_status()` returns a table with
  `state = "idle"` and `label = "IDLE"`
- **AND** `profile`, `target`, `connection`, `pid`, and `location` are absent

#### Scenario: Launch captures profile and target

- **WHEN** a launch session starts with request args containing
  `name = "Debug API"` and `program = "/repo/server.js"`
- **AND** the session initializes
- **THEN** `session.current_status()` returns `state = "running"`
- **AND** the returned status has `profile = "Debug API"`
- **AND** the returned status has a target derived from
  `/repo/server.js`

#### Scenario: Attach captures connection and process hints

- **WHEN** an attach session starts with request args containing
  `name = "Remote-Docker"`, `host = "192.168.1.50"`, `port = 9229`,
  and `processId = 12345`
- **AND** the session initializes
- **THEN** `session.current_status()` returns `state = "running"`
- **AND** the returned status has `profile = "Remote-Docker"`
- **AND** the returned status has `connection` derived from
  `192.168.1.50:9229`
- **AND** the returned status has `pid` derived from `12345`

#### Scenario: Stopped status includes paused location

- **WHEN** the focused session stops at a current frame whose source path is
  `/repo/src/auth.js` and line is `18`
- **THEN** `session.current_status()` returns `state = "paused"`
- **AND** the returned status has `label = "PAUSED"`
- **AND** the returned status has `location = "@ auth.js:18"`

#### Scenario: Continued status clears paused location

- **WHEN** the focused session is paused with `location = "@ auth.js:18"`
- **AND** the focused thread continues
- **THEN** `session.current_status()` returns `state = "running"`
- **AND** the returned status no longer has `location`

#### Scenario: Terminated session retains last display metadata

- **WHEN** a focused session with `profile = "Remote-Docker"` terminates
- **THEN** `session.current_status()` returns `state = "stopped"`
- **AND** the returned status has `label = "STOPPED"`
- **AND** the returned status retains `profile = "Remote-Docker"`

#### Scenario: New session replaces stopped status

- **WHEN** `session.current_status()` returns stopped metadata for a previous
  session
- **AND** a new session starts and initializes
- **THEN** `session.current_status()` returns the new session's running
  metadata
- **AND** stale profile, target, connection, pid, location, and reason values
  from the previous session are not retained unless present on the new session

#### Scenario: Returned status is immutable by convention

- **WHEN** a caller mutates the table returned by `session.current_status()`
- **THEN** a subsequent `session.current_status()` call returns the manager's
  actual status, not the caller-mutated table

#### Scenario: Status snapshot does not issue DAP requests

- **WHEN** a stopped event arrives without source or line information on the
  observed current frame
- **THEN** the manager still dispatches the stopped event normally
- **AND** `session.current_status()` returns `state = "paused"` without a
  `location`
- **AND** the manager does not issue a DAP request to fetch stack data for the
  status snapshot
