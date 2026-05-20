## ADDED Requirements

### Requirement: UI-level focus_frame mutator

The session manager SHALL expose a `focus_frame(frame_id)` function
that mutates the manager's focused-frame state and dispatches a
`frame_changed` event carrying the new `frame_id`. The function MUST
NOT issue any DAP request — frame focus is a UI-level concept the
manager already tracks via `current_frame()`; the mutator only makes
that state writeable by callers (currently the stack view) that
need to drive other views' frame-scoped fetches via the existing
event stream.

The function MUST:

1. Validate that `frame_id` is one of the frame ids the manager has
   most recently observed for the focused thread via its internal
   `after.stackTrace` listener (per the "Internal observation of
   stackTrace responses" requirement below). If `frame_id` is
   unknown to the manager, the call MUST raise a clear error and
   MUST NOT mutate state or dispatch any event.
2. Be a no-op (return without raising, without dispatching) if the
   `frame_id` is already the focused frame.
3. Update the focused-frame state BEFORE dispatching the event,
   per the existing "Push and pull are synchronised" requirement,
   so that handlers calling `current_frame()` synchronously inside
   the event see the new value.
4. Dispatch exactly one `frame_changed` event whose `session_id`
   matches `current_session()`, `thread_id` matches
   `current_thread()`, and `frame_id` is the supplied value.

`focus_frame` is the sole new write surface on the manager
introduced by this capability. The manager does NOT expose any
caller-side helper to push observed frame ids; the known-frame set
is populated exclusively by the manager's own observation of
`after.stackTrace` responses. This preserves the manager's existing
role as the single source of truth for live session state — views
read, dispatch a write via `focus_frame`, and never inject
observation data.

The "No UI, no DAP request orchestration" requirement is preserved:
`focus_frame` does not issue any DAP request, does not create
buffers or windows, and does not call `nvim_create_namespace`.

#### Scenario: focus_frame mutates state and dispatches frame_changed
- **WHEN** the focused thread T's most recently observed
  `stackTrace` response (via the manager's internal listener)
  contained frames {1, 2, 3}, the focused frame is currently 1, and
  a caller invokes `session.focus_frame(2)`
- **THEN** the manager updates its focused-frame state to 2
- **AND** dispatches exactly one `frame_changed` event with
  `frame_id = 2`, the same `session_id` and `thread_id` as before
- **AND** a handler calling `current_frame()` synchronously inside
  the event receives 2

#### Scenario: focus_frame with unknown frame id raises
- **WHEN** the manager's internal known-frame set for the focused
  thread is `{1, 2, 3}` and a caller invokes
  `session.focus_frame(99)`
- **THEN** the call raises a clear error identifying that 99 is
  not a known frame id for the focused thread
- **AND** no event is dispatched
- **AND** `current_frame()` is unchanged

#### Scenario: focus_frame on the already-focused frame is a no-op
- **WHEN** the focused frame is 2 and a caller invokes
  `session.focus_frame(2)`
- **THEN** no event is dispatched
- **AND** `current_frame()` returns 2

#### Scenario: focus_frame with nil raises
- **WHEN** a caller invokes `session.focus_frame(nil)`
- **THEN** the call raises a clear error identifying the missing
  argument
- **AND** no event is dispatched
- **AND** `current_frame()` is unchanged

#### Scenario: focus_frame does not issue DAP requests
- **WHEN** `session.focus_frame(2)` is invoked
- **THEN** no DAP request is observed (e.g. via the test stub's
  request counter)
- **AND** no buffer is created
- **AND** `nvim_create_namespace` is not called

### Requirement: Internal observation of stackTrace responses

The session manager SHALL register a listener under its existing
`LISTENER_KEY` (currently `"nvim-dapper-session-manager"`) for the
`after.stackTrace` callback path on `dap.listeners`. The manager
keeps a single listener-key namespace and adds entries to it; no
second listener key is introduced. The listener:

1. MUST project every successful `stackTrace` response into a
   per-thread "known-frame set" indexed by the response's
   `threadId` (the request argument), replacing any prior set for
   that thread with the frame ids returned in the response.
2. MUST NOT dispatch any event (the response is observation data,
   not a state transition). The known-frame set is consumed
   exclusively by `focus_frame`'s validation step; it is not
   exposed via any pull accessor and is not part of any view's
   data path.
3. MUST NOT issue any DAP request, create any buffer, or call
   `nvim_create_namespace`. The manager remains a pure
   observe-and-dispatch module.
4. MUST clear the known-frame set for a thread when the manager
   dispatches `thread_changed` away from that thread (so a stale
   set from a no-longer-focused thread cannot satisfy a
   `focus_frame` validation against the wrong thread).
5. MUST clear all known-frame sets on `session_terminated` for the
   focused session, restoring the manager to its "no frames
   observed yet" state.

The "No UI, no DAP request orchestration" requirement is preserved:
the listener observes — it never issues a request, even
transitively. This mirrors the pattern already used by the manager
for `after.set*Breakpoints` observation (see the
`add-breakpoints-view` capability delta).

#### Scenario: stackTrace response populates the known-frame set for its thread
- **WHEN** a view issues
  `dap.session():request("stackTrace", { threadId = T, startFrame = 0, levels = 20 }, cb)`
  and the adapter responds with frames whose `id` fields are
  `{101, 102, 103}`
- **THEN** the manager's internal known-frame set for thread T
  contains exactly `{101, 102, 103}` after the response is
  observed
- **AND** no event is dispatched by the listener itself
- **AND** `focus_frame(101)`, `focus_frame(102)`, and
  `focus_frame(103)` (when thread T is focused) each validate
  successfully

#### Scenario: Paged stackTrace response replaces the set for that thread
- **WHEN** the most recent `stackTrace` response for thread T
  contained frames `{101, 102, 103}` and a subsequent paged
  response (e.g. `startFrame = 3, levels = 5`) returns frames
  `{104, 105, 106, 107, 108}`
- **THEN** the manager's known-frame set for thread T becomes
  exactly the union of all currently-rendered frame ids the
  manager has observed for that thread in the most recent
  contiguous request sequence — at minimum `{104, 105, 106, 107,
  108}`; implementations MAY accumulate prior pages (i.e.
  `{101..108}`) so long as the set never contains stale ids from a
  *previous* `stopped` cycle
- **AND** the union is observable via test instrumentation (the
  manager exposes no public accessor for this set; the test stub
  may inspect internal state through the same private hook the
  `_reset()` test pattern uses)

#### Scenario: thread_changed clears the previous thread's known-frame set
- **WHEN** the manager dispatches `thread_changed` such that thread
  T is no longer the focused thread
- **THEN** the manager's known-frame set for thread T is cleared
- **AND** a subsequent `focus_frame(F)` (where F was previously a
  valid frame of T) raises a clear error because no thread is
  currently focused with F in its set

#### Scenario: session_terminated clears all known-frame sets
- **WHEN** the focused session terminates
- **THEN** every per-thread known-frame set the manager held for
  that session is cleared

#### Scenario: Internal listener issues no DAP request or namespace work
- **WHEN** the listener fires for any number of `stackTrace`
  responses
- **THEN** the manager issues no DAP request of its own
- **AND** creates no buffer
- **AND** does not call `nvim_create_namespace`

#### Scenario: Listener registered under the existing LISTENER_KEY
- **WHEN** static import audit runs against
  `lua/nvim-dapper/session/`
- **THEN** the `after.stackTrace` listener is registered under the
  string key `"nvim-dapper-session-manager"` (the manager's
  existing key)
- **AND** no second listener-key namespace is introduced
