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

1. Validate that `frame_id` is one of the frame ids most recently
   observed for the focused thread (via the
   `observe_frames(thread_id, frame_ids)` helper introduced
   alongside this requirement). If `frame_id` is unknown to the
   manager, the call MUST raise a clear error and MUST NOT mutate
   state or dispatch any event.
2. Be a no-op (return without raising, without dispatching) if the
   `frame_id` is already the focused frame.
3. Update the focused-frame state BEFORE dispatching the event,
   per the existing "Push and pull are synchronised" requirement,
   so that handlers calling `current_frame()` synchronously inside
   the event see the new value.
4. Dispatch exactly one `frame_changed` event whose `session_id`
   matches `current_session()`, `thread_id` matches
   `current_thread()`, and `frame_id` is the supplied value.

The manager SHALL also expose
`observe_frames(thread_id, frame_ids)` for use by the stack view
after each `stackTrace` response. `observe_frames` records the set
of frame ids the manager will accept as arguments to
`focus_frame(...)` for that thread. Calls for any other thread id
MUST replace the manager's known frame set for that thread. The
helper MUST NOT dispatch any event.

The "No UI, no DAP request orchestration" requirement is preserved:
neither `focus_frame` nor `observe_frames` calls
`nvim_create_namespace`, creates buffers or windows, or issues any
DAP request.

`observe_frames` is acknowledged to be a narrow boundary
concession: it exists solely so that `focus_frame`'s validation has
something to validate against without the manager having to read
`event.data` from its own dispatched events. No view other than the
stack view is expected to call `observe_frames`. The manager
treats the recorded frame set as opaque — it is not used to seed
any view's tree, drive empty-state decisions, or trigger any
dispatch. A future capability that wants to write to focused-frame
state would either reuse `observe_frames` or introduce its own
narrow registration helper following the same pattern.

#### Scenario: focus_frame mutates state and dispatches frame_changed
- **WHEN** the focused thread T has frames {1, 2, 3} observed via
  `observe_frames(T, {1, 2, 3})`, the focused frame is currently 1,
  and a caller invokes `session.focus_frame(2)`
- **THEN** the manager updates its focused-frame state to 2
- **AND** dispatches exactly one `frame_changed` event with
  `frame_id = 2`, the same `session_id` and `thread_id` as before
- **AND** a handler calling `current_frame()` synchronously inside
  the event receives 2

#### Scenario: focus_frame with unknown frame id raises
- **WHEN** `observe_frames(T, {1, 2, 3})` has been called and a
  caller invokes `session.focus_frame(99)`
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

#### Scenario: observe_frames is silent and replaces per-thread
- **WHEN** `observe_frames(T, {1, 2, 3})` is invoked, then
  `observe_frames(T, {4, 5})` is invoked
- **THEN** the only frame ids accepted by `focus_frame` for thread
  T are `{4, 5}`
- **AND** no event is dispatched by either call
