## Context

Project.md §5 names four UI primitives. The main panel is primitive #1: a single window hosting switchable views (variables, stack, breakpoints, watches, REPL, output). The §5 entry is explicit that multi-pane is available via config but never the default, and that everything else composes from these primitives — so the registration API for views must be the *only* way views land in this window.

Two foundational modules already exist:

- `nvim-dapper.session` (the session manager) is the single source of truth for live DAP state. Per its spec, downstream views do not call `require("dap").session()` directly and do not register with `nvim-dap` listeners themselves. The panel must subscribe to the session manager — never to `nvim-dap` — and must re-dispatch session events into each mounted view's lifecycle.
- `nvim-dapper.extmark_pool` is the central allocator for extmark namespaces. Per project.md §3.5 and the pool's spec, any code in this proposal that writes extmarks must go through the pool. The winbar switcher is the only candidate within this proposal; views will write their own marks in later proposals.

This proposal lands *only* the frame and the registration API. No views are implemented. The challenge in the design is to get the registration shape and lifecycle right the first time, because every Phase 1 view proposal that follows will be a consumer.

Constraints from project.md that bind this design:

- §2.4 (latency): open/close/switch must be O(1); no blocking primitives in the switching path.
- §3.4 (lazy fetching): the panel's lifecycle must let views defer their first render until they are visible; this is the "mount-on-first-focus" commitment.
- §3.5 (extmark discipline): no `nvim_create_namespace` outside the pool. The winbar switcher, if it writes any marks, routes through `pool.concern("main-panel-switcher")`.
- §3.10 (conservative defaults): auto-open opt-in, no prime keybinds claimed by this proposal.
- §5 (primitive vocabulary): the panel is one of the four; the switcher is a composition of the panel's own surface, not a fifth primitive.

## Goals / Non-Goals

**Goals:**
- A registration API (`panel.register_view(spec)`) that lets later view proposals add themselves to the panel without modifying panel code.
- A view-switching mechanism that is O(1) in user-perceived latency and preserves per-view state (buffer contents, extmarks, cursor) across switches.
- A lifecycle hook surface (`on_mount`/`on_unmount`/`on_focus`/`on_blur`) that lets views allocate resources lazily and clean them up deterministically.
- Re-dispatch of session-manager events into each *mounted* view's lifecycle so views can react to session lifecycle without subscribing to the session manager directly.
- Empty panel behaviour with a per-view empty-state rendered by the view itself, so the panel never invents content.
- Window placement configurable as `"bottom" | "right" | "float"` without coupling registration to placement.
- Auto-open on `session_started` as an opt-in, default off.
- Programmatic API (`show_view`, `cycle_view`, `current_view`, `is_open`) for the future `add-debugger-keybinds` proposal to call.

**Non-Goals:**
- Any view implementation (variables, stack, breakpoints, watches, REPL, output). Those are separate proposals.
- Direct keybind installation (also a separate proposal, `add-debugger-keybinds`).
- Multi-pane *rendering*. v1 commits to the multi-pane *config shape* (`panes`) so future proposals don't have to relitigate it, but rejects `panes` containing more than one entry at runtime.
- Statusline/lualine integration. The panel exposes state-read accessors; consumers integrate.
- Mouse / click handling on the winbar switcher.
- Persistence across Neovim sessions (panel-open state, last-active view, buffer contents).
- Tab-bar as a new UI primitive. The winbar switcher is part of the panel's own surface (see D6).
- Coupling to `nvim-dap`. All session state via the session manager API.
- Auto-open on Neovim startup. Only `session_started` is a valid auto-open trigger, and it is opt-in.

## Decisions

### D1. View registration is by spec table, not by class or builder

`panel.register_view(spec)` takes a single table:

```lua
{
  id        = "variables",                -- required, unique, kebab-case
  name      = "Variables",                -- required, human-readable
  render    = function(buf, ctx) ... end, -- required
  on_mount   = function(buf, ctx) ... end, -- optional
  on_unmount = function(buf, ctx) ... end, -- optional
  on_focus   = function(buf, ctx) ... end, -- optional
  on_blur    = function(buf, ctx) ... end, -- optional
  on_session_event = function(buf, event, ctx) ... end, -- optional
}
```

