# debugger-keybinds Specification

## Purpose
Define nvim-dapper keymap ownership, default view-local mappings,
override behavior, and opt-in global debugger mappings.
## Requirements
### Requirement: Single keymap module owns all installations

The plugin SHALL expose exactly one module path,
`require("nvim-dapper.keymaps")`, that is responsible for every
keymap nvim-dapper installs. No other module in `lua/nvim-dapper/`
MAY call `vim.keymap.set`, `vim.api.nvim_set_keymap`, or
`vim.api.nvim_buf_set_keymap`. Views invoke the module by name from
their `on_mount` callback; the top-level `setup()` invokes it for
the global layer. The module's public surface MUST include:

- `apply_view_keymaps(buf, view_id)` — installs buffer-local maps
  for the named view onto buffer `buf`.
- `apply_global_keymaps(opts)` — installs global maps (no buffer);
  idempotent across repeat invocation.
- `actions()` — returns a frozen table mapping stable debugger
  operation names (e.g. `continue`, `step_over`,
  `toggle_breakpoint`) to zero-argument Lua functions. Users SHALL
  be able to wire their own keymaps to these without depending on
  the `nvim-dap` API surface directly.
- `_reset()` — PRIVATE. Test hook only; clears any global maps the
  module installed and resets idempotency state. Not documented in
  `docs/keymaps.md`.

#### Scenario: Views must not call vim.keymap.set directly
- **WHEN** the static lint runs against `lua/nvim-dapper/views/`
  and `lua/nvim-dapper/panel/`
- **THEN** any direct call to `vim.keymap.set`,
  `nvim_set_keymap`, or `nvim_buf_set_keymap` outside
  `lua/nvim-dapper/keymaps/` raises a `keymap-isolation` violation
- **AND** the only allowed entry point for installing keymaps is
  `require("nvim-dapper.keymaps").apply_view_keymaps` or
  `apply_global_keymaps`

#### Scenario: actions() table is frozen
- **WHEN** a caller assigns into the table returned by
  `keymaps.actions()` (e.g. `actions.continue = nil`)
- **THEN** the assignment raises a clear error and the underlying
  table is unchanged

#### Scenario: Module is independent of nvim-dap private surface
- **WHEN** the `dap-isolation` lint runs against
  `lua/nvim-dapper/keymaps/`
- **THEN** the module is permitted to call `require("dap").continue`,
  `require("dap").step_over`, `require("dap").step_into`,
  `require("dap").step_out`, `require("dap").toggle_breakpoint`,
  `require("dap").set_breakpoint`, `require("dap").clear_breakpoints`,
  `require("dap").restart`, `require("dap").terminate`,
  `require("dap").run_to_cursor`, and `require("dap").repl.execute`
- **AND** any reference to `require("dap").listeners` or
  `require("dap").session` from inside the keymaps module raises a
  `dap-isolation` violation (the keymaps module is not exempt from
  the session-private surface rule)

### Requirement: View-local keybinds install on mount by default

