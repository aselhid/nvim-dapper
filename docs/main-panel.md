# Main Panel

The main panel is the first of nvim-dapper's four UI primitives. It owns
one or two Neovim windows (panes), one scratch buffer per registered
view, and the registration/lifecycle API every Phase 1 view consumes
(variables, stack, breakpoints, watches, console). Views never create
their own windows or buffers — that constraint is CI-enforced by the
`window-ownership` rule in `scripts/lint.lua`.

## Setup

```lua
require("nvim-dapper.panel.main").setup({
  placement = "bottom",  -- "bottom" (default) | "right" | "float"
  layout    = "single",  -- "single" (default) | "split"
  height    = 15,        -- bottom default; rows (integer) or ratio in (0,1)
  width     = 60,        -- right default; cols (integer) or ratio in (0,1)
  auto_open = false,     -- open on session_started? off by default
  panes     = nil,       -- initial view per pane; see "Layout" below
})
```

- **placement.** Unknown values raise at setup. Defaults: bottom split
  with `winfixheight = true`; right split with `winfixwidth = true`;
  float centered with `border = "rounded"`. The float defaults to
  `width = 0.6, height = 0.4` resolved against `vim.o.columns` /
  `vim.o.lines`.
- **layout.** `"single"` (default) gives the historical one-window
  panel; all registered views share one switcher. `"split"` opts in to
  a 50/50 horizontal split inside the chosen placement region. Each
  pane has its own active view, its own last-active view, and its own
  switcher list scoped to views whose `pane` field matches.
- **height / width.** Values `<= 0` are rejected. Fractional values in
  `(0, 1)` are interpreted as ratios; integers as absolute rows / cols.
- **auto_open.** When `true`, the panel opens on the session manager's
  `session_started` event if it is currently closed. Off by default.
- **panes.** Either `nil`, a single one-entry list (e.g.
  `panes = { { "variables" } }`, single layout only), or a two-entry
  list under `layout = "split"` (e.g.
  `panes = { { "variables" }, { "console" } }`). The first entry seeds
  the left pane's initial view; the second seeds the right pane.
  Mixing two entries with single layout, or one entry with split, is
  rejected at `setup`. Referenced view ids do *not* need to be
  registered at setup time — typical users call `setup` from
  `init.lua` before any view module loads. Ids are held as hints and
  resolved on the first `open()`; if still unregistered then, the
  panel emits a single `vim.notify` warning per unresolved id and
  falls back to that pane's `last_active_id` (or the first id in its
  insertion order).

## Layout

In `layout = "single"`, the panel owns one window (`wins.left`); all
registered views participate in one switcher in global insertion order.
This is identical to pre-split behavior — opting out of `layout` keeps
existing configs working bit-for-bit.

