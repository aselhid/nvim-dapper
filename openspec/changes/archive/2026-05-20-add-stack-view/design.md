## Context

The stack view is the second production consumer of
`panel.register_view` and the second consumer of
`extmark_pool.concern`. Its raison d'être within the proposal is
twofold: (a) give the user a navigable "where am I?" surface that
`variables-view`'s "what is here?" surface implicitly depends on, and
(b) be the first reuse of the load-bearing conventions surface
`variables-view` published. The design therefore restricts itself to
the structural choices that genuinely diverge from variables-view's
precedent. Every requirement that maps 1:1 onto variables-view's
spec is reused by reference, not re-derived.

Two non-trivial architectural questions arise that do not appear in
variables-view:

1. `jump-to-frame` needs to change the focused frame so downstream
   views — chiefly `variables-view` — re-fetch. Today the session
   manager's `current_frame()` is read-only and `frame_changed` is
   emitted only by the manager in response to `nvim-dap`'s own
   `dap.up`/`dap.down`. There is no Lua-callable mutator. The design
   decision below adds one (D1).
2. The stack view consumes `thread_changed` events, which
   `variables-view` explicitly ignores. The contract for that event
   is already established in `dap-session-manager`'s "Focused thread
   tracking" requirement, but the view's render shape (threads as
   parents vs. frames-only) is novel and worth justifying (D2).

## Goals / Non-Goals

**Goals:**

- A correct, lazy, viewport-aware stack-frame tree for the focused
  thread of the focused session, plus visible additional-thread rows
  for non-focused threads that have their own paused state.
- Verifiable §3.4 compliance: tests assert `stackTrace` request
  counts on `stopped`/`frame_changed`/`thread_changed`, not just
  rendered output.
- Proof that the view-conventions module survives reuse by
  a structurally different view — i.e. nothing variables-specific
  leaked into the supposedly-shared surface.
- A `jump-to-frame` action that re-focuses the frame via the session
  manager (so variables-view reacts automatically through its
  existing `frame_changed` handler — zero coupling between the two
  views).
- Single in-flight `stackTrace` request at a time, matching
  variables-view D3.

**Non-Goals:**

- Inlining variable values next to frame names. Frames render
  metadata only (name, source path, line); variable rendering is
  variables-view's job.
- Decorated source previews (mini source-buffer floats hovering
  over frame rows). Useful, deferred.
- Cross-session stack rendering (showing all sessions' stacks at
  once). The view follows the focused session only.
- Modifying which thread is focused from inside the stack view —
  the session manager owns thread focus (`current_thread()` and
  the focused-thread model in its spec). The stack view exposes
  no `focus-thread` action; thread focus changes only via the
  session manager's own rules (e.g. focused-thread death, or
  manual `dap.up`/`dap.down` analogues if ever added).
- Step / continue / pause as actions in this view. Those are the
  job of `add-debugger-keybinds` (they exist independently of any
  view).
- Keybinding any of the named actions. `add-debugger-keybinds`
  owns that.

## Decisions

### D1. `focus_frame` is a session-manager mutator, not a view-level shortcut

The `jump-to-frame` named action MUST not bypass the session
manager. Specifically it MUST not directly mutate
`variables-view`'s tree or stash "the desired frame" somewhere
shared. Instead the stack view calls
`session.focus_frame(frame_id)` and the manager dispatches a
`frame_changed` event in the existing way. `variables-view`'s
existing `frame_changed` handler then re-fetches, with zero
knowledge that the stack view exists.

This requires a new manager API:

```lua
session.focus_frame(frame_id)
```

- MUST update the manager's internal focused-frame state before
  dispatching, per the existing "Push and pull are synchronised"
  requirement.
- MUST dispatch `frame_changed` carrying the new `frame_id` (and
  the same `session_id`/`thread_id` accessors return).
- MUST NOT issue any DAP request. Frame focus is a UI-level concept
  the manager already tracks via `current_frame()`; mutating it is
  consistent with the manager's existing role as the single source
  of truth for live session state. The "No UI, no DAP request
  orchestration" requirement is preserved.
- MUST raise a clear error if the supplied `frame_id` is not a frame
  the manager has observed via its own internal `after.stackTrace`
  listener for the focused thread. The known-frame set is
  populated *by the manager*, not by callers — there is no
  `observe_frames(...)` push helper. The pattern mirrors what
  `add-breakpoints-view` already uses for `after.set*Breakpoints`
  observation: the manager subscribes to `dap.listeners` under its
  existing `LISTENER_KEY`, projects the response into internal
  state, and consumes that state during validation. See the
  "Internal observation of stackTrace responses" requirement in
  the capability spec.

