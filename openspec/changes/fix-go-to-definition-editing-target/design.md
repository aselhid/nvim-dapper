## Context

Dapper view actions that open source locations currently implement target
window selection inside each view. The existing specs describe this as the
"previously focused source window" with a fallback to the first non-panel
window. In practice, fallback selection can still choose a Dapper-owned console
window because it is not the initiating panel window, sending source navigation
to the console buffer instead of the editing buffer.

## Goals / Non-Goals

**Goals:**

- Make source navigation target an editing/source window, not Dapper panel or
  console windows.
- Keep stack, variables, watches, and breakpoints source-navigation behavior
  consistent.
- Preserve the existing source opening and cursor placement semantics once a
  target editing window is resolved.

**Non-Goals:**

- Change keymap names, action names, or view dispatch APIs.
- Change console behavior except that it is ineligible as a source-navigation
  target.
- Introduce a new dependency or broad panel layout rewrite.

## Decisions

1. Treat "editing source window" as a stricter target class than "not the
   initiating panel window".

   A candidate window is eligible only if it is valid, belongs to the current
   tabpage, and does not display a Dapper-owned scratch/view buffer. This
   directly excludes the console buffer and any other Dapper view buffer.

   Alternative considered: keep using the first window that is not the current
   panel window. This is the current failure mode because a different Dapper
   pane can satisfy that check.

2. Apply the same eligibility rule to both the stored candidate and fallback
   search.

   Validating only fallback windows would still allow a stale stored candidate
   to point at the console if focus bookkeeping captured it. Applying one rule
   in both places keeps behavior predictable.

   Alternative considered: special-case the console view. That fixes the
   reported case but leaves the same bug open for stack, variables, watches, or
   breakpoints buffers in split-panel layouts.

3. Keep the implementation local and small, with a shared helper only if it
   reduces duplication.

   The affected views already own their action dispatch and cursor placement.
   A tiny helper for "is this an editing source window?" or "resolve source
   target window" is acceptable, but a larger navigation service is out of
   scope for this bug fix.

   Alternative considered: move all source navigation into
   `view-conventions`. That module currently publishes policy data rather than
   executable behavior, so moving runtime logic there would be a larger
   architectural change.

## Risks / Trade-offs

- Some users may have non-file editing buffers that should remain valid source
  targets. Mitigation: exclude Dapper-owned scratch/view buffers rather than
  requiring a named file buffer.
- Window eligibility can drift if future Dapper views use different buffer
  markers. Mitigation: tests should construct a console/window case and assert
  that source navigation skips it.
- Four views have similar code paths. Mitigation: add focused tests for the
  shared failure case and consider a small helper if implementation duplication
  becomes error-prone.