`ctx` is the view-context table the panel passes into every callback (D3). `event` is a session-manager event payload (see `dap-session-manager` spec).

**Why a spec table rather than a class with methods:**

- A spec table is trivially testable: a view test can construct a spec inline and assert that calling its callbacks produces the expected buffer state.
- It removes the need for an OOP scaffold (`Panel.View:new()` style) that Lua makes ergonomically awkward and that future view authors would copy-paste with subtle bugs.
- The registration list is then just `{ id → spec }`, which makes `:DebugView <name>` completion trivial and the multi-pane config shape (D7) a list of ids rather than a list of constructed objects.

**Why callbacks rather than events for lifecycle:**

- Lifecycle order is structural: a view must `on_mount` exactly once before its first `render`, and `on_unmount` only after a final `on_blur`. Expressing this as named callbacks pins the order in the spec; an event stream collapses it into "in what order did messages arrive?".
- The session manager already owns the dynamic event-stream concern. The panel's lifecycle is a small, fixed state machine — different shape, different tool.

**Alternative considered:** require views to call `panel.update(id, content)` to push updates. Rejected — that inverts the control flow (view drives panel) and forces every view to know when to re-render. The chosen shape (panel calls `render` when the view becomes active, and the view calls `panel.request_redraw(id)` when its own state changes) keeps the panel in control of *when* to render and views in control of *what* to render.

### D2. Per-view buffers; one window

The panel owns exactly one window. Each registered view gets its own scratch buffer, lazily created on first activation. Switching views is `vim.api.nvim_win_set_buf(panel.win, view.buf)`.

**Why per-view buffers rather than one shared buffer cleared on switch:**

- View state (cursor position, fold state, extmarks, treesitter parser state) is buffer-local. A shared buffer would force every view to redraw on every switch and would lose the consumer-visible cursor position users rely on when bouncing between, say, stack and variables.
- Bulk-clear of view-owned extmarks goes through the namespace pool (`pool.clear("variables-inline")` etc.). Per-view buffers mean each view's pool-tracked buffer set has exactly one entry, which is the cheapest path for the pool's O(tracked-buffers) bulk clear.
- Memory cost is bounded: at most six Phase 1 views, each a small scratch buffer. The win from preserving state on switch dominates.

**Buffer creation parameters:** `nvim_create_buf(false, true)` — not listed, scratch. Filetype is `dapper-<view-id>` (e.g. `dapper-variables`) so users can hook autocmds and `nvim-treesitter` configurations per view. `bufhidden = "hide"` so closing the panel window does not wipe the buffer (state survives close→reopen). `buflisted = false` so `:bnext` does not surface them.

**Alternative considered:** one window per view, multiplexed by `nvim_win_set_buf`. That is what we adopt. The alternative was opening/closing a window per view switch (creates a flash, churns window layout) — rejected.

### D3. Mount-on-first-focus; `ctx` is the lifecycle handle

A view's lifecycle proceeds in this order:

```
register_view (synchronous)
    ↓
[idle — view's buf does NOT exist yet]
    ↓
first activation (via :DebugView, panel.show_view, or panel.cycle_view)
    ↓
panel allocates view.buf (nvim_create_buf)
panel calls on_mount(buf, ctx)
panel calls render(buf, ctx)         -- first render is on first focus
panel calls on_focus(buf, ctx)
panel calls nvim_win_set_buf(win, buf)
    ↓
[active — view is visible in the panel window]
    ↓
switch away
panel calls on_blur(buf, ctx)
    ↓
[mounted but not active — buf retained, state preserved]
    ↓
[ON PANEL CLOSE]   buffer is retained; on_blur fires if view was active
[ON PLUGIN RELOAD] panel._reset() calls on_unmount(buf, ctx) on every mounted view, then drops the buf
```

`on_mount` fires *exactly once* per Neovim session, on first activation. `on_unmount` is symmetrically invoked from `panel._reset()` (test hook) and on plugin reload. We deliberately do not invoke `on_unmount` when the panel window closes — closing and reopening the panel is a normal user action and should not invalidate view state.

**`ctx` shape:**