Each Phase 1 view's `on_mount` callback SHALL call `require("nvim-dapper.keymaps").apply_view_keymaps(buf, view_id)` for the five bundled views — `variables`, `stack`, `breakpoints`, `watches`, `console`.
The installer SHALL install one buffer-local mapping per entry in
the view's resolved keymap table using `vim.keymap.set` with options
`{ buffer = buf, nowait = true, silent = true, noremap = true,
desc = "<descriptive label>" }`. Each mapping's RHS MUST be a Lua
function that calls `require("nvim-dapper.views." .. view_id).dispatch(action_name)`
(or, for `submit`/text-editing actions in the REPL, a function
documented under the view's own spec). Installation MUST occur
exactly once per buffer: re-mounting the same buffer MUST NOT
re-install (idempotency check via a buffer-scoped
`b:dapper_keymaps_installed` flag).

#### Scenario: Default keymaps are present after first mount
- **GIVEN** a freshly-set-up nvim-dapper with no `keymaps` option
  passed to any view
- **WHEN** the user runs `:DebugPanel` for the first time and the
  default view's `on_mount` fires
- **THEN** `vim.api.nvim_buf_get_keymap(buf, "n")` contains at
  minimum an entry for each action the view registered via
  `actions.action(name, handler)`
- **AND** invoking each mapped key in normal mode calls the view's
  `dispatch(name)` function with that action name
- **AND** every mapping has `nowait`, `silent`, and a `desc` field
  set

#### Scenario: Re-mount does not re-install
- **GIVEN** a view buffer that has been mounted once
- **WHEN** the same buffer is re-mounted (e.g. view switched away
  and switched back without an unmount in between)
- **THEN** `apply_view_keymaps(buf, view_id)` returns early on the
  second call
- **AND** the buffer's keymap count for normal mode is unchanged
  between the two calls

#### Scenario: Buffer-local scope cleans up automatically
- **GIVEN** a view buffer with installed keybinds
- **WHEN** the buffer is deleted (e.g. `panel._reset()` wipes the
  view buffer)
- **THEN** the keymaps are gone with the buffer (no global state
  to clean up)
- **AND** no global mapping in any mode references the deleted
  buffer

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

The console view's `clear-console`, `recall-previous`, and
`recall-next` actions, and the stack view's `<C-]>` secondary binding
for `jump-to-frame`, MUST NOT be bound to any key by default — those
actions remain registered and dispatchable, and users restore the
prior bindings (or pick their own) through `setup({ keymaps = ... })`.
More generally, the defaults table MUST NOT bind any Control-key
combination (`<C-?>`) for any view's action, so that nvim-dapper does
not silently shadow Neovim's built-in Ctrl-key shortcuts (window
navigation, completion, tag jump, redraw) on panel buffers.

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
- **GIVEN** the stack view is mounted and the cursor sits on a
  frame row
- **WHEN** the user presses `<CR>`
- **THEN** `views.stack.dispatch("jump-to-frame")` is invoked
  BEFORE `jump-to-source`
- **AND** the user's focused frame in the session manager becomes
  the targeted frame

#### Scenario: Console view default keymaps
- **GIVEN** the console view is mounted with default config and a paused session
- **WHEN** the user types `1+1` and presses `<CR>` in insert mode
- **THEN** `views.console.dispatch("submit")` is invoked

#### Scenario: L cycles to the next view; H cycles to the previous view
- **GIVEN** three views `a`, `b`, `c` are registered and `a` is active
- **WHEN** the user presses `L` in normal mode in any view's buffer
- **THEN** `panel.cycle_view("next")` is invoked and view `b` becomes
  active
- **AND** pressing `L` again switches to `c`, and again wraps back to `a`
- **AND** pressing `H` from `a` wraps to `c` (last registered view)

#### Scenario: Defaults reserve the AI namespace
- **GIVEN** the resolved default keymap table for any view
- **WHEN** the table's keys are inspected
- **THEN** no key begins with the substring `<leader>d` or with
  `<F` followed by a digit
- **AND** the lint rule `keymap-namespace` enforces this constraint

#### Scenario: Defaults do not bind any Control-key combination
- **GIVEN** the resolved default keymap table for every view
  (`variables`, `stack`, `breakpoints`, `watches`, `console`)
- **WHEN** every default `lhs` is inspected
- **THEN** no `lhs` (in any mode) matches the pattern `<C-…>`
- **AND** in particular `<C-l>`, `<C-p>`, `<C-n>`, and `<C-]>` are
  absent from every view's defaults so Neovim's built-in
  redraw / window-navigation / completion / tag-jump bindings are not
  shadowed by buffer-local nvim-dapper mappings

#### Scenario: Dropped Ctrl-bindings can be restored via override config
- **GIVEN** the console view and stack view register the
  `clear-console`, `recall-previous`, `recall-next`, and
  `jump-to-frame` actions
- **WHEN** the user calls
  `setup({ keymaps = { console = { ["clear-console"] = "<C-l>", ["recall-previous"] = { mode = "i", lhs = "<C-p>" }, ["recall-next"] = { mode = "i", lhs = "<C-n>" } }, stack = { ["jump-to-frame"] = { "<CR>", "<C-]>" } } } })`
