## Context

The breakpoints view renders source breakpoints from the session manager's
accessors. The session manager periodically re-seeds source-breakpoint state
from `require("dap.breakpoints").get()`, which is `nvim-dap`'s canonical local
breakpoint store and the owner of source-buffer breakpoint signs.

The current `remove` action for a source-breakpoint row builds a
`setBreakpoints` request with that row excluded, but it does not update
`dap.breakpoints`. The immediate rendered list can therefore hide the row, while
the underlying local breakpoint remains armed. Any later re-seed from
`dap.breakpoints` can restore the row.

## Goals / Non-Goals

**Goals:**

- Make `remove` on a source-breakpoint row permanently remove the breakpoint
  from the user-visible Dapper list and from `nvim-dap`'s local breakpoint
  store/signs.
- Preserve the existing adapter mutation path: the view still issues the
  serialized `setBreakpoints` request with the removed row excluded.
- Add regression coverage that exercises a later re-sync from
  `dap.breakpoints.get()` after removal.

**Non-Goals:**

- Change function-breakpoint or exception-filter behavior. These are not
  re-seeded from the source breakpoint store that causes this bug.
- Add new keymaps, user options, or confirmation prompts.
- Rework breakpoint ownership between the session manager and the view.

## Decisions

### D1. Remove from `dap.breakpoints` as part of the source-row mutation

The source breakpoint `remove` action will update `nvim-dap`'s local
breakpoint store before issuing the existing adapter request. If the row has an
adapter id, the action should prefer `dap.breakpoints.remove_by_id(id)` because
it matches the server-identified row. If there is no id or the helper is
unavailable, the action should resolve the row's source path to a loaded buffer
and call `dap.breakpoints.remove(bufnr, line)`.

This keeps Dapper aligned with the same store that source-buffer breakpoint
keymaps use. It also clears the source-buffer sign through `nvim-dap`'s normal
breakpoint APIs.

Alternative considered: only remove the row from Dapper's session-manager
state. That would leave the canonical `dap.breakpoints` entry in place, so the
next sync could recreate the bug.

Alternative considered: stop merging or re-seeding from `dap.breakpoints` after
`setBreakpoints`. That would weaken existing behavior for disabled breakpoints,
which relies on `dap.breakpoints` to keep disabled source rows visible when
`show_disabled = true`.

### D2. Keep the adapter request path unchanged

After updating the local store, the view will continue to enqueue the existing
`setBreakpoints` request for the source path with the removed row excluded.
This preserves the active adapter contract and the current single-in-flight
request queue.

If the adapter request fails, existing in-tree failure rendering remains the
user-facing error path. The local store has already been changed, which matches
the behavior users expect from local breakpoint commands: the source sign is
removed immediately, and adapter synchronization is reported separately if it
fails.

## Risks / Trade-offs

- Local store removal before adapter success could briefly disagree with an
  adapter that rejects the request. Mitigation: keep the existing failure
  annotation and retry behavior so the row/action failure is visible.
- Resolving path to buffer can fail if the source buffer is unloaded and the
  row has no adapter id. Mitigation: prefer id-based removal; use path/line only
  as a fallback, and still issue the adapter request with the row excluded.
- Test helpers currently stub `dap.breakpoints` mostly as a read accessor.
  Mitigation: extend the helper narrowly enough to model the remove behavior
  needed by this regression.
