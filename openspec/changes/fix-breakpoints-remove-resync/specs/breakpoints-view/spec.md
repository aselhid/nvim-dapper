## MODIFIED Requirements

### Requirement: Named-action surface

The view module SHALL expose `view.action(name, handler)` and
`view.dispatch(name, ctx)`. The following action names MUST be
registered by the view itself at module setup:

- `expand` — expand the parent row at the cursor.
- `collapse` — collapse the parent row at the cursor.
- `expand-all-children` — expand the parent at the cursor.
- `collapse-all-children` — collapse the parent at the cursor.
- `jump-to-source` — open the source location for the row at the
  cursor (source-breakpoint rows and function-breakpoint rows
  that resolve to a source; exception filters and parent rows
  notify-and-no-op).
- `retry` — re-issue the failed side-effecting request associated
  with the row at the cursor.
- `toggle-enabled` — flip the `enabled` flag of the breakpoint at
  the cursor and issue the corresponding `set*Breakpoints`
  request.
- `remove` — drop the breakpoint at the cursor and issue the
  corresponding `set*Breakpoints` request with the row excluded.
  For source-breakpoint rows, `remove` MUST also delete the
  matching entry from `nvim-dap`'s canonical local breakpoint
  store/signs before any future Dapper re-sync from
  `require("dap.breakpoints").get()`.
- `edit-condition` — prompt via `vim.ui.input` for a new
  condition expression and issue the corresponding
  `set*Breakpoints` request. Empty input clears the condition;
  cancellation is a no-op.

The view MUST NOT install any keymaps for these actions. Binding
is the responsibility of `add-debugger-keybinds`. Invoking
`view.dispatch(name)` for an unregistered name MUST raise a clear
error naming the missing action.

The three side-effecting actions (`toggle-enabled`, `remove`,
`edit-condition`) are human tools triggered by explicit user
action. Per `project.md` §3.2, they MUST NOT show a confirmation
prompt; the §3.2 confirmation-flow requirement applies to
*agent*-proposed side-effects, not to user-keybind-driven actions.

#### Scenario: Module setup registers the nine actions
- **WHEN** the view module is loaded and `setup({})` is invoked
- **THEN** `view.list_actions()` returns a table containing
  exactly the names `"expand"`, `"collapse"`,
  `"expand-all-children"`, `"collapse-all-children"`,
  `"jump-to-source"`, `"retry"`, `"toggle-enabled"`, `"remove"`,
  `"edit-condition"`

#### Scenario: View installs no keymaps
- **WHEN** the view is mounted and `on_focus` returns
- **THEN** the view's buffer has no buffer-local keymaps
  installed by the view module
- **AND** no global keymaps with `<Plug>(DapperBreakpoints...)`
  or similar plug-style mappings have been defined by the view

#### Scenario: Dispatch on unknown action raises
- **WHEN** `view.dispatch("nope", ctx)` is invoked
- **THEN** the call raises an error identifying the unknown
  action

#### Scenario: Side-effecting actions show no confirmation prompt
- **WHEN** the user invokes `toggle-enabled`, `remove`, or
  `edit-condition` on a row
- **THEN** the view does not call `vim.ui.select`,
  `vim.ui.input` (for `toggle-enabled`/`remove`), or any other
  confirmation surface before issuing the
  `set*Breakpoints` request
- **AND** the action is identified in the spec as a *human*
  side-effecting tool per `project.md` §3.2
- **AND** `edit-condition` does use `vim.ui.input` — but only to
  collect the new expression text, not to confirm the action

#### Scenario: Side-effecting actions notify-and-no-op with no session
- **WHEN** no session is active and the user invokes
  `toggle-enabled`, `remove`, or `edit-condition` on a row
- **THEN** the view emits `vim.notify` at info level identifying
  that a session is required
- **AND** issues no DAP request

#### Scenario: Source remove persists across canonical breakpoint re-sync
- **WHEN** a source-breakpoint row is removed with `remove`
- **AND** `nvim-dap`'s local breakpoint store previously contained
  that breakpoint
- **THEN** the view deletes the matching local breakpoint entry
  and source-buffer sign from `nvim-dap`
- **AND** the view issues a `setBreakpoints` request for the
  source path with the removed row excluded
- **AND** a later Dapper re-sync from
  `require("dap.breakpoints").get()` does not restore the removed
  breakpoint

#### Scenario: edit-condition with empty input clears the condition
- **WHEN** the user invokes `edit-condition` on a row and submits
  an empty string at the `vim.ui.input` prompt
- **THEN** the view issues a `set*Breakpoints` request with
  `condition = nil` for that breakpoint

#### Scenario: edit-condition with cancellation is a no-op
- **WHEN** the user invokes `edit-condition` and cancels the
  `vim.ui.input` prompt
- **THEN** the view issues no DAP request
- **AND** the breakpoint is unchanged