- **THEN** the buffer-local maps install successfully without raising
- **AND** pressing each restored key invokes the action it names
- **AND** the override grammar accepts these action names because the
  installer's valid-action set is built from defaults ∪ the view's
  `list_actions()`

#### Scenario: Legacy view-id override raises
- **WHEN** the user calls `setup({ keymaps = { repl = { ... } } })` or
  `setup({ keymaps = { output = { ... } } })`
- **THEN** the call raises an error naming the removed view id and pointing at `console`

#### Scenario: Legacy action-name override raises
- **WHEN** the user calls
  `setup({ keymaps = { console = { ["clear-transcript"] = "<C-l>" } } })` or
  `setup({ keymaps = { console = { ["clear-output"] = "<C-l>" } } })`
- **THEN** the call raises an error naming the removed action and pointing at `clear-console`

### Requirement: View-local keymaps are user-overridable per action

Each view's `setup({ keymaps = ... })` SHALL accept a Lua table
whose keys are action names (strings) and whose values are one of:

- a string key spec (e.g. `"<CR>"`) — replaces the default key for
  that action
- an array of key specs (e.g. `{ "<CR>", "<2-LeftMouse>" }`) —
  binds multiple keys to the action
- the boolean `false` — disables that action's default keymap
  without disabling other defaults
- the boolean `true` — keeps the default (no-op; mainly useful when
  a user wants the merge to be explicit)

Setting `keymaps = false` at the view level SHALL disable the
entire view-local layer for that view. Setting `keymaps = {}` SHALL
keep the defaults unchanged. Unknown action names SHALL raise a
clear error at `setup()` time naming the unknown action and listing
the actions the view registers.

#### Scenario: Per-action override replaces default
- **GIVEN** the variables view is set up with
  `keymaps = { ["jump-to-source"] = "gd" }`
- **WHEN** the view is mounted
- **THEN** `gd` invokes `dispatch("jump-to-source")`
- **AND** `<CR>` no longer invokes `jump-to-source` (the override
  replaces the default key entirely for that action)
- **AND** other defaults (`l`, `h`, `r`, etc.) remain bound to
  their respective actions

#### Scenario: Disabling a single action keeps the rest
- **GIVEN** the watches view is set up with
  `keymaps = { ["remove-watch"] = false }`
- **WHEN** the view is mounted
- **THEN** `dd` is NOT bound in the watches buffer
- **AND** `add-watch`, `edit-watch-expression`, `expand`, etc.
  retain their default keys

#### Scenario: keymaps = false disables the whole view layer
- **GIVEN** the breakpoints view is set up with `keymaps = false`
- **WHEN** the view is mounted
- **THEN** no buffer-local mapping is installed by nvim-dapper on
  the breakpoints buffer
- **AND** the user's pre-existing global mappings remain effective

#### Scenario: Unknown action name errors at setup
- **GIVEN** the stack view is set up with
  `keymaps = { ["expand-stack"] = "x" }` (a non-registered action)
- **WHEN** `views.stack.setup(opts)` is called
- **THEN** an error is raised whose message names the unknown
  action `"expand-stack"`
- **AND** lists the action names the view actually registers

### Requirement: Multiple keys may bind to the same action

A view's keymap table SHALL accept an array of key specs for any
action and SHALL install one buffer-local mapping per element of
that array, all routing to the same dispatch wrapper.

#### Scenario: Array binding installs all keys
- **GIVEN** the variables view is set up with
  `keymaps = { ["jump-to-source"] = { "<CR>", "<2-LeftMouse>", "gd" } }`
- **WHEN** the view is mounted
- **THEN** all three keys invoke `dispatch("jump-to-source")`
- **AND** `nvim_buf_get_keymap` returns three entries for that
  action

### Requirement: Global keybinds are opt-in only

The top-level `nvim-dapper.setup(opts)` SHALL install global
keymaps ONLY when `opts.keymaps.global.enabled` evaluates to truthy.
When the option is absent, `false`, or `nil`, no global mapping
SHALL be installed. The default value of `opts.keymaps.global.enabled`
is `false`. The opt-in flag MUST be the only switch needed to
enable the full default global layer; users who want a subset MUST
either pass `overrides` (see Requirement: Global keymap overrides)
or build their own table via `require("nvim-dapper.keymaps").actions()`.

