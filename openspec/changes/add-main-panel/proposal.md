## Why

Project.md §5 names four UI primitives, and the **main panel** is the first. Every Phase 1 view that follows — variables, stack, breakpoints, watches, REPL, output — composes into this primitive. Without the panel frame in place, each view proposal would have to invent its own window/buffer management and view-switching policy, duplicating logic and forcing later consolidation. Phase 1's exit criterion in §7 ("UI materially better than `nvim-dap-ui` for JS/TS with AI fully disabled") is unreachable until views can be added and switched in a single panel.

This proposal lands the panel **frame and the view-registration API only**. No views are implemented here. The panel opens empty (with per-view empty-state messages) until subsequent proposals (`add-variables-view`, `add-stack-view`, etc.) register into it.

## What Changes

- New `nvim-dapper.panel.main` module owning a single window and one scratch buffer per registered view. The window is the panel's UI primitive (§5.1); buffers are per-view so view state and extmarks survive view switches without re-render.
- `panel.register_view(spec)` registration API. `spec` declares:
  - stable view `id` (string, kebab-case, unique),
  - human-readable `name` (used in switcher and `:DebugView` completion),
  - `render(buf, ctx)` callback called by the panel when the view becomes active or when the view itself requests a redraw,
  - lifecycle hooks `on_mount`, `on_unmount`, `on_focus`, `on_blur` (all optional).
- User-facing commands:
  - `:DebugPanel` — open the panel (creates the window if not open; focuses it if already open).
  - `:DebugPanelToggle` — open if closed, close if open. Preserves last-active view across toggles within a Neovim session.
  - `:DebugPanelClose` — close the panel window. Buffers and view state are retained.
  - `:DebugView <name>` — switch to the named view; tab-completion enumerates registered view ids and human names.
- View switching:
  - `panel.cycle_view(direction)` (`"next"` | `"prev"`) for cycle-keybind use by `add-debugger-keybinds`.
  - `panel.show_view(id)` for direct-jump.
  - `panel.request_redraw(view_id)` lets a view ask the panel to re-invoke its `render` callback — synchronous if the view is currently active, deferred to the next activation if mounted-but-inactive, no-op if unmounted.
  - Switching is O(1): `nvim_win_set_buf` to the target view's pre-allocated buffer, fire `on_blur` on the outgoing view, `on_focus` on the incoming. No re-render unless the view requests one (via `request_redraw`).
- State-read accessors for consumers (statusline integrations, future keybind module): `panel.current_view()`, `panel.is_open()`, `panel.get_win()`, `panel.list_views()`.
- **No default keybinds.** Commands are bound by `add-debugger-keybinds`, not here. This proposal exposes the API surface those keybinds will call.
- Switcher affordance inside the panel: a **winbar** showing all registered view names, with the active view visually distinguished. Committed: winbar (not buffer top-of-text). Rationale below.
- Window placement is configurable via `panel.setup({ placement = ... })`:
  - `"bottom"` (default): horizontal split at the bottom of the current tabpage, fixed `height` (default 15 rows). Matches `nvim-dap-ui`'s default ergonomics.
  - `"right"`: vertical split at the right of the current tabpage, fixed `width`.
  - `"float"`: centered floating window with configurable `width`/`height` (rows/cols or fractional 0..1).
- Optional auto-open on `session_started`, opt-in via `panel.setup({ auto_open = true })`. **Off by default** per §3.10. Subscribes to the session manager with `subscriber_id = "main-panel"`.
- Optional auto-clear of view content on `session_terminated`: views opt in by handling the event inside their own `on_session_terminated` lifecycle hook (the panel re-dispatches session manager events to each mounted view's lifecycle).
- Per-view buffers (committed): one `nvim_create_buf(false, true)` scratch buffer per registered view, lazily created on first mount. View state and extmarks survive view switches; bulk clear of view-owned extmarks goes through the namespace pool, never directly.
- Mount-on-first-focus (committed): a view's `on_mount` and first `render` fire only when the view first becomes active, not at panel open or at registration. Aligned with §3.4's spirit (don't materialise what isn't visible).
- Empty-state behaviour: when no session is active, the panel stays open if the user opened it; each view renders its own empty-state message via its `render` callback (the panel does not render placeholder content on the view's behalf).
- Multi-pane configuration shape is committed in design.md (key: `panes`, an ordered list of view ids per slot). Implementation of multi-pane rendering is deferred to a later proposal; v1 enforces single-pane and rejects multi-pane configs with a clear error.

## Capabilities

### New Capabilities
- `main-panel`: The first of the four §5 UI primitives. Owns a single window, one scratch buffer per registered view, the view registration API (`register_view`), the redraw-request API (`request_redraw`), state-read accessors (`current_view`, `is_open`, `get_win`, `list_views`), view switching (commands + programmatic API), the winbar switcher affordance, the user-facing commands `:DebugPanel`/`:DebugPanelToggle`/`:DebugPanelClose`/`:DebugView`, optional auto-open on session start, and the per-view lifecycle hook surface. Reserves `subscriber_id = "main-panel"` on the session manager.

### Modified Capabilities
<!-- None. Consumes `dap-session-manager` (subscription) and `extmark-namespace-pool` (if the switcher writes any marks); does not modify their requirements. -->

## Impact

- **New code:** `lua/nvim-dapper/panel/main/` module + tests under `tests/panel/main/`.
- **New docs:** `docs/main-panel.md` (registration API, lifecycle, placement, switcher behaviour); section added to `docs/contributing.md` reinforcing the view-author contract (no `nvim_create_namespace`, no direct DAP listener registration, lifecycle hooks must not block).
- **Dependencies:** consumes `nvim-dapper.session` (subscribe under `subscriber_id = "main-panel"`) and `nvim-dapper.extmark_pool` (if the winbar switcher writes any marks — see design.md). No direct `nvim-dap` coupling.
- **Downstream:** every Phase 1 view proposal (`add-variables-view`, `add-stack-view`, `add-breakpoints-view`, `add-watches-view`, `add-repl-view`, `add-output-view`) depends on this module. View proposals consume `panel.register_view` and do not own a window of their own.
- **CI:** add a lint that rejects calls to `vim.api.nvim_open_win`, `vim.api.nvim_create_buf`, `vim.api.nvim_win_set_buf`, and split commands (`:split` / `:vsplit`) from any file under `lua/nvim-dapper/` outside `lua/nvim-dapper/panel/` — views must not own windows or create the panel buffer themselves. The lint is shallow (textual grep), mirroring the §3.5 enforcement style.
- **No nvim-dap coupling:** all session-state observation goes through the session manager API. The panel does not import `dap`, does not read `dap.listeners`, does not call `require("dap").session()`.
- **No persistence:** panel-open state, last-active view, and per-view buffer contents do not persist across Neovim sessions. Each Neovim launch starts with the panel closed.