```lua
{
  panel = <panel module table>,    -- for ctx.panel.request_redraw(id), etc.
  view_id = "variables",
  win = <win handle or nil>,       -- nil during on_mount before nvim_win_set_buf
  session = <session manager table>,
}
```

`ctx` is constructed once per view and reused across callbacks. `ctx.win` is updated by the panel before any callback that runs while the view is active.

**Why pass `ctx` rather than expose a global:**

- Tests can inject a fake `session` and assert isolation.
- Future contexts (e.g. a per-pane index when multi-pane lands) extend `ctx` without changing every callback signature.

**Alternative considered:** mount eagerly at `register_view` time. Rejected — would create N scratch buffers on plugin load for views that the user may never open. Conflicts with §3.4's spirit (don't materialise what isn't visible) even though scratch buffers are cheap.

**Alternative considered:** mount on panel open rather than first focus. Rejected — opening the panel with six views registered would force six mounts even though only the active view is visible. First-focus is the tighter contract.

### D4. Session-manager event re-dispatch into mounted views

The panel subscribes to the session manager with `subscriber_id = "main-panel"`. Because `session.subscribe` is additive (see `lua/nvim-dapper/session/manager.lua` lines 184–194), `panel.setup()` MUST unsubscribe-before-subscribe to remain idempotent: if `session_subscribed` is already true, call `session.unsubscribe("main-panel")` first, then `session.subscribe(...)`. This both prevents handler accumulation across repeated `setup` calls (I1) and lets a fresh `setup` swap the handler closure (so updated `auto_open` / `panes` options take effect). The panel holds exactly one subscription under `"main-panel"` at any time.

The panel's handler fans the event out into every mounted view's `on_session_event(buf, event, ctx)` callback, in registration order.

**Why fan-out in the panel rather than each view subscribing directly:**

- Avoids N subscriptions for N views and the corresponding teardown bookkeeping if a view ever unregisters.
- Centralises ordering: views see events in registration order, which is documented and stable.
- Lets the panel skip dispatching to *unmounted* views (i.e. views never activated this session), which is the natural extension of mount-on-first-focus into the event domain.

**Error isolation:** the panel wraps each view's `on_session_event` call in `pcall` and logs failures via `vim.notify` at error level, tagging the view id. This mirrors the session-manager's per-subscriber isolation. A panicking view never blocks the panel or its peers.

**Auto-open hook:** the same handler that fans out events also evaluates the auto-open option. If `setup({ auto_open = true })` is set and the event is `session_started` and the panel is currently closed, the panel opens itself via `panel.open()` (D5b) — which resolves the target via pending `panes` hint → `last_active_id` → first registered. Auto-open is **off** by default per §3.10.

**`last_active_id` lifetime:** the panel retains `last_active_id` across `session_terminated`. Only `_reset()` (test hook / plugin reload) clears it. This means a debug-attach → run → terminate → re-attach cycle auto-opens to the view the user last interacted with, not back to the first registered view. This is forced by the v0.1 review I8.

**Auto-clear is not a panel action.** "Optional auto-clear on `session_terminated`" is implemented by views opting in inside their own `on_session_event` — the panel does nothing automatically. This keeps the panel ignorant of view-specific clear semantics.

**Why not just expose `panel.session_event_stream` and let views subscribe to that:** the spec already says views get events through `on_session_event`. Adding a parallel subscription surface would be a second way to do the same thing, and the panel-fanned path is strictly cheaper for the common case.

### D5. View switching is O(1) and preserves state

`panel.show_view(id)`:

1. Validate `id` against the registration table; unknown id raises a clear error.
2. If the panel is closed, delegate to `panel.open(id)` (D5b) and return — `open` handles the first-frame buffer-attach contract.
3. If the requested view is already active, no-op.
4. Call `on_blur(outgoing_buf, outgoing_ctx)` on the outgoing view.
5. Set `ctxs[outgoing_id].win = nil` immediately after `on_blur` returns. (See I6: this gives each view exactly one window during dispatch and lets `on_blur` itself observe `ctx.win == panel.win` on entry.)
6. If the requested view's `buf` does not yet exist (first focus): allocate it (`nvim_create_buf`), set buffer-local options, call `on_mount`, call `render`. If the view is already mounted but `dirty[id]` is set (see "Decided extensions: `panel.request_redraw(view_id)`"), call `render` here before window-attach so the user does not see stale content, then clear `dirty[id]`.
7. Set `ctxs[requested_id].win = panel.win`.
8. Call `nvim_win_set_buf(panel.win, requested.buf)`.
9. Record `requested.id` as the new `active_id` and `last_active_id`.
10. Update winbar to reflect the new active view (D6). The winbar renderer reads `active_id`, so this MUST happen after step 9.
11. Call `on_focus(requested.buf, requested.ctx)`. `on_focus` runs with `active_id` already pointing at the incoming view, so any introspection inside the hook sees a consistent "I am active" state.

