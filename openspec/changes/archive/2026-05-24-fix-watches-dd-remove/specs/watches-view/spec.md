## MODIFIED Requirements

### Requirement: Named-action surface

The view module SHALL expose `view.action(name, handler)` and
`view.dispatch(name, ctx)`. The following actions MUST be
registered by the view at module setup:

- `expand` — expand the expandable row at the cursor (watch
  or child variable).
- `collapse` — collapse the row at the cursor.
- `expand-all-children` — expand the row at the cursor and
  all its already-fetched children.
- `collapse-all-children` — collapse the row and its
  descendants.
- `jump-to-source` — open the source location for the child
  variable row at the cursor (watch top-level rows
  notify-and-no-op).
- `retry` — re-issue the failed request associated with the
  row at the cursor.
- `load-more` — issue the next page for the load-more row at
  the cursor.
- `add-watch` — prompt via `vim.ui.input` (optionally
  pre-filled via `ctx.prefill`) for a new expression and
  append it to the list.
- `remove-watch` — remove the top-level watch at the cursor,
  or remove `ctx.index` when an explicit index is supplied.
  The action MUST no-op when the cursor row is not a
  top-level watch row.
- `edit-watch-expression` — prompt via `vim.ui.input`
  pre-filled with the current expression; replace on submit;
  no-op on cancel.

The view MUST NOT install any keymaps for these actions.
Invoking `view.dispatch(name)` for an unregistered name MUST
raise a clear error naming the missing action.

The three list-mutation actions are human tools per
`project.md` §3.2. They MUST NOT show a confirmation prompt;
the `vim.ui.input` prompt for `add-watch` and
`edit-watch-expression` is used only to collect the
expression text, not to confirm the action. Empty submits for
`add-watch` and `edit-watch-expression` are no-ops; cancel is
a no-op.

#### Scenario: Module setup registers the ten actions
- **WHEN** the view module is loaded and `setup({})` is
  invoked
- **THEN** `view.list_actions()` returns a table containing
  exactly the names `"expand"`, `"collapse"`,
  `"expand-all-children"`, `"collapse-all-children"`,
  `"jump-to-source"`, `"retry"`, `"load-more"`,
  `"add-watch"`, `"remove-watch"`,
  `"edit-watch-expression"`

#### Scenario: View installs no keymaps
- **WHEN** the view is mounted and `on_focus` returns
- **THEN** the view's buffer has no buffer-local keymaps
  installed by the view module

#### Scenario: Dispatch on unknown action raises
- **WHEN** `view.dispatch("nope", ctx)` is invoked
- **THEN** the call raises an error identifying the unknown
  action

#### Scenario: List-mutation actions show no confirmation prompt
- **WHEN** the user invokes `remove-watch` on a row
- **THEN** the view does not call `vim.ui.select` or any
  other confirmation surface before removing the watch
- **AND** the action is identified in the spec as a *human*
  side-effecting tool per `project.md` §3.2

#### Scenario: add-watch with empty submit is a no-op
- **WHEN** the user invokes `add-watch` and submits an empty
  string at the `vim.ui.input` prompt
- **THEN** the in-memory list is unchanged
- **AND** the on-disk file is not rewritten

#### Scenario: add-watch with cancel is a no-op
- **WHEN** the user invokes `add-watch` and cancels the
  `vim.ui.input` prompt
- **THEN** the in-memory list is unchanged
- **AND** the on-disk file is not rewritten

#### Scenario: add-watch with non-empty submit appends and re-evaluates
- **WHEN** the user invokes `add-watch` with expression `e`
  and a session is paused
- **THEN** `e` is appended to the in-memory list
- **AND** the on-disk file is rewritten atomically
- **AND** exactly one `evaluate` request is issued for `e`
  with `context = "watch"` and `frameId = current_frame()`
  captured at issue time (not at response time)
- **AND** the generation counter is bumped before the request
  is issued (so a subsequent step that arrives between issue
  and response advances the generation and the response is
  dropped per the stale-response rule)

#### Scenario: edit-watch-expression replaces and re-evaluates
- **WHEN** the user invokes `edit-watch-expression` on the
  watch at index 1, submits a new expression `e2`, and a
  session is paused
- **THEN** the watch at index 1 becomes `e2`
- **AND** any prior child-tree state for that index is
  discarded
- **AND** exactly one `evaluate` request is issued for `e2`

#### Scenario: remove-watch removes and persists by explicit index
- **WHEN** the user invokes `remove-watch` with `ctx.index`
  set to watch index 2 (out of three)
- **THEN** the in-memory list has two entries
- **AND** the on-disk file is rewritten atomically
- **AND** no DAP request is issued

#### Scenario: remove-watch removes and persists from cursor watch row
- **WHEN** the watches view has three watches and the cursor
  is on the second top-level watch row
- **AND** the user invokes `remove-watch` through the view
  keymap dispatch path with only `ctx.win`
- **THEN** the second watch is removed from the in-memory list
- **AND** the on-disk file is rewritten atomically
- **AND** no DAP request is issued

#### Scenario: remove-watch no-ops on child variable row
- **WHEN** the cursor is on a child variable row inside an
  expanded watch
- **AND** the user invokes `remove-watch` through the view
  keymap dispatch path with only `ctx.win`
- **THEN** the in-memory watch list is unchanged
- **AND** the on-disk file is not rewritten
- **AND** no DAP request is issued