**Alternative considered:** have the view re-emit a synthetic
`frame_changed` event by re-entering the session manager's
dispatcher. **Rejected:** subscribers may not synthesise events;
that would make the event stream's invariants (focused-thread
stickiness, single source of truth) impossible to reason about.

**Alternative considered:** have the view directly call
`require("dap").session().set_frame(...)` or equivalent.
**Rejected:** `nvim-dap` exposes no Lua-callable frame mutator
that fires its own listeners cleanly. The session manager is the
right owner.

**Alternative considered:** add an `observe_frames(thread_id, frame_ids)`
helper so the view pushes observed frame ids into the manager.
**Rejected:** the manager has historically been a one-way sink —
it observes `nvim-dap`, dispatches events, and exposes pull
accessors. A caller-side write surface (even a "narrow" one) sets
a precedent every subsequent `focus_*` mutator would follow, and
the manager's "single source of truth" role degrades into
"shared mailbox." Observing `after.stackTrace` internally costs
the same lines of code and preserves the existing direction of
information flow.

### D2. Render shape: thread is the parent, frames are the children

The view renders one top-level row per *known stopped or
recently-stopped* thread of the focused session, with the thread's
frames as children. The focused thread (per
`session.current_thread()`) is rendered expanded by default; other
stopped threads render collapsed. Running threads do not render.

**Alternative considered:** flatten — render only the focused
thread's frames. **Rejected:** the session-manager spec's
"Stopped on a non-focused thread while focused thread still
stopped" scenario explicitly requires the view to surface
additional pauses. A flat render hides them.

**Alternative considered:** render every thread, including
running threads with a "(running)" affordance. **Rejected:** the
session manager's pull accessors don't enumerate threads, and
issuing a `threads` DAP request on every `stopped` to enumerate
them violates §3.4. Phase 1 ships with "threads we have seen
stopped" only; a follow-up may add an explicit "enumerate
threads" affordance.

### D3. Lazy `stackTrace` paging

On every consumed event (other than `continued`/`session_terminated`),
the view issues exactly one `stackTrace` request for the focused
thread with `startFrame = 0` and `levels = eager_window`
(configurable, default 20). For non-focused stopped threads the
view does NOT eager-fetch; their frames are fetched on `expand`.

Past the first page, when the response's `totalFrames` exceeds
the frames already fetched (or `totalFrames` is unset and the
response is a full page), the view appends a synthetic "Load
more (<n> remaining)" row. Activating `load-more` issues one
`stackTrace` with `startFrame = <next offset>` and
`levels = page_size` (configurable, default 50).

This is the variables-view paging shape (`variables-view-spec.md`,
"Paged fetching for large lists") transplanted to `stackTrace`.
`load-more` is registered locally on the stack view's action
module, NOT added to `conventions.actions` — paging is
per-view-specific, as variables-view's spec explicitly preserves.

### D4. `frame_changed` and `thread_changed` semantics

- `stopped` for the focused thread → re-issue the focused thread's
  `stackTrace` and re-render. Preserve expansion state for any
  non-focused-thread rows by thread id.
- `frame_changed` → no `stackTrace` re-issue (the frames are
  unchanged); only update which frame row renders as "current"
  (extmark emphasis) and rewind the cursor if it was on the
  previously-current frame. If the new `frame_id` is not in the
  currently rendered page (e.g. user invoked `dap.up` past the
  end of the eager window), the emphasis is dropped from rendered
  rows; the view does NOT auto-fetch the containing page — the
  load-more affordance remains the user's explicit path forward.
- `thread_changed` → re-issue the focused thread's `stackTrace`
  for the new focused thread; collapse the previously focused
  thread's row.
- `continued` → grey the tree (mirror variables-view D9 grey-on-
  continue) and issue no requests.
- `session_terminated` (the canonical event-kind name; the spec
  uses `session_terminated` per `session.events`, never the
  shorthand `terminated`) → clear tree, render `no-session` empty
  state.

### D5. Expansion-state preservation: by thread id and by frame id

Same-session preservation (the only kind that makes sense for the
stack view, since frame ids change every `stopped`):

- Expansion of *thread rows* persists across `stopped` events of
  the same `session_id`, keyed by `thread_id`.
- Expansion of *individual frames* is not a thing here — frames
  are leaves; only their thread parent expands. (Contrast
  variables-view, where every variable can have children.)
- `frame_changed` does NOT collapse anything; it only re-emphasises.
- `thread_changed` collapses the previously focused thread's row
  and expands the new focused thread's row.

This is structurally simpler than variables-view's structural-path
matching because the data model is one level shallower.

### D6. `jump-to-frame` is a side-effecting human action — no confirmation required