**Why this order:**

- `on_blur` before `nvim_win_set_buf` means the outgoing view's hooks see the window still showing its own buffer, which is the only state in which "I am the active view" introspection is sound.
- `ctxs[outgoing].win = nil` right after `on_blur` returns and *before* mounting/focusing the next view means no two views ever observe themselves as "active in `panel.win`" simultaneously — a global read of "which view is showing in `panel.win`" is consistent at every yield point.
- `on_mount` before `nvim_win_set_buf` means the first frame the user sees is already rendered. Doing it after would cause a one-frame flash of an empty buffer.
- `on_focus` after `nvim_win_set_buf` means the incoming view's hooks see the window already showing its buffer — symmetric to the `on_blur` rule.

### D5b. Panel open mounts before opening the window

`panel.open()` (no args) and `panel.open(target_id)` follow this order:

1. If already open: focus the panel window with `nvim_set_current_win(panel.win)` and return.
2. If `order` is empty: raise a clear error ("`nvim-dapper`: cannot open main panel — no views registered. Call `panel.register_view(...)` first."). The panel does not create placeholder buffers it does not also own as a view's buffer (see D12; see I3 in the v0.1 review).
3. Resolve `target_id` in this order:
   a. The argument to `open(target_id)` if provided and registered.
   b. The pending `panes` hint (if `setup` configured `panes = { { id } }` and that id is now registered).
   c. `last_active_id` if set and still registered.
   d. The first id in `order`.
   If the `panes` hint references an unregistered id at this point, emit a single `vim.notify` warning naming it and fall through to (c)/(d).
4. Call internal `_mount_view(target_id)` if not yet mounted — this allocates the buffer, runs `on_mount`, runs `render`. The buffer now exists.
5. Call the placement adapter as `placement.open(target_buf)`. The adapter attaches `target_buf` to the new window *at creation time* (e.g. for splits, immediately after `:botright split` it calls `nvim_win_set_buf(0, target_buf)` before any redraw; for floats, the `nvim_open_win` call takes the buffer directly). At no point does the panel window display any other buffer.
6. Apply common window-local options (D9).
7. Set `ctxs[target_id].win = panel.win`.
8. Record `active_id = target_id` and update `last_active_id`.
9. Update winbar (the winbar renderer reads `active_id`).
10. Call `on_focus(target_buf, target_ctx)`.

**Why mount before placement.open:** the design's central UX claim is "no empty-buffer frame is visible to the user" (D5 rationale, spec scenario "Panel open creates exactly one window"). If the placement adapter opens the window first, the window is born holding whatever buffer the split inherits (typically the calling window's buffer for `:split`) before the panel can attach the target buffer. That is a one-frame flash of unrelated content — exactly what D5 was written to prevent. Mounting first means step 5 never has a "wrong buffer" to begin with.

**Placement adapter contract update:** each adapter exposes
`placement.open(buf) → win` (not `placement.open() → win`). The adapter is responsible for creating the window with `buf` already attached.

**Cycle:** `panel.cycle_view(direction)` resolves to `show_view(next_or_prev_id)` using registration order. Cycling past the end wraps. If no views are registered, cycle is a no-op (no error). If exactly one view is registered, cycle is a no-op (no work to do; no error).

**Latency budget:** the entire path from `show_view` entry to `on_focus` return must complete on the main thread without yielding. Views' `render` callbacks are expected to be synchronous and bounded (per project.md §2.4 and the §3.4 lazy-fetch rule that views will themselves uphold).

### D6. The switcher is a winbar; not a tab-bar primitive