#### Scenario: setup() with no opts installs no global maps
- **GIVEN** a fresh Neovim with `vim.api.nvim_get_keymap("n")`
  recorded before `require("nvim-dapper").setup()`
- **WHEN** `require("nvim-dapper").setup({})` runs
- **THEN** `nvim_get_keymap("n")` is unchanged for `<F5>`,
  `<F10>`, `<F11>`, and `<S-F11>`
- **AND** `nvim_get_keymap("n")` is unchanged for any key
  beginning with `<leader>d`

#### Scenario: setup({ keymaps = { global = { enabled = true } } }) installs the defaults
- **GIVEN** a fresh Neovim
- **WHEN** the user calls
  `require("nvim-dapper").setup({ keymaps = { global = { enabled = true } } })`
- **THEN** `nvim_get_keymap("n")` contains an entry for each of
  `<F5>`, `<F10>`, `<F11>`, `<S-F11>`, `<F9>`, `<leader>dB`,
  `<leader>dL`, `<leader>de`, `<leader>dr`, `<leader>dt`,
  `<leader>dC`, `<leader>du`
- **AND** invoking `<F5>` in normal mode calls
  `require("dap").continue()`

### Requirement: Default global keymap table

When opt-in is enabled and no overrides are passed, the global layer SHALL install exactly the default mapping table defined below, with no extras and no omissions.

| Key            | Mode(s) | Operation                                  |
|----------------|---------|--------------------------------------------|
| `<F5>`         | n       | `continue`                                 |
| `<F10>`        | n       | `step_over`                                |
| `<F11>`        | n       | `step_into`                                |
| `<S-F11>`      | n       | `step_out`                                 |
| `<F9>`         | n       | `toggle_breakpoint`                        |
| `<leader>dB`   | n       | `set_conditional_breakpoint` (prompts)     |
| `<leader>dL`   | n       | `set_logpoint` (prompts)                   |
| `<leader>de`   | n       | `evaluate` (word under cursor)             |
| `<leader>de`   | v (x)   | `evaluate` (visual selection)              |
| `<leader>dr`   | n       | `restart`                                  |
| `<leader>dt`   | n       | `terminate`                                |
| `<leader>dC`   | n       | `run_to_cursor`                            |
| `<leader>du`   | n       | `toggle_panel` (calls `panel.main.toggle`) |

All defaults MUST be installed with `silent = true`,
`noremap = true`, and a `desc` field of the form
`"nvim-dapper: <operation>"`.

#### Scenario: F5 calls dap.continue
- **GIVEN** global keymaps are enabled with defaults
- **WHEN** the user presses `<F5>` in normal mode in any buffer
- **THEN** `require("dap").continue()` is invoked exactly once
- **AND** the dispatch is non-blocking (returns within the same
  event loop tick)

#### Scenario: Visual-mode evaluate uses selection
- **GIVEN** global keymaps are enabled with defaults and the user
  has visually selected the text `foo.bar`
- **WHEN** the user presses `<leader>de` in visual mode
- **THEN** the evaluate operation is invoked with the literal
  selected text `foo.bar` as the expression argument