Per `project.md` §3.2, side-effecting *agent* tools require a
confirmation flow; *human* tools triggered by explicit user action
do not. `jump-to-frame` is a human tool: the user puts the cursor
on a frame row and invokes the named action (via a keybind owned
by `add-debugger-keybinds`). It calls `session.focus_frame(...)`,
which dispatches `frame_changed`, which is observed by every
view. No agent surface is involved. No confirmation flow is
required, but the proposal records the §3.2 distinction explicitly
so the contrast with agent-set-frame (if ever proposed later)
remains visible.

### D7. Highlights — reuse `DapperVariables*`, do not parallel-name

The view uses the variables-view highlight groups verbatim:
`DapperVariablesMeta` for path/line annotations and for the
focused-frame emphasis, `DapperVariablesName` for frame names,
`DapperVariablesError` for error rows. No `DapperStack*` family is
introduced. The conventions module's published groups are the
shared surface; if a stack-specific semantic emerges later
(e.g. async-boundary frames in JS), a follow-up proposal can
introduce a single new group, but it does not happen in v1.

### D8. Source location lives on the frame, not on individual variables

`jump-to-source` for a frame row uses `StackFrame.source.path` and
`StackFrame.line` (+ optional `column`). The "previously focused
source window" bookkeeping is identical to variables-view's
(re-used contract from the conventions module's `jump_to_source`
field). No new mechanism.

## Risks / Trade-offs

- **[Risk] `focus_frame(frame_id)` accepts any integer, including
  ids the manager has never observed.** A misbehaving caller could
  drive `current_frame()` into a junk state. → **Mitigation:** the
  spec requires the manager to validate the id against the per-
  thread known-frame set it maintains via its own internal
  `after.stackTrace` listener (per the "Internal observation of
  stackTrace responses" requirement). The manager does NOT
  pre-fetch frames and does NOT expose any caller-side push
  helper; the set is populated as a side-effect of `dap.listeners`
  observation, identical in shape to the `after.set*Breakpoints`
  pattern `add-breakpoints-view` already uses. This preserves the
  manager's "single source of truth" role: views read, dispatch a
  write via `focus_frame`, and never inject observation data.

- **[Risk] `jump-to-frame` followed instantly by a real
  `frame_changed` from `nvim-dap` (e.g. user presses `dap.down` at
  the same instant) can race.** → **Mitigation:** the manager's
  existing "Push and pull are synchronised" requirement covers
  this — whichever transition lands last wins, and views' generation
  counters (variables-view D5 / stable-response-rejection) drop
  superseded responses. No new mechanism.

- **[Risk] Non-focused-thread frames fetched on expand may race
  against a `continued` for that thread.** → **Mitigation:**
  generation-counter rejection per the variables-view contract,
  transplanted verbatim. The spec requires it.

- **[Risk] `totalFrames` is optional in DAP; some adapters return
  it, others don't.** → **Mitigation:** mirror variables-view's
  "full page implies more might exist" heuristic — if the response
  size equals the requested `levels` and `totalFrames` is absent,
  show a "Load more" affordance optimistically; if it shows zero
  remaining, the next page's empty response removes the row.

- **[Risk] Adding `focus_frame` plus an `after.stackTrace` listener
  to the session manager increases its surface area, edging toward
  "orchestration."** → **Mitigation:** document `focus_frame` as a
  *state-mutation* API only — no DAP request, no buffer work, no
  side-effecting listener registration beyond observation. The
  `after.stackTrace` listener is pure observation under the
  manager's existing `LISTENER_KEY` and is structurally identical
  to the `after.set*Breakpoints` listener `add-breakpoints-view`
  adds. The "No UI, no DAP request orchestration" requirement is
  unchanged because the manager already tracks focused-frame state
  internally and already observes adapter chatter via
  `dap.listeners`; this change just adds one more observation
  point and one more mutator. If the surface grows in future
  (e.g. `focus_thread`, `focus_session`), a follow-up proposal must
  justify each addition the same way.

## Open Questions

- **Should the stack view render async-boundary markers in JS
  stacks?** `vscode-js-debug` emits virtual frames marking
  awaited-call boundaries. Useful for Story A (logical async
  reconstruction). Deferred to a follow-up; the spec commits to
  rendering every frame the adapter emits, with no extra semantic.
- **Should the view render the focused thread's name in the
  buffer (a header row above the frames)?** Open; the
  conventions module doesn't dictate header rows. The spec
  commits to "yes, one line, using `DapperVariablesMeta`" for v1
  consistency with variables-view's empty-state line styling.
- **Should `jump-to-frame` move the cursor in the source window
  to the frame's source location too?** The proposal commits to
  *yes* — invoking `jump-to-frame` from the stack view performs
  the equivalent of `focus_frame` + `jump-to-source` in one
  action, because users almost always want both. A separate
  `set-focus-only` action is not introduced in v1.