The view-switcher affordance lives in `winbar` (Neovim 0.8+). The panel sets `vim.wo[panel.win].winbar = "<rendered switcher>"` whenever the active view changes.

**Why winbar over a top-of-buffer tab row:**

- Winbar is window-scoped, so it is automatically visible when the panel is open and gone when the panel is closed — no extra teardown.
- Winbar does not consume buffer lines, so views can use line 1 for their own content.
- Winbar renders independently of view buffer state, so switching views does not require any buffer-side rewrite.
- The alternative — extmarks at line 0 — would (a) need a pool concern, (b) interact with view-owned line 1 content, and (c) put us in the position of writing buffer content the view is supposed to own.

**Rendering shape:** `Variables  Stack  Breakpoints  Watches  REPL  Output` with the active view's segment painted by `DapperPanelActiveView` (linked to `Title` by default) and inactive segments by `DapperPanelInactiveView` (linked to `Comment` by default). The panel defines these `hi default link` lines via `_setup_static()`; users override in their colorscheme config without touching the panel.

**Literal segment composition.** Each segment opens its own highlight group explicitly; no segment relies on a previous segment's group still being in effect. For three views `A`, `B`, `C` with `B` active, the rendered winbar string is:

```
%#DapperPanelInactiveView# A %#DapperPanelActiveView# B %#DapperPanelInactiveView# C 
```

Forced by v0.1 review I5 — without explicit per-segment groups, swapping which segment is active changes the highlight of *every* segment after it, which is both a correctness hazard and complicates tests that assert "this segment has the active group."

**Switcher is not a fifth primitive.** Per §5, primitives are: main panel, inline values, investigation surface, source-level annotations. The winbar is part of the panel's own window surface — same primitive, different rendering channel within it. If a future proposal wants a true cross-window tab-bar, that proposal is the place to argue for a fifth primitive.

**Does the switcher write extmarks?** No. Winbar is set via `vim.wo.winbar`, which is a string with `%#HlGroup#` interpolation — no extmark API involved. The proposal does not consume `extmark-namespace-pool` unless a future revision adds richer switcher rendering.

### D7. Multi-pane: config shape committed, runtime deferred

`panel.setup({ panes = { { "variables" } } })` is the supported shape today. `panes` is an ordered list of pane specs; each pane spec is currently a list of one view id (the active view in that pane).

In v1, the panel rejects `setup` with any pane containing more than one view id, with the error message: `"main-panel v1 supports exactly one pane (got N). Multi-pane rendering is a future proposal."`. It also rejects `panes` with more than one entry. The default is `panes = nil`, equivalent to a single pane that hosts whatever view the user last activated.

**Deferred resolution of `panes` view ids.** Users typically call `panel.setup` from `init.lua`, before any view module has been required and therefore before any view has called `register_view`. Validating `panes[1][1]` against the registration table at `setup` time would force users to either (a) require all view modules eagerly in `init.lua`, defeating lazy loading, or (b) skip `panes` entirely. Neither is acceptable.

Instead: `setup` stores the configured `panes[1][1]` id as a `pending_panes_hint` (string or nil). On the first `panel.open()` (D5b step 3), the hint is resolved against the now-current registration table. If the id is registered, it is used as the initial-view target. If not, the panel emits exactly one `vim.notify` warning at warn level naming the unresolved id, then falls through to `last_active_id` → first registered. The hint is cleared after first resolution attempt — subsequent opens use normal last-active behavior. This decision is forced by the v0.1 review's C1.

**Why commit the shape now:**

- Phase 1 views are about to land. If we ship without committing the multi-pane shape, every view-author has to predict how their `register_view` call might interact with multi-pane. A frozen-but-unsupported shape eliminates that uncertainty.
- The shape is small: a list of lists. Future proposals add a `pane_id` to `ctx` and allow `nvim_win_set_buf` to target the correct pane window. Nothing in the registration API changes.

**Alternative considered:** don't mention multi-pane at all in v1. Rejected — that delegates the design to the first view-author who needs multiple variables panes side-by-side, which is the wrong layer to make the decision at.

### D8. No keybinds set here