- **AND** the REPL view (or a floating window if the panel is
  closed, per the evaluate operation's own contract) shows the
  result

### Requirement: Global keymap overrides

`opts.keymaps.global` SHALL accept an `overrides` sub-table whose
keys are operation names (strings, e.g. `"continue"`,
`"toggle_breakpoint"`) and whose values follow the same value
grammar as view-local overrides (string key, array of key strings,
`false` to disable, `true` to keep default). The merge is:
defaults ⊕ overrides, applied left-to-right. Unknown operation
names SHALL raise a clear error at `setup()` listing the operations
the facade exposes.

The sub-table SHALL also accept an optional `prefix` field
(string, default `"<leader>d"`). When set, all default mappings
whose key begins with the literal `<leader>d` SHALL have that
prefix substring replaced by the user's `prefix` value before
installation. Override entries that supply explicit key strings
are NOT affected by `prefix` (the user's literal wins).

#### Scenario: Override remaps a single operation
- **GIVEN** the user calls
  `setup({ keymaps = { global = { enabled = true, overrides = { continue = "<F8>" } } } })`
- **WHEN** the install runs
- **THEN** `<F8>` invokes `dap.continue()`
- **AND** `<F5>` does NOT invoke `dap.continue()` (the default key
  is unbound by the override)
- **AND** the other default mappings (`<F10>`, `<F11>`, etc.) are
  installed unchanged

#### Scenario: prefix substitution
- **GIVEN** the user calls
  `setup({ keymaps = { global = { enabled = true, prefix = "<leader>x" } } })`
- **WHEN** the install runs
- **THEN** `<leader>xB` invokes `set_conditional_breakpoint`
- **AND** `<leader>dB` is NOT installed
- **AND** the function-key defaults (`<F5>`, etc.) are unchanged
  by prefix substitution

#### Scenario: Disabling a single global operation
- **GIVEN** the user calls
  `setup({ keymaps = { global = { enabled = true, overrides = { terminate = false } } } })`
- **WHEN** the install runs
- **THEN** `<leader>dt` is NOT bound by nvim-dapper
- **AND** every other default global mapping is installed

#### Scenario: Unknown override operation errors
- **GIVEN** the user calls
  `setup({ keymaps = { global = { enabled = true, overrides = { yeet = "<F5>" } } } })`
- **WHEN** the install runs
- **THEN** an error is raised whose message names `"yeet"` as
  unknown
- **AND** lists the operation names the facade exposes

### Requirement: Global installer is idempotent

`require("nvim-dapper.keymaps").apply_global_keymaps(opts)` SHALL
be safe to call multiple times in a single Neovim session. Repeat
calls MUST NOT install duplicate mappings. If the resolved table
on a repeat call differs from the previously-installed table, the
installer MUST first remove the previously-installed mappings
(tracked internally) and then install the new set.

#### Scenario: Repeat setup with identical opts is a no-op
- **GIVEN** `setup({ keymaps = { global = { enabled = true } } })`
  has already run once
- **WHEN** the user calls the same `setup()` a second time
- **THEN** the keymap count in normal mode is identical to after
  the first call
- **AND** no error is raised

#### Scenario: Repeat setup with new overrides swaps the binding
- **GIVEN** the global layer is installed with default `<F5>` →
  `continue`
- **WHEN** the user re-calls setup with
  `overrides = { continue = "<F8>" }`
- **THEN** `<F5>` is no longer bound to `continue` (the previous
  install was removed)
- **AND** `<F8>` is now bound to `continue`

### Requirement: actions() facade is the published debugger surface

`require("nvim-dapper.keymaps").actions()` SHALL return a frozen
table whose keys are the stable debugger operation names listed in
the Default global keymap table requirement (`continue`,
`step_over`, `step_into`, `step_out`, `toggle_breakpoint`,
`set_conditional_breakpoint`, `set_logpoint`, `clear_breakpoint`,
`evaluate`, `restart`, `terminate`, `run_to_cursor`, `toggle_panel`,
`focus_view`). Each value SHALL be a zero-argument Lua function
that is safe to call from any keymap RHS. The function MUST be
non-blocking — it dispatches the underlying dap call and returns
immediately (or, in the case of `evaluate` / `set_conditional_breakpoint`
/ `set_logpoint`, opens the relevant `vim.ui.input` prompt and
returns).

`focus_view` SHALL take a single optional argument (a view id
string); when called as `actions().focus_view("variables")` it
SHALL focus that view via the panel module's public API.

#### Scenario: Users can build their own bindings from actions()
- **GIVEN** a user who keeps global keymaps disabled
- **WHEN** the user writes
  `vim.keymap.set("n", "<leader>kk", require("nvim-dapper.keymaps").actions().continue)`
- **THEN** pressing `<leader>kk` invokes `dap.continue()`
- **AND** no other nvim-dapper-owned mapping is installed by the
  act of reading `actions()`

#### Scenario: focus_view routes to the panel
- **WHEN** `require("nvim-dapper.keymaps").actions().focus_view("watches")` is called
- **THEN** the panel module's public focus API is invoked with
  argument `"watches"`
- **AND** no error is raised even when the panel is currently
  closed (the keymaps module is responsible for the open-then-focus
  policy)

### Requirement: All dispatched actions are non-blocking

Every keymap installed by this module (view-local and global) MUST invoke its underlying handler without blocking the main loop, and the wrappers SHALL NOT call any synchronous blocking primitive. View-local dispatch already runs through each view's
own dispatch function, which is itself non-blocking by view-spec
contract. Global wrappers SHALL NOT call any blocking primitive
(`vim.fn.system`, `io.read`, `vim.fn.input` synchronous form, etc.)
inline; user-prompting operations (conditional breakpoint,
logpoint, evaluate) MUST use `vim.ui.input` (which is asynchronous
under Noice / dressing / vim.ui replacements) and a callback.

#### Scenario: blocking-handler lint passes for keymaps module
- **WHEN** the static lint's `blocking-handler` rule runs against
  `lua/nvim-dapper/keymaps/`
- **THEN** no violation is reported
- **AND** the conditional-breakpoint wrapper uses `vim.ui.input`,
  not `vim.fn.input`

### Requirement: Documentation lists every default keybind

The plugin SHALL ship a `docs/keymaps.md` file that lists, by
view and by global layer, every default keybind and its target
action / operation. The file MUST be generated or hand-maintained
to mirror the same source-of-truth table the installer uses; a
drift check in CI is OPTIONAL but documented as future work. The
file SHALL include a clearly-labelled section showing the user-
override snippet for both view-local and global layers, plus an
example of building custom global bindings from
`require("nvim-dapper.keymaps").actions()`.

#### Scenario: README references the keymaps document
- **WHEN** a reader opens `README.md` after this change is merged
- **THEN** the README's "Usage" section links to
  `docs/keymaps.md`
- **AND** includes the opt-in snippet
  `setup({ keymaps = { global = { enabled = true } } })`

### Requirement: Conservative default policy is honoured

A bare `require("nvim-dapper").setup({})` SHALL install view-local default keymaps on every mounted view buffer AND MUST install zero global keymaps; the two layers are deliberately asymmetric in their default-on policy.

- install the view-local default keymaps on each view buffer at
  mount time (always-on for view-local; this is the policy chosen
  in the proposal), AND
- install ZERO global keymaps.

Disabling view-local keybinds for a view requires the explicit
`keymaps = false` opt-out. Enabling global keybinds requires the
explicit `opts.keymaps.global.enabled = true` opt-in. The two
defaults are deliberately asymmetric: view-local maps live in the
plugin's own scratch buffers (no collision risk), while global
maps live in the user's mapping namespace (high collision risk).

#### Scenario: Zero-config opt-in/opt-out asymmetry
- **WHEN** `setup({})` runs with no keymap-related fields
- **THEN** every mounted view buffer carries the view-local default
  maps
- **AND** the user's global keymap table is unchanged

### Requirement: Step actions cooperate with stopped-frame targeting

The global debugger action facade SHALL keep `step_over`, `step_into`,
`step_out`, and `continue` as thin wrappers around upstream `nvim-dap`
debugger commands. When Dapper-managed stopped-frame targeting is enabled,
the source-window protection MUST be provided through the configured
stopped-frame target resolver rather than by changing the command wrappers'
DAP behavior.

#### Scenario: Step over uses dap and protected target resolution

- **WHEN** global keymaps are enabled
- **AND** Dapper-managed stopped-frame targeting is enabled
- **AND** the user invokes the `step_over` action while focus is in a Dapper
  panel buffer
- **THEN** Dapper calls `require("dap").step_over()`
- **AND** the subsequent stopped-frame source jump does not replace the Dapper
  panel buffer

#### Scenario: Continue uses dap and protected target resolution

- **WHEN** global keymaps are enabled
- **AND** Dapper-managed stopped-frame targeting is enabled
- **AND** the user invokes the `continue` action while focus is in a Dapper
  panel buffer
- **THEN** Dapper calls `require("dap").continue()`
- **AND** the subsequent stopped-frame source jump does not replace the Dapper
  panel buffer

