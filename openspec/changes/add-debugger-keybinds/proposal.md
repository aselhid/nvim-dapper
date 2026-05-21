## Why

`project.md` §3.10 promises that "the best ergonomic keybind slots go to
debugger operations (step, continue, breakpoint toggle, evaluate)" and §3.2
names the human debugger surface — step, continue, breakpoint, conditional
breakpoint, logpoint, watch, evaluate, jump-to-frame, REPL — that "are
invoked by user keybinds and exist independently of AI." Today none of those
keybinds exist. Every Phase 1 view (variables, stack, breakpoints, watches,
REPL, output) registers a complete `action` / `dispatch` / `list_actions`
surface (`views/conventions.lua` lists the six universal actions; each view
adds its own specifics), but no key is mapped to any of them. The panel
opens and the user is stuck typing `:lua require("nvim-dapper.views.X").dispatch(...)`
to drive it. This change closes that gap: it is the keybind layer Phase 1
needs before its exit criterion — "a UI materially better than `nvim-dap-ui`
for JS/TS" — is honestly achievable.

The user's chosen policy (see §2 of `design.md`) is:

- **View-local keybinds**: always-on by default (inside the plugin's own
  scratch buffers there is no collision risk; the cost of opting out is
  one config field).
- **Global keybinds**: opt-in only (prime slots like `<F5>` belong to the
  user until they ask for them). A recommended table is shipped and a
  single config flag enables it.

## What Changes

- Add a new top-level module `lua/nvim-dapper/keymaps/` that owns:
  - `apply_view_keymaps(buf, view_id)` — buffer-local keymap installer
    invoked from each view's `on_mount`. Resolves the merged
    (defaults ⊕ user-overrides) keymap table for that view and calls
    `vim.keymap.set` with `buffer = buf`, `nowait = true`, `silent = true`.
    Each mapping is a thin wrapper that calls
    `require("nvim-dapper.views." .. view_id).dispatch(action_name)`.
  - `apply_global_keymaps()` — opt-in installer that calls
    `vim.keymap.set` (no buffer) for the global debugger surface,
    wrapping `require("dap").<op>()` calls. Idempotent; safe to call on
    every `setup`.
  - `actions()` — small facade exposing the global debugger actions by
    stable name (`continue`, `step_over`, `step_into`, `step_out`,
    `toggle_breakpoint`, `set_conditional_breakpoint`, `set_logpoint`,
    `clear_breakpoint`, `evaluate`, `restart`, `terminate`,
    `run_to_cursor`, `toggle_panel`, `focus_view`). Used by the
    installer and exported so users can bind keys directly without
    referencing the dap API.
- Wire each Phase 1 view's `on_mount` callback to call
  `keymaps.apply_view_keymaps(buf, view_id)`. Wire the top-level
  `nvim-dapper/init.lua` `setup()` to call `keymaps.apply_global_keymaps()`
  iff `opts.keymaps.global.enabled == true`.
- Default view-local keymap tables for each of the six views, mapped to
  the actions each view already registers (`expand`, `collapse`,
  `jump-to-source`, `retry`, `load-more`, `jump-to-frame`,
  `toggle-enabled`, `remove`, `edit-condition`, `add-watch`,
  `remove-watch`, `edit-watch-expression`, `submit`, `recall-previous`,
  `recall-next`, `clear-transcript`, `clear-output`, plus the four
  universal expand-all/collapse-all). Defaults follow Neovim list-view
  idiom (`<CR>`, `<2-LeftMouse>`, `o` for jump/expand-toggle; `l`/`h`
  for expand/collapse; `]`/`[` paging where applicable; per-view
  letter keys for view-specific actions, e.g. `a` add-watch,
  `dd` remove, `e` edit-condition).