In `layout = "split"`, the panel owns two windows (`wins.left`,
`wins.right`) arranged as a 50/50 horizontal split. Each registered
view declares which pane it belongs to via a required `pane = "left"`
or `pane = "right"` field on `register_view`. The default registrations
ship as: stack, variables, watches, breakpoints → `"left"`; console →
`"right"`. Opening the panel raises a clear error if either pane has
zero registered views. Closing either pane window (via `:q` or the
panel's own command) closes the other in the same tick.

`setup` is idempotent with respect to subscriptions. The panel always
holds exactly one subscription to the session manager under
`subscriber_id = "main-panel"` (reserved — third-party modules MUST NOT
use this id).

## View registration

```lua
local panel = require("nvim-dapper.panel.main")

panel.register_view({
  id   = "variables",                       -- required, unique, kebab-case
  name = "Variables",                       -- required, human-readable
  pane = "left",                            -- "left" | "right"; required under layout = "split"
  render = function(buf, ctx) ... end,      -- required
  on_mount   = function(buf, ctx) ... end,  -- optional
  on_unmount = function(buf, ctx) ... end,  -- optional
  on_focus   = function(buf, ctx) ... end,  -- optional
  on_blur    = function(buf, ctx) ... end,  -- optional
  on_session_event = function(buf, event, ctx) ... end, -- optional
})
```

Missing required fields or duplicate `id` values raise immediately. The
`pane` field is optional under `layout = "single"` (recorded but
ignored — all views share one switcher) and required under
`layout = "split"`; values other than `"left"` / `"right"` raise at any
layout. Registration order is preserved both globally (across all
registered views) and per pane; the global order drives `:DebugView`
completion and session-event dispatch, while the per-pane order drives
each pane's winbar switcher.

### Lifecycle ordering

Views are mounted on **first activation**, never at registration or
panel open. The order of callbacks the first time a view becomes
visible is:

```
nvim_create_buf → on_mount → render → nvim_win_set_buf → on_focus
```

The panel guarantees this order so the buffer the user first sees is
already rendered (no one-frame flash of an empty buffer). `on_mount`
fires exactly once per Neovim session per view; the scratch buffer is
retained across panel close/open and across view switches.

When switching from view `A` to view `B`:

1. `on_blur(A.buf, A.ctx)` — `A.ctx.win` still equals `panel.win` on entry.
2. `A.ctx.win` is cleared to `nil` before any work on `B` begins.
3. `B` is mounted if not yet mounted; otherwise re-rendered if a pending
   `request_redraw` marked it dirty.
4. `B.ctx.win = panel.win`, `nvim_win_set_buf(panel.win, B.buf)`, winbar
   updates, then `on_focus(B.buf, B.ctx)`.

### `ctx`

`ctx` is allocated once per view at registration and is the same Lua
table across every callback for that view. Shape:

```lua
{ panel, view_id, win, session, pane_id = 1 }
```

- `panel` — the panel module table (for `ctx.panel.request_redraw(id)`).
- `view_id` — the view's id string.
- `win` — the panel window handle while the view is active; `nil`
  otherwise. Set before `on_focus` and during `on_blur`'s body; cleared
  immediately after `on_blur` returns.
- `session` — `require("nvim-dapper.session")`. Use this to pull live
  state (`session.current_frame()`, `session.is_paused()`, …) from
  inside callbacks.
- `pane_id = 1` — hard-coded in v1. Reserved for a future multi-pane
  proposal so callback signatures do not need to change.

## `on_session_event`

The panel subscribes to the session manager once and fans every event
out to each *mounted* view's `on_session_event(buf, event, ctx)` in
registration order. Each call is wrapped in `pcall`; a panicking view
logs via `vim.notify` and does not block its peers.

### Sharp edge: unmounted views never see session events

A view that has never been activated has no scratch buffer and no `ctx`
that has run any user code. The panel deliberately does **not**
materialise either on its behalf during event dispatch. Consequences:

- If the view is mentally modelled as "I'll clear my state on
  `session_terminated`," there is nothing to clear when the view was
  never mounted — the missed event is correct, not a bug.
- Any session-lifecycle work that must happen regardless of activation
  belongs **outside** the panel: subscribe to the session manager
  directly under a distinct `subscriber_id`. This is a strong code smell
  and should be questioned before being added — the panel was designed
  around the "don't materialise what isn't visible" invariant from
  project.md §3.4, and a parallel subscription path that pre-materialises
  view state defeats it.

This is a deliberate design decision, not a limitation to "fix" later.
Fan-out to unmounted views would force the panel to allocate buffers
and run `on_mount` for views the user has not opened — exactly the cost
mount-on-first-focus exists to avoid.

## `panel.request_redraw(view_id)`

Lets a view ask the panel to re-invoke its `render(buf, ctx)`. Semantics:

- View is active → `render` runs synchronously before
  `request_redraw` returns.
- View is mounted but inactive → the panel marks the view dirty and
  invokes `render` before `nvim_win_set_buf` on the next activation
  (so the user never sees stale content).
- View is registered but not yet mounted → no-op. The buffer is not
  created.
- Unknown view id → raises a clear error.

## Programmatic API

| Function | Purpose |
| --- | --- |
| `panel.open([target_id])` | Open the panel; mounts the target view first. |
| `panel.close()` | Close the panel window. Buffers and view state are retained. |
| `panel.toggle()` | `open` if closed, `close` if open. |
| `panel.show_view(id)` | Switch to view `id`; opens the panel if closed. |
| `panel.cycle_view("next"\|"prev")` | Cycle through registered views with wrap-around. |
| `panel.request_redraw(view_id)` | See above. |
| `panel.current_view()` | Active view id, or `nil` when the panel is closed. |
| `panel.is_open()` | `true` iff `panel.win` is set and valid. |
| `panel.get_win()` | The panel window handle, or `nil`. |
| `panel.list_views()` | Fresh shallow copy of registration order. |

## User-facing commands

| Command | Behaviour |
| --- | --- |
| `:DebugPanel` | Open the panel; focuses it if already open. |
| `:DebugPanelToggle` | Toggle open/closed. |
| `:DebugPanelClose` | Close the panel. Idempotent against a closed panel. |
| `:DebugView <name>` | Switch to the named view. Tab-completion enumerates registered ids. Unknown ids print an error via `vim.notify` rather than raising. |

No keybinds are claimed by this module. The `add-debugger-keybinds`
proposal owns the keymap policy.

## Winbar switcher

When the panel is open, its window's `winbar` renders every registered
view name in insertion order, with the active view highlighted via
`DapperPanelActiveView` and inactive segments via
`DapperPanelInactiveView`. Defaults are installed with `hi default link`:

```
hi default link DapperPanelActiveView   Title
hi default link DapperPanelInactiveView Comment
```

Override either group in your colorscheme config without touching the
panel module. Each segment opens its own highlight group explicitly so
changing the active view never causes a cascading recolour of
unrelated segments.

## CI enforcement

Two rules in `scripts/lint.lua` keep the panel boundary intact:

- `window-ownership` — rejects `nvim_open_win`, `nvim_create_buf`,
  `nvim_win_set_buf`, `:split`, and `:vsplit` from any file under
  `lua/nvim-dapper/**/*.lua` outside `lua/nvim-dapper/panel/`. A file
  can opt out with a top-of-file `-- @allow-window-api` magic comment.
- `panel-no-dap` — rejects `require("dap")` and `require("dap.*")` from
  any file under `lua/nvim-dapper/panel/main/`. Session state observation
  is exclusively through `nvim-dapper.session`.
