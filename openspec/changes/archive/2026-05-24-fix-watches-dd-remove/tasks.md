## 1. Regression Tests

- [x] 1.1 Add a cursor-dispatch regression proving `remove-watch` with only `ctx.win` removes the top-level watch under the cursor and persists the updated list.
- [x] 1.2 Add a cursor-dispatch regression proving `remove-watch` with only `ctx.win` no-ops on an expanded child variable row without rewriting persistence or issuing DAP requests.
- [x] 1.3 Add a cursor-dispatch regression proving `remove-watch` works on top-level watch rows rendered before evaluate results are available.

## 2. Implementation

- [x] 2.1 Update the watches `remove-watch` handler to prefer explicit `ctx.index`, then fall back to the resolved cursor node only when it is a top-level watch row.
- [x] 2.2 Preserve existing successful-removal side effects: update in-memory watches, atomically persist, bump generation, request redraw, and issue no DAP requests.
- [x] 2.3 Preserve top-level watch row identity for placeholder render modes used while running or before watch evaluation resolves.

## 3. Verification

- [x] 3.1 Run the focused watches tests covering cursor dispatch and mutations.
- [x] 3.2 Run relevant lint/static checks for the touched Lua files if available.
- [x] 3.3 Run `openspec status --change "fix-watches-dd-remove"` and confirm all implementation tasks are updated before archiving.
- [x] 3.4 Re-run focused watches cursor dispatch and mutation tests after the placeholder-row fix.