This proposal exposes commands (`:DebugPanel`, `:DebugPanelToggle`, `:DebugPanelClose`, `:DebugView`) and programmatic functions (`show_view`, `cycle_view`, `toggle`, `close`, `is_open`, `current_view`). It binds *no keys*.

**Why:** project.md §3.10 says debugger keybinds get the prime ergonomic slots, and `add-debugger-keybinds` is the proposal that owns the keymap policy. A panel proposal that binds `<leader>du` (say) would lock that slot for everyone before the keybind proposal has a chance to argue for the right defaults.

**Command surface is still ours,** because user-facing commands are namespaced (`:Debug...`) and discoverable in `:command`; they are not a slot in a finite keybind space.

### D9. Window placement abstraction

`panel.setup({ placement = "bottom" | "right" | "float", height = ?, width = ? })` is the public knob. Internally, the panel implements three placement adapters with a common contract: `placement.open() → win`, `placement.close(win)`, `placement.is_panel_win(win) → bool`.

**Bottom (default):**

```
:botright <H>split
nvim_win_set_buf(win, view.buf)
```

Default `H = 15`. The panel records the source window so `close` does not steal focus from an unrelated window.

**Right:**

```
:botright <W>vsplit
nvim_win_set_buf(win, view.buf)
```

Default `W = 60`.

**Float:**

`nvim_open_win` with a centered configuration. Default size is `width = 0.6, height = 0.4` (fractional, resolved against `vim.o.columns`/`vim.o.lines`). Border is `"rounded"`. The panel does not set `mousemoveevent` or any focus-follow option on the float; if the user wants click-to-focus on the float they configure it themselves.

**Why three placements, all without sub-configuration of layout details (gutter, sign column, etc.):**

- `nvim-dap-ui` users expect a bottom split; floating windows are increasingly common for "quick peek" debugging on remote machines; right-split serves the wide-monitor configuration. These three cover the realistic ergonomic envelope.
- Sub-configuration (e.g. exact rows on screen, top-aligned floats) is the user's `winhighlight`/`winfixheight` job, not the panel's. We expose `panel.win` (read-only accessor `panel.get_win()`) so users can apply local options.