- Default global keymap table (applied only when opt-in is set):
  `<F5>` continue, `<F10>` step over, `<F11>` step into,
  `<S-F11>` step out, `<F9>` toggle breakpoint, `<leader>dB`
  conditional breakpoint, `<leader>dL` logpoint, `<leader>de` evaluate
  (under cursor / visual selection), `<leader>dr` restart, `<leader>dt`
  terminate, `<leader>dC` run-to-cursor, `<leader>du` toggle panel.
- Config schema: extend each view's `setup({ keymaps = ... })` to accept
  `{ [action_name] = key_or_keys | false }` (per-action override or
  disable). Extend the top-level `setup({ keymaps = { global = ... } })`
  to accept `{ enabled = boolean, prefix = "<leader>d", overrides = { ... } }`.
  Passing `keymaps = false` to a view disables its local layer entirely.
- `:help nvim-dapper-keymaps` documentation page generated from the
  default tables so the user can discover what is bound without reading
  source. (Phase 1 deliverable; v1 ships the `docs/keymaps.md` source
  file plus a vimdoc stub.)

## Capabilities

### New Capabilities
- `debugger-keybinds`: the keymap layer that turns each view's
  registered action surface and the human debugger operations on
  `nvim-dap` into user-facing keybinds, with view-local defaults
  always-on and global defaults opt-in.

### Modified Capabilities
*(none — each view's existing spec describes its action surface; this
change consumes that surface but does not alter its requirements.)*

## Impact

- **Code**:
  - New `lua/nvim-dapper/keymaps/init.lua` (installer + facade) plus
    one defaults file per view (`lua/nvim-dapper/keymaps/<view>.lua`)
    and one for the global layer (`lua/nvim-dapper/keymaps/global.lua`).
  - Edit each of the six view `init.lua` files to call
    `keymaps.apply_view_keymaps(buf, view_id)` from `on_mount`.
  - Edit `lua/nvim-dapper/init.lua` to thread
    `opts.keymaps` through to the keymaps module and to invoke
    `keymaps.apply_global_keymaps()` when opt-in.
- **APIs**:
  - Public: `nvim-dapper.setup({ keymaps = ... })` extended (additive,
    backwards-compatible — omitting the field keeps existing
    behaviour, which is no keymaps anywhere).
  - Public: `require("nvim-dapper.keymaps").actions()` — a small named
    table of debugger operations users can call from their own keymaps
    without depending on the dap API surface directly.
- **Dependencies**: no new external dependencies. The keymaps module
  calls `require("dap")` directly for the global layer. The
  `dap-isolation` lint rule only forbids `dap.listeners` and
  `dap.session` / `require("dap").session` outside the session module;
  `dap.continue`, `dap.step_*`, `dap.toggle_breakpoint`, etc. remain
  allowed. A new `keymap-isolation` lint rule supersedes the prior
  `view-no-keymaps` rule and broadens enforcement across the whole
  `lua/nvim-dapper/` tree (only `lua/nvim-dapper/keymaps/` may install
  bindings).
- **Docs**: new `docs/keymaps.md` listing every default; update
  `README.md` "Usage" section with the opt-in snippet for global
  keybinds and the override snippet for view-local keys.
- **Tests**: new `tests/keymaps/` directory with 5 spec files
  (`merge_spec.lua`, `defaults_spec.lua`, `apply_view_keymaps_spec.lua`,
  `apply_global_keymaps_spec.lua`, `actions_spec.lua`) — 39 tests
  covering merge logic, namespace-safety policy, view-local dispatch,
  global installer idempotency, prefix substitution, and the
  `actions()` facade. Existing `views/{variables,stack,output}/actions_spec.lua`
  "view installs zero keymaps" assertions inverted to "view installs
  buffer-local default keymaps after mount" to match the new
  always-on view-local policy. Stack jump-to-frame test gains a sentinel-return
  assertion.
- **Risk**: low. The change is purely additive; no existing module
  changes shape. The one behavioural change visible to current users
  is that opening a panel view installs buffer-local maps that did
  not exist before — escapable via `keymaps = false` per view.
