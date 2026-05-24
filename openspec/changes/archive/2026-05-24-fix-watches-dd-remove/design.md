## Context

The watches view exposes named actions and the keymap layer binds `dd` to
`remove-watch` by dispatching with the current window in `ctx.win`. Direct
tests can pass `ctx.index`, but the real keymap path does not. The render
path already records cursor-row nodes in `last_row_nodes`, and top-level
watch rows already carry watch identity metadata.

## Goals / Non-Goals

**Goals:**

- Make the default `dd` mapping remove the top-level watch under the cursor.
- Keep explicit `ctx.index` dispatch working for tests and programmatic use.
- Ensure `remove-watch` no-ops on child variable rows and placeholder rows.
- Preserve existing persistence, generation bumping, redraw, and zero-DAP
  behavior for successful removal.

**Non-Goals:**

- Do not add confirmation prompts.
- Do not change keymap defaults or the keymap merge layer.
- Do not change watch persistence format or evaluation behavior.
- Do not make child variable rows removable through `remove-watch`.

## Decisions

Use the existing row-node resolver instead of teaching keymaps about watch
indices. The keymap layer should continue to dispatch generic view actions
with `{ win = current_win }`; the watches view owns the mapping from cursor
row to domain object.

Keep explicit index precedence. If `ctx.index` is present and valid, the
handler removes that index as it does today. Otherwise, it examines the
resolved node passed by `actions.dispatch` and uses `node.index` only when
`node.__watch_row == true`. This keeps direct callers stable while fixing
the interactive path.

Treat non-watch rows as a no-op. Expanded child variable rows can have their
own indexes or variable references, but they do not represent entries in the
watch list. Requiring the top-level watch marker prevents accidental list
mutation while a user is inspecting children.

## Risks / Trade-offs

- Cursor node metadata could be missing in non-tree render states -> no-op,
  which is preferable to deleting the wrong watch.
- Existing tests mostly cover explicit-index dispatch -> add cursor-driven
  regression coverage around the real dispatch path.
- If future render states add removable watch rows, they must provide the
  same top-level watch marker and index.

## Migration Plan

No migration is required. Existing user configuration and persisted watch
files remain valid. Rollback is limited to reverting the handler and tests.

## Open Questions

None.
