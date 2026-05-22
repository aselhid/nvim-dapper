## MODIFIED Requirements

### Requirement: View-local keybinds install on mount by default

Each Phase 1 view's `on_mount` callback SHALL call `require("nvim-dapper.keymaps").apply_view_keymaps(buf, view_id)` for the five bundled views — `variables`, `stack`, `breakpoints`, `watches`, `console`. (Was: six bundled views including `repl` and `output`; those view ids are retired by this change.) All other clauses of this requirement — installer call shape, mapping options, RHS dispatcher contract, idempotency via `b:dapper_keymaps_installed` — are unchanged.

### Requirement: Default view-local keymaps follow Neovim list-view idiom

The keymap defaults exposed at `require("nvim-dapper.keymaps").defaults.<view_id>` SHALL bind the following keys to each view's registered actions (and MUST be a no-op for actions the view does not register).

- **Universal (any view that registers them)**:
  - `<CR>`, `o`, `<2-LeftMouse>` → `jump-to-source`
  - `<Tab>`, `l` → `expand` (if the cursor row is collapsible) /
    `collapse` (if expanded). The wrapper SHALL dispatch
    `expand` first; if the dispatch returns "already-expanded"
    sentinel, it SHALL dispatch `collapse` instead. View-local
    semantics: a single key toggles.
  - `h` → `collapse`
  - `zR` → `expand-all-children`
  - `zM` → `collapse-all-children`
  - `r` → `retry`
  - `]p` → `load-more` (paging)
  - `L` → `cycle-view-next` — cycle to the next registered view
    (wraps from last to first). Dispatches to `panel.cycle_view("next")`
    directly; does NOT route through the view's own `dispatch()`.
  - `H` → `cycle-view-prev` — cycle to the previous registered view
    (wraps from first to last). Dispatches to `panel.cycle_view("prev")`
    directly.
- **stack view additionally**:
  - `<CR>` → dispatches `jump-to-frame` FIRST; if not on a frame
    row, falls through to `jump-to-source`
  - `<C-]>` → `jump-to-frame`
- **breakpoints view additionally**:
  - `t` → `toggle-enabled`
  - `dd` → `remove`
  - `e` → `edit-condition`
- **watches view additionally**:
  - `a` → `add-watch`
  - `dd` → `remove-watch`
  - `e` → `edit-watch-expression`
- **console view additionally**:
  - `<CR>` (insert mode) → `submit`
  - `<C-p>` (insert mode) → `recall-previous`
  - `<C-n>` (insert mode) → `recall-next`
  - `<C-l>` → `clear-console`

The defaults table MUST NOT expose a `repl` or `output` view-id key
(both view ids are released as part of the
`unify-output-and-repl-as-console` change). User configurations that
pass overrides under those keys MUST raise a clear error at
`setup()` time naming the removed view ids and pointing at
`console` as the replacement. User configurations that target the
action names `clear-transcript` or `clear-output` MUST raise a clear
error naming `clear-console` as the replacement.

The defaults MUST NOT bind any key in the user's `<leader>d?`
namespace (reserved for AI features per `project.md` §3.10) and MUST
NOT bind any function key (`<F1>`..`<F12>`); function keys are
reserved for the opt-in global layer.

#### Scenario: Variables view default keymaps
- **GIVEN** the variables view is mounted with default config
- **WHEN** the user is in normal mode in the variables buffer and
  presses `<CR>` on a row representing variable `x`
- **THEN** `views.variables.dispatch("jump-to-source")` is invoked
- **AND** pressing `l` on a collapsible row invokes
  `dispatch("expand")` and the row expands
- **AND** pressing `h` on the same expanded row invokes
  `dispatch("collapse")` and the row collapses

#### Scenario: Stack view jump-to-frame precedence
- **GIVEN** the stack view is mounted and the cursor sits on a frame row
- **WHEN** the user presses `<CR>`
- **THEN** `views.stack.dispatch("jump-to-frame")` is invoked BEFORE `jump-to-source`
- **AND** the user's focused frame in the session manager becomes the targeted frame

#### Scenario: Console view default keymaps
- **GIVEN** the console view is mounted with default config and a paused session
- **WHEN** the user types `1+1` and presses `<CR>` in insert mode
- **THEN** `views.console.dispatch("submit")` is invoked
- **AND** pressing `<C-p>` in insert mode invokes `dispatch("recall-previous")`
- **AND** pressing `<C-n>` in insert mode invokes `dispatch("recall-next")`
- **AND** pressing `<C-l>` in normal mode invokes `dispatch("clear-console")`

#### Scenario: L cycles to the next view; H cycles to the previous view
- **GIVEN** three views `a`, `b`, `c` are registered and `a` is active
- **WHEN** the user presses `L` in normal mode in any view's buffer
- **THEN** `panel.cycle_view("next")` is invoked and view `b` becomes active
- **AND** pressing `L` again switches to `c`, and again wraps back to `a`
- **AND** pressing `H` from `a` wraps to `c` (last registered view)

#### Scenario: Defaults reserve the AI namespace
- **GIVEN** the resolved default keymap table for any view
- **WHEN** the table's keys are inspected
- **THEN** no key begins with the substring `<leader>d` or with `<F` followed by a digit
- **AND** the lint rule `keymap-namespace` enforces this constraint

#### Scenario: Legacy view-id override raises
- **WHEN** the user calls `setup({ keymaps = { repl = { ... } } })` or
  `setup({ keymaps = { output = { ... } } })`
- **THEN** the call raises an error naming the removed view id and pointing at `console`

#### Scenario: Legacy action-name override raises
- **WHEN** the user calls
  `setup({ keymaps = { console = { ["clear-transcript"] = "<C-l>" } } })` or
  `setup({ keymaps = { console = { ["clear-output"] = "<C-l>" } } })`
- **THEN** the call raises an error naming the removed action and pointing at `clear-console`