**Window options the panel always sets:** `winfixheight = true` (for bottom), `winfixwidth = true` (for right), `number = false`, `relativenumber = false`, `signcolumn = "no"` (views opt into sign columns by setting it on their own buffer — the panel's window-level default is "no"). `cursorline = true` to mark the active row, which helps in views with row-based selection.

### D10. Module shape and test hooks

`require("nvim-dapper.panel.main")` returns a singleton (mirroring the session-manager and extmark-pool patterns). Module-private state:

```lua
{
  views = { [id] = spec },        -- registration table
  order = { id, id, ... },         -- insertion order (also used by cycle)
  bufs  = { [id] = bufnr or nil },
  ctxs  = { [id] = ctx },
  mounted = { [id] = true },
  dirty   = { [id] = true },       -- set by request_redraw on inactive-mounted views; cleared on next render
  active_id = id or nil,
  last_active_id = id or nil,      -- retained across session_terminated; only reset by _reset()
  pending_panes_hint = nil or "v", -- D7 deferred panes id; cleared after first open
  win = win or nil,
  placement = "bottom" | "right" | "float",
  geometry = { height = ?, width = ? },
  auto_open = false,
  session_subscribed = false,
}
```

**Internal vs. public setup.** The module exposes two setup paths:

- `_setup_static()` (private, no args): creates the panel's augroup with `nvim_create_augroup("dapper-main-panel", { clear = true })`, registers the four user commands with `force = true`, registers the `WinClosed` autocmd under the augroup, installs the `hi default link` defaults for `DapperPanelActiveView` / `DapperPanelInactiveView`. Idempotent. Called once on module load and again from `_reset()`.
- `panel.setup(opts)` (public): consumes options, validates `placement`/`panes`/`geometry`, stores them in module state, calls `_setup_static()` defensively (so users who never call `setup` still have commands), then handles the session subscription with unsubscribe-before-subscribe (I1): if `session_subscribed`, `session.unsubscribe("main-panel")` first; then `session.subscribe("main-panel", handler)`; then `session_subscribed = true`. `setup` is the *only* entry point that subscribes.

Test hook `panel._reset()` (forced by v0.1 review C3):

1. Close the panel window if open (so wiping view buffers later does not force a buffer substitution while the window is still attached).
2. For every mounted view, call `_unmount_view(id)` (invokes `on_unmount`, wipes buffer via `nvim_buf_delete(buf, { force = true })`, clears `bufs[id]`, `mounted[id]`, `ctxs[id].win`).
3. If `session_subscribed`, call `session.unsubscribe("main-panel")` and set `session_subscribed = false`.
4. Clear `views`, `order`, `bufs`, `ctxs`, `mounted`, `dirty`, `active_id`, `last_active_id`, `pending_panes_hint`, `win`.
5. Call `_setup_static()` to re-register commands and augroup.

`_reset()` does NOT call public `setup(opts)`. The canonical test pattern is `panel._reset(); panel.setup({})`. This mirrors `extmark_pool._reset()` which calls its private `_setup()` (re-registers the `BufWipeout` autocmd) but does not synthesize a public setup with default opts — see `lua/nvim-dapper/extmark_pool/init.lua` line 287.

### D11. CI enforcement

A grep check fails CI if any file under `lua/nvim-dapper/` outside `lua/nvim-dapper/panel/` calls:

- `vim.api.nvim_open_win`,
- `vim.api.nvim_create_buf`,
- `vim.api.nvim_win_set_buf`,
- `vim.cmd("split")` / `vim.cmd("vsplit")` / `:botright split` patterns.

**Why grep over a Lua linter:** mirrors the precedent set by `extmark-namespace-pool` (D7 there). The rule is textual, the violations are textual, ASTs add no signal.

**Scope of the rule:** views must not own windows or create the panel buffer. They *may* create their own *helper* buffers if a view needs a popover (e.g. a future "evaluate" prompt), but the panel's window and the per-view buffer it manages are exclusively the panel's domain. If a view legitimately needs `nvim_create_buf` for an auxiliary purpose, the lint allows that file to opt out via a `-- @allow-window-api` magic comment at the top of the file — same shape as common Lua linter directives, kept narrow so violations remain easy to audit in review.

### D12. Empty state is the view's job, not the panel's

When no session is active and the panel is open, the active view's `render(buf, ctx)` is responsible for drawing an empty-state message. The panel does not write placeholder lines. The panel does not delete buffer contents on `session_terminated` either — it forwards the event to mounted views via `on_session_event`, and the view decides whether to clear.

**Why this allocation of responsibility:**

- Empty-state copy is view-specific: "No variables for current frame" vs "No breakpoints set". The panel cannot know what an empty REPL should say.
- Centralising the decision in the panel would force a "panel renders an empty buffer, view renders content" two-frame flicker on session start.
- Views already own buffer content for the live case; the empty-state case is just another input to the same `render`.

### D13. Subscriber id is reserved

The panel uses `subscriber_id = "main-panel"` exclusively. The panel's docs and contributing rules will note this reservation so other modules do not unsubscribe the panel by accident. Future panels (e.g. an investigation panel) use distinct ids (`"investigation-panel"`).

### D14. Per-view extmark-pool concerns are the view's responsibility

The panel does not allocate pool namespaces on behalf of views. A view that wants to write extmarks calls `pool.concern("<view-id>-<purpose>")` from inside its own callbacks. The panel only allocates a pool concern for *its own* needs, which in v1 are zero (the winbar is a string, not extmarks).

If a future revision adds an in-window switcher with extmark-based rendering, it allocates `pool.concern("main-panel-switcher")` at that time.

## Risks / Trade-offs

- **[Risk] First-focus mount adds latency on first view activation.** A view's `on_mount` may need to fetch initial data (subject to its own §3.4 lazy-fetch discipline). The panel does not block the editor during mount, but the visible buffer between `nvim_win_set_buf` and the first `render` could be empty for one frame. → **Mitigation:** the panel runs `render` *before* `nvim_win_set_buf` (D5), so the first frame is already rendered. Views whose `render` is itself async must paint a synchronous empty-state line first and update later — this is the existing §3.4 contract for them, not a new panel obligation.

- **[Risk] A view's `on_session_event` callback runs on the session-manager dispatch thread (synchronous main thread).** A view that blocks here freezes the editor and prevents the next event from being dispatched. → **Mitigation:** the session-manager spec already lints its own handlers for blocking primitives; the panel's fan-out call sites are explicitly subject to that same convention. The blocking-primitive contract is documented in `docs/contributing.md` for view authors. A textual CI lint mirroring the session-manager's lint shape is DEFERRED to the first view proposal that introduces production `register_view` call sites — v1 has no production callbacks to lint (only test ones), and linting test bodies for blocking primitives would produce false positives on intentional `vim.wait` synchronization within specs. Forced by v0.1 review I7.

- **[Risk] Panel-window discovery: a user closes the panel by `:q` instead of `:DebugPanelClose`.** The panel's recorded `win` would become invalid. → **Mitigation:** the panel registers a `WinClosed` autocmd under its augroup; when `ev.match == panel.win`, the panel clears `panel.win`, fires `on_blur` on the active view, and considers itself closed. Subsequent `:DebugPanel` reopens correctly. Tests cover this path.

- **[Risk] Auto-open on `session_started` could surprise users who don't want a popup mid-flow.** → **Mitigation:** auto-open is `false` by default per §3.10. The proposal documents this prominently; the `setup({ auto_open = true })` opt-in is the only way to enable it.

- **[Risk] Multi-pane shape commits a config key (`panes`) we cannot rename without a breaking change.** → **Mitigation:** the shape is minimal (a list of lists of view ids). If a future proposal needs richer pane configuration (size weighting, fixed-vs-floating panes), it extends the entry shape (`{ views = {...}, weight = 1 }`) without renaming the key. The risk of having committed *too early* is bounded by how small the committed surface is.

- **[Trade-off] No mouse handling on the winbar switcher.** → Accepted — keyboard-first plugin, mouse support can be a later proposal.

- **[Trade-off] No persistence of panel state across Neovim sessions.** → Accepted — the panel is a debug-session-scoped surface, and re-opening on Neovim launch creates UI noise that does not match user intent. Users who want persistence can script it.

- **[Trade-off] Per-view buffers cost a small amount of memory each.** → Accepted — bounded to ~6 Phase 1 views, scratch buffers are cheap, and the alternative (re-render on every switch) is worse on every other axis.

## Migration Plan

Greenfield — no panel exists today, no consumers exist today. The "migration" is forward-only:

1. Land this module under `lua/nvim-dapper/panel/main/`.
2. Land the CI grep at the same time so no future view PR introduces window/buffer creation outside the panel.
3. Update `docs/contributing.md` with the view-author contract: register via `panel.register_view`, do not call `nvim_open_win`/`nvim_create_buf`/`nvim_win_set_buf` outside the panel, do not subscribe to the session manager directly (the panel re-dispatches events to your `on_session_event`), do not call `nvim_create_namespace` (use the pool).
4. Add a section to `README.md` linking the panel module under the existing module list, once the panel lands.

Rollback: revert the module commit. No persistent state, no external surface, no consumers in-tree.

## Open Questions

None for v1. The four areas that *could* be open but are explicitly decided:

- Empty-state ownership: views, not panel (D12).
- Multi-pane: shape committed, runtime rejected with clear error (D7).
- Switcher rendering: winbar (D6); not a fifth primitive.
- First-focus mount vs eager mount: first-focus (D3).

## Decided extensions (not yet shipped)

- **Logging seam.** Mirroring `extmark_pool`'s decided extension: `panel._log = function(event, ...) end` is a no-op the panel can replace later. Call sites at `register_view`, `show_view`, `on_mount`/`on_unmount`, panel `open`/`close`, and the `on_session_event` fan-out. Costs nothing if unused.

- **Per-pane `ctx.pane_id`.** When multi-pane rendering lands, `ctx` gets a `pane_id` field. v1 always sets `pane_id = 1` so the future expansion does not require touching existing callback signatures.

- **`panel.request_redraw(view_id)` API.** Already in scope for v1 — views call this to ask the panel to re-invoke `render(buf, ctx)`. If the view is currently active, the panel calls `render` synchronously. If it is mounted-but-inactive, the panel marks it dirty and re-renders on the next activation. If it is unmounted, the call is a no-op. This is the only "view drives panel" surface; everything else flows panel → view.
