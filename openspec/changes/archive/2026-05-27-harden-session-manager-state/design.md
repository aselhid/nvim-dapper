## Context

The session manager is the single source of truth for DAP lifecycle, focused session, focused thread, focused frame, breakpoint snapshots, and the display status consumed by the panel statusline. The current implementation keeps several pieces of state at a coarser scope than the DAP model: frame validation is keyed only by `threadId`, focused-frame state is single-valued per session, and some DAP event defaults are interpreted as Lua falsey values. It also derives status metadata from whichever DAP session is currently focused, which can be an internal child target rather than the user-facing root debug configuration. Those choices are easy to miss in simple single-session tests but can surface as inconsistent UI state with parallel sessions, multi-thread debugging, child target sessions, or adapters that omit optional fields.

The change keeps the public API intact and hardens the internal state model so push events and pull accessors continue to agree under these edge cases.

## Goals / Non-Goals

**Goals:**

- Preserve the existing session-manager public API and event stream.
- Make focused thread/frame state internally consistent across multi-thread transitions.
- Isolate stack-frame validation by both session and thread.
- Follow DAP defaults for `continued` and handle optional `stopped.threadId` defensively.
- Keep statusline metadata anchored to the user-facing root/top-level debug session while still reflecting focused child-target state for pause/running transitions.
- Prevent callers from mutating manager-owned breakpoint records through accessor return values.
- Bring type annotations and subscription-order documentation into alignment with runtime behavior.

**Non-Goals:**

- Do not introduce new DAP requests or prefetch stack/scopes/variables from the manager.
- Do not add UI behavior or view-specific state.
- Do not change how downstream views subscribe or pull state.
- Do not redesign breakpoint mutation queues; this only hardens the manager's snapshot surface.

## Decisions

1. Scope known-frame sets as `known_frames[session_id][thread_id]`.

   Frame ids are adapter-assigned and thread ids are only meaningful within a DAP session. A session/thread key prevents one session's stackTrace response from validating another session's `focus_frame()` call. The alternative, keeping the current thread-only key and clearing more aggressively on focus changes, would still be fragile when two sessions have overlapping thread ids and late stackTrace responses arrive.

2. Track stopped frames per thread inside each session entry.

   The focused `entry.frame_id` remains the pull-accessor value, but non-focused stopped threads need their own last-known frame so refocus after focused-thread death can report the replacement thread's frame. The alternative, asking nvim-dap for the stack at refocus time, would violate the manager's no-request contract.

3. Normalize DAP event payloads at the listener boundary.

   `continued.allThreadsContinued == nil` is treated as `true`; only explicit `false` means a single thread continued. `stopped.threadId == nil` is handled without writing into `stopped_threads[nil]`. Normalizing at listener entry keeps the core state transitions simpler and avoids scattering DAP default rules.

4. Return snapshot records from breakpoint accessors.

   Accessors should return arrays that downstream views may sort or decorate without mutating manager state. Shallow record copies are sufficient because the exposed breakpoint and exception-filter records are scalar fields; use deeper copying only if nested fields become part of the public shape later.

5. Separate operational focus from display identity for `current_status()`.

   `current_session()`, `current_thread()`, and `current_frame()` continue to describe the operational focus used by variables, stack, watches, and console fetches. `current_status()` should combine the focused session's live state (`running`, `paused`, location/reason when applicable) with display metadata from the nearest live root/top-level session in the same hierarchy. For js-debug/browser-style child target sessions, this keeps the statusline showing the configured debug profile instead of transient target names such as `about:blank`. The alternative, special-casing the string `about:blank`, would be brittle and adapter-specific; the root/top-level display identity is the more general boundary.

6. Treat root/top-level termination as authoritative for status display when only internal children remain.

   When a root/top-level session terminates and no other top-level user session is live, `current_status()` should surface the stopped root metadata rather than a running internal child target that has not emitted its own termination yet. Operational session tracking can still observe the child until nvim-dap sends its termination event, but the statusline should describe the user-visible debug run. The alternative, making the session manager forcibly delete child entries on root termination, risks dropping late events; this design only changes the display snapshot.

7. Clarify subscriber ordering as per-subscriber FIFO only.

   Multiple handlers registered under the same `subscriber_id` keep FIFO order. Cross-subscriber order is not part of the public contract; consumers must not rely on one view's subscriber running before another. This matches the keyed-subscription model and avoids introducing global ordering dependencies between unrelated views.

## Risks / Trade-offs

- State migration risk -> Existing tests may assume single frame state. Add focused-thread-exit tests that assert both `current_thread()` and `current_frame()` after refocus.
- Late stackTrace responses -> A late response from an old session/thread could repopulate known frames. Guard stackTrace projection with the session id and existing live-session entry, and clear per-session state on termination.
- Optional `stopped.threadId` ambiguity -> Without a thread id the manager cannot establish a focused thread. Dispatch an event carrying the raw stop reason but leave focused-thread accessors unchanged unless a concrete thread id exists.
- Child-session display ambiguity -> Some adapters expose meaningful child session names. Prefer root display metadata by default, but keep state/location/reason from the focused child so the statusline still shows the current paused/running condition.
- Orphan child targets after root termination -> Late child events may arrive after the root has stopped. Keep tracking them internally but do not let them override the root stopped status when no other top-level session remains.
- Snapshot allocation overhead -> Copying breakpoint rows allocates on each accessor call. Breakpoint lists are small relative to debug UI work, and correctness/isolation is more important than retaining mutable references.
