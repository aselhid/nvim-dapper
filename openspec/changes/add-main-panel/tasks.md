## 1. Module scaffold

- [x] 1.1 Create `lua/nvim-dapper/panel/main/init.lua` returning a singleton module table.
- [x] 1.2 Define internal state tables per design.md D10: `views` (id → spec), `order` (insertion-ordered list of ids), `bufs` (id → bufnr or nil), `ctxs` (id → ctx), `mounted` (id → bool), `dirty` (id → bool, set by `request_redraw` on inactive-mounted views), `active_id`, `last_active_id` (retained across `session_terminated`; cleared only by `_reset`), `pending_panes_hint` (id string or nil, cleared after first `open`), `win`, `placement`, `geometry` (`{ height, width }`), `auto_open`, `session_subscribed`.
- [x] 1.3 Document the `ViewSpec` shape in module-level comments per design.md D1: required `id`, `name`, `render`; optional `on_mount`, `on_unmount`, `on_focus`, `on_blur`, `on_session_event`. Note that `ctx` is the same table across callbacks of one view (spec: "View context is the lifecycle handle").
- [x] 1.4 Define the `Ctx` shape: `{ panel, view_id, win, session, pane_id = 1 }`. `pane_id` is hard-coded to `1` in v1 (design.md "Decided extensions") so future multi-pane proposals do not have to retrofit callback signatures.

## 2. Setup and configuration

- [x] 2.1 Implement `panel.setup(opts)` accepting `placement` (`"bottom"` default, `"right"`, `"float"`), `height`, `width`, `auto_open` (default `false`), `panes` (default `nil`). Validate `placement` against the allowed set; raise a clear error per the "Configurable window placement" requirement. Validate `height` / `width` shape per spec ("Configurable window placement" — Defaults section): values `<= 0` raise; fractional values in `(0, 1)` are stored as ratios; integers stored as absolute rows/cols. Defaults when unset: bottom `height = 15`, right `width = 60`, float `width = 0.6` and `height = 0.4`.
- [x] 2.2 Implement `panes` shape validation per the "Multi-pane config shape" requirement: `nil` is fine; a single-entry list whose entry is a one-id list is fine; anything else raises a clear error naming the limitation as a "future proposal". DO NOT validate the contained id against the registration table — store it as `pending_panes_hint` for deferred resolution at first `open` (spec scenarios "panes referencing unregistered view id at setup time succeeds" and "panes hint resolves at first open"). If `panes` is removed/nil on a subsequent setup, clear `pending_panes_hint`.
- [x] 2.3 Implement an internal `_setup_static()` that creates the panel augroup via `nvim_create_augroup("dapper-main-panel", { clear = true })`, registers the four user commands with `force = true`, registers the `WinClosed` autocmd under that augroup (see 7.4), and installs the `hi default link` defaults (2.4). Idempotent. Called once on module load and again from `_reset()`. `_setup_static` does NOT subscribe to the session manager and does NOT consume opts.
- [x] 2.4 Install `hi default link DapperPanelActiveView Title` and `hi default link DapperPanelInactiveView Comment` inside `_setup_static()` (spec: "Default highlight links are installed").
- [x] 2.5 Inside public `panel.setup(opts)`: call `_setup_static()` defensively (so users who never call `setup` still have commands); then handle session subscription with unsubscribe-before-subscribe (forced by v0.1 review I1): if `session_subscribed` is true, call `session.unsubscribe("main-panel")` first; then `session.subscribe("main-panel", handler)`; set `session_subscribed = true`. This both guarantees exactly one subscription under `"main-panel"` and lets a fresh `setup` swap the handler closure so updated `auto_open` / `panes` options take effect (spec: "Panel subscribes exactly once across repeated setup calls"; spec: "Session-event re-dispatch into mounted views" subscription paragraph).

## 3. View registration API

- [x] 3.1 Implement `panel.register_view(spec)`. Validate required fields (`id`, `name`, `render`); raise an error naming the missing field per "Missing required field is rejected". Validate `id` is unique; raise an error per "Duplicate id is rejected".
- [x] 3.2 Append `id` to `order` and store the spec in `views[id]`. Allocate the per-view `ctx` table once (design.md D3): `{ panel = M, view_id = id, win = nil, session = require("nvim-dapper.session"), pane_id = 1 }`. Do NOT allocate a buffer here (mount-on-first-focus).
- [x] 3.3 Implement `panel.list_views()` returning a shallow copy of `order` for the duplicate-rejection scenario test and for the multi-pane `panes` validation that references registered ids.

## 4. Placement adapters

Each adapter's `open` takes the target view's bufnr and creates the window with that buffer already attached. This is forced by v0.1 review C2: opening the window first and attaching the buffer afterwards produces a one-frame flash of whatever buffer the split inherits, violating the design's "no empty-buffer frame" invariant (D5b "Why mount before placement.open").

- [x] 4.1 Implement `placement_bottom.open(buf)` → `win`. Run `:botright <H>split` (default H=15 from `geometry.height`), then immediately `nvim_win_set_buf(0, buf)` before yielding to redraw, then capture `win = nvim_get_current_win()`. Set `winfixheight = true` on that window.
- [x] 4.2 Implement `placement_right.open(buf)` → `win`. Run `:botright <W>vsplit` (default W=60 from `geometry.width`), then `nvim_win_set_buf(0, buf)`, then capture `win`. Set `winfixwidth = true`.
- [x] 4.3 Implement `placement_float.open(buf)` → `win`. Compute centered geometry against `vim.o.columns` / `vim.o.lines` (fractional defaults `width = 0.6`, `height = 0.4`; integer values treated as absolute cols/rows). Call `nvim_open_win(buf, true, { ..., border = "rounded" })` — the buffer is passed directly to `nvim_open_win`, so no separate attach step is needed (spec: "Float placement is centered with rounded border").
- [x] 4.4 Apply common window-local options to the panel window after open: `signcolumn = "no"`, `number = false`, `relativenumber = false`, `cursorline = true` (spec: "Window options are applied uniformly").
- [x] 4.5 Implement `placement.close(win)` for each adapter: call `nvim_win_close(win, true)` if `nvim_win_is_valid(win)`; otherwise no-op.

## 5. Mount-on-first-focus lifecycle

- [x] 5.1 Implement an internal `_mount_view(id)` that runs only if not already mounted: allocate the scratch buffer via `nvim_create_buf(false, true)`; set buffer-local options BEFORE invoking any view callback — `bufhidden = "hide"`, `buflisted = false`, filetype `dapper-<id>` (e.g. `dapper-variables`; spec: "Mount-on-first-focus lifecycle" buffer-local options paragraph); invoke `on_mount(buf, ctx)` if defined; invoke `render(buf, ctx)`. Set `mounted[id] = true`, `bufs[id] = buf`, clear `dirty[id]`. Per spec "First activation runs mount before render before window-attach before focus", `nvim_win_set_buf` and `on_focus` are NOT inside `_mount_view` — they belong to the show-view path (task 6.1) and the open path (task 7.1).
- [x] 5.2 Make `_mount_view(id)` idempotent: a second call is a no-op (spec: "Second activation does not re-mount").
- [x] 5.3 Implement an internal `_unmount_view(id)`: invoke `on_unmount(buf, ctx)` if defined; wipe the buffer via `nvim_buf_delete(buf, { force = true })`; clear `bufs[id]`, `mounted[id]`, `dirty[id]`, and `ctxs[id].win`. Used by `_reset()`, not by panel close.

## 6. View switching

- [x] 6.1 Implement `panel.show_view(id)` per design.md D5: validate id exists (raise on unknown per "Switching to an unknown id raises an error"); if panel is closed delegate to `panel.open(id)` and return (the open path handles the mount-before-attach contract per design.md D5b); if `id == active_id` no-op (spec: "Switching to the active view is a no-op"); else, in this order:
  1. If there is an active view, call `on_blur(active_buf, active_ctx)`. Wrap in `pcall` and emit `vim.notify` at ERROR level on failure — a panicking outgoing view must not strand `prev_ctx.win` or block the incoming switch (mirrors `in_panel_cleanup`/`unmount_view`/session-event fan-out error isolation; design D4).
  2. Immediately after `on_blur` returns, set `ctxs[active_id].win = nil` — BEFORE mounting or focusing the new view (forced by v0.1 review I6; spec: "ctx.win is set while the view is active and nil after on_blur returns").
  3. If `mounted[id]` is false, call `_mount_view(id)` (this allocates the buffer and runs `on_mount` + `render`). If `mounted[id]` is true and `dirty[id]` is true, invoke `render(bufs[id], ctxs[id])` here (BEFORE `nvim_win_set_buf`, so the user never sees stale content) and clear `dirty[id]`.
  4. Set `ctxs[id].win = panel.win`.
  5. Call `nvim_win_set_buf(panel.win, bufs[id])`.
  6. Record `active_id = id` and `last_active_id = id`.
  7. Update winbar (task 8.2). The winbar renderer reads `active_id`, so this MUST follow step 6.
  8. Call `on_focus(bufs[id], ctxs[id])`. Wrap in `pcall` so a panicking hook does not strand panel state; on error emit `vim.notify` at ERROR level.
- [x] 6.2 Implement `panel.cycle_view(direction)`. Validate direction is exactly `"next"` or `"prev"`; any other value (including `nil`, `"forward"`, `"backward"`, non-string) raises a clear error naming the invalid argument (spec: "Invalid cycle direction raises"). Zero views: no-op (spec: "Cycling with zero views is a no-op"). One view: no-op without invoking `on_blur`/`on_focus` (spec: "Cycling with one view is a no-op"). Otherwise resolve target id from `order` with wrap-around (spec: "Cycling wraps at the boundaries") and delegate to `show_view`.
- [x] 6.3 Implement state-read accessors per spec "State-read accessors": `panel.current_view()` returns `active_id` or `nil` (covering both "panel closed" and "no active view" — the latter is rejected by `panel.open` anyway via the "Opening panel with zero registered views raises" scenario). `panel.is_open()` returns `panel.win ~= nil and nvim_win_is_valid(panel.win)`. `panel.get_win()` returns `panel.win` or `nil`. `panel.list_views()` returns a SHALLOW COPY of `order` (a fresh table per call; mutation of the returned table must not affect internal state — spec "list_views returns a fresh copy").
- [x] 6.4 Implement `panel.request_redraw(view_id)` per the "Redraw request from view to panel" requirement: unknown id raises; if mounted and active, invoke `render` synchronously before returning; if mounted and inactive, set `dirty[id] = true` and return (task 6.1 step 3 handles the deferred render on next activation); if not mounted, no-op.
- [x] 6.5 Removed — dirty-flag wiring is folded into task 6.1 step 3 (render-when-dirty before `nvim_win_set_buf` on activation).

## 7. Open / close / toggle

- [x] 7.1 Implement `panel.open(target_id?)` per design.md D5b — mount-before-window, no placeholder buffers:
  1. If already open, focus the panel window (`nvim_set_current_win(panel.win)`) and return (spec: "DebugPanel focuses already-open panel").
  2. If `order` is empty: raise a clear error ("nvim-dapper: cannot open main panel — no views registered. Call panel.register_view(...) first.") per spec scenario "Opening panel with zero registered views raises". Do NOT create a placeholder buffer (forced by v0.1 review I3).
  3. Resolve `target_id` in this priority order: (a) the argument if provided and registered; (b) `pending_panes_hint` if set and now registered (clear `pending_panes_hint` after using it; if set but still unregistered, emit one `vim.notify` warning naming the id and clear `pending_panes_hint`); (c) `last_active_id` if set and still in `order`; (d) the first id in `order`.
  4. Call `_mount_view(target_id)` if `mounted[target_id]` is false. The view's buffer now exists and has been rendered.
  5. Call the placement adapter as `placement.open(bufs[target_id])` — the adapter creates the window with the target buffer already attached (task 4.1–4.3). Capture the returned win handle into `panel.win`.
  6. Apply common window-local options (task 4.4).
  7. Set `ctxs[target_id].win = panel.win`.
  8. Set `active_id = target_id`, `last_active_id = target_id`.
  9. Set `vim.wo[panel.win].winbar = _render_winbar()` (task 8.3) — the winbar renderer reads `active_id`, so this MUST follow step 8.
  10. Call `on_focus(bufs[target_id], ctxs[target_id])` if defined.
- [x] 7.2 Implement `panel.close()`: if `panel.win` is valid, invoke `on_blur(active_buf, active_ctx)` if there is an active view, then set `ctxs[active_id].win = nil` (matching the I6 ordering used in `show_view`); call the placement adapter's `close(panel.win)`; set `panel.win = nil` and `active_id = nil`; do NOT clear `last_active_id`; do NOT invoke `on_unmount` and do NOT wipe view buffers (spec: "Panel close removes the window but retains view buffers").
- [x] 7.3 Implement `panel.toggle()` as `if is_open() then close() else open() end`.
- [x] 7.4 Inside `_setup_static()` (task 2.3), register a `WinClosed` autocmd UNDER the panel's augroup `"dapper-main-panel"` (created with `{ clear = true }`, so repeated `_setup_static` calls replace the handler rather than stacking — forced by v0.1 review I4). The handler, when `ev.match == tostring(panel.win)`, runs the same in-panel cleanup `close` would (fire `on_blur` on active view, set `ctxs[active_id].win = nil`, clear `panel.win` and `active_id`; do NOT call `placement.close` because the window is already being closed by Neovim). MUST read the closed window from `ev.match`, NOT from `nvim_get_current_win()` (spec: "User-closed panel window is detected"; mirrors `extmark_pool/init.lua` line 99's `ev.buf` discipline). Test the dedup with two `setup` calls (spec scenario "WinClosed autocmd is deduplicated across repeated setup").

## 8. Winbar switcher

- [x] 8.1 Implement `_render_winbar()` returning a string composed of registered view names in `order`, where EACH segment opens its own highlight group explicitly (no segment relies on a preceding segment's group still being in effect — forced by v0.1 review I5; design.md D6 "Literal segment composition"). For view ids `a`, `b`, `c` with `b` active, the literal output is:

  ```
  %#DapperPanelInactiveView# a %#DapperPanelActiveView# b %#DapperPanelInactiveView# c 
  ```

  One space of padding on either side of each name, every segment prefixed by `%#<group>#`. Use view names (the `name` field), not ids. A unit test should assert that the literal substring containing the active view name is immediately preceded by `%#DapperPanelActiveView#`.
- [x] 8.2 Wire winbar update into `show_view` AFTER `nvim_win_set_buf` and BEFORE `on_focus`, per spec "Winbar updates on switch" — the update MUST be visible by the time `on_focus` returns.
- [x] 8.3 Set `vim.wo[panel.win].winbar` from `_render_winbar()` immediately after the placement adapter opens the window in task 7.1 (step 8).
- [x] 8.4 Do NOT call `nvim_create_namespace` or `nvim_buf_set_extmark` from anywhere in the winbar path — the winbar is a string. (Spec: "Panel does not initiate session-state effects" / "Module load does not call nvim_create_namespace".)

## 9. Session-event re-dispatch

- [x] 9.1 Inside `setup` (task 2.5), the session-manager handler iterates `order`, and for each `id` where `mounted[id]` is true and `views[id].on_session_event` is defined, invokes it as `views[id].on_session_event(bufs[id], event, ctxs[id])`. Wrap each invocation in `pcall`; on failure, `vim.notify` at error level with a message identifying the failing view id and the error text (spec: "View panic does not block peers").
- [x] 9.2 In the same handler, if `auto_open` is true and `event.kind == "session_started"` and the panel is currently closed AND `order` is non-empty, invoke `panel.open()` (spec: "Opt-in auto-opens on session_started"). The open path's view selection (panes hint → last-active → first) already matches "the active view is the previously last-active view, or the first registered view if no view has been active yet this Neovim session". If `order` is empty, auto-open is suppressed (do NOT raise — auto-open is a background effect and must not crash the session-event dispatch). DO NOT clear `last_active_id` on `session_terminated` — it is retained across session boundaries (forced by v0.1 review I8; spec scenario "last_active_id survives session_terminated").
- [x] 9.3 Verify the panel does NOT auto-clear any view buffer on `session_terminated` — the handler dispatches the event to mounted views' `on_session_event` and otherwise takes no action on view buffers (spec: "Session_terminated does not clear view buffers").
- [x] 9.4 Iterate a snapshot of `order` so a view that registers another view (or unmounts itself) during dispatch does not corrupt iteration — mirror the session-manager's "subscription mutation during dispatch is well-defined" pattern.

## 10. User-facing commands

- [x] 10.1 Register `:DebugPanel` via `nvim_create_user_command` to call `panel.open()`.
- [x] 10.2 Register `:DebugPanelToggle` calling `panel.toggle()`.
- [x] 10.3 Register `:DebugPanelClose` calling `panel.close()`. Idempotent against a closed panel (spec: "DebugPanelClose closes the panel without raising").
- [x] 10.4 Register `:DebugView <name>` with a `complete` callback that returns `panel.list_views()`. Inside the command callback, validate the arg is a registered id; on unknown id call `vim.notify` at error level with a message naming the unknown id and return (do NOT raise — spec "DebugView with unknown id reports an error" says the command "prints an error", not "raises"). On valid id call `panel.show_view(id)`.
- [x] 10.5 Make command registration idempotent: `nvim_create_user_command` with `force = true` (or guarded by an `if vim.fn.exists(":DebugPanel") == 2`) so repeated `setup` calls do not error.

## 11. Test reset hook

- [x] 11.1 Implement `panel._reset()` per the "Test reset hook" requirement, in this exact order (forced by v0.1 review C3 and M3 — closing the panel window before deleting view buffers avoids Neovim substituting another buffer into the still-attached panel window):
  1. If `panel.win` is valid, call the placement adapter's `close(panel.win)`; set `panel.win = nil`.
  2. For every `id` in `order` with `mounted[id]` true, call `_unmount_view(id)`.
  3. If `session_subscribed`, call `require("nvim-dapper.session").unsubscribe("main-panel")` and set `session_subscribed = false`.
  4. Clear all internal state tables: `views`, `order`, `bufs`, `ctxs`, `mounted`, `dirty`, `active_id`, `last_active_id`, `pending_panes_hint`.
  5. Call `_setup_static()` to re-create the augroup with `{ clear = true }`, re-register the four user commands with `force = true`, re-register the `WinClosed` autocmd, and re-install the `hi default link` defaults.

  `_reset()` does NOT call public `panel.setup(opts)`. The canonical test pattern is `panel._reset(); panel.setup({})` (the test calls setup explicitly with desired options). This mirrors `extmark_pool._reset()` (`lua/nvim-dapper/extmark_pool/init.lua` line 287).
- [x] 11.2 Mark `_reset` as private in module-level comments and exclude it from `docs/main-panel.md`.

## 12. Tests

- [x] 12.1 Create `tests/panel/main/init_spec.lua` with a `before_each` that calls `panel._reset()` then `panel.setup({})` so each test runs against a clean module. `_reset` itself re-runs `_setup_static` (commands + augroup + hi defaults); the explicit `setup({})` performs the session subscription with default options.

- [x] 12.2 Window / placement tests:
  - [x] 12.2.1 With one view registered, `panel.open()` creates one window; `panel.get_win()` returns it; closing returns `nil`.
  - [x] 12.2.2 `panel.open()` with `placement = "right"` sets `winfixwidth = true`; with `"bottom"` sets `winfixheight = true`; with `"float"` produces a floating window with `border = "rounded"`.
  - [x] 12.2.3 Unknown placement raises at `setup` time.
  - [x] 12.2.4 Window options `signcolumn`, `number`, `relativenumber`, `cursorline` are applied for every placement.
  - [x] 12.2.5 `panel.open()` with zero views registered raises (spec scenario "Opening panel with zero registered views raises"); no window is created.
  - [x] 12.2.6 First-open buffer-attachment: register a view whose `on_mount` writes a distinctive line into its buffer. Open the panel. Assert `nvim_win_get_buf(panel.get_win()) == bufs[id]` AND that the line is already present — proves there was no "wrong buffer" frame between window creation and target attach (spec scenario "Panel open creates exactly one window" — "no one-frame flash"). Use a spy that records the sequence of `nvim_win_set_buf` calls to assert the panel does NOT attach any other buffer to `panel.win` between window creation and the target.
  - [x] 12.2.7 `setup({ height = 0 })` and `setup({ width = -1 })` raise.

- [x] 12.3 Registration tests:
  - [x] 12.3.1 Insertion order is preserved across two registrations.
  - [x] 12.3.2 Duplicate id raises with a message identifying the id.
  - [x] 12.3.3 Missing `id` / `name` / `render` raises naming the missing field.
  - [x] 12.3.4 Registering with only required fields and then activating works (optional callbacks defaulted to no-ops).

- [x] 12.4 Mount-on-first-focus tests:
  - [x] 12.4.1 Registration alone does NOT call `on_mount` and does NOT create a buffer.
  - [x] 12.4.2 First activation runs callbacks in order: `nvim_create_buf` → `on_mount` → `render` → `nvim_win_set_buf` → `on_focus`. Verify by recording call order in spec callbacks; the `nvim_create_buf` and `nvim_win_set_buf` markers can be observed by capturing `vim.api` calls or by asserting `bufs[id]` and `nvim_win_get_buf(panel.win)` at the right callback points.
  - [x] 12.4.3 Second activation calls `on_mount` zero times across two activations, and the buffer handle is identical on both activations.

- [x] 12.5 View-switching tests:
  - [x] 12.5.1 Buffer contents written by view A persist after a round-trip A→B→A and the buffer handle is unchanged.
  - [x] 12.5.2 `show_view("A")` while A is already active is a no-op — `on_blur`/`on_focus` are not invoked.
  - [x] 12.5.3 `show_view("unknown")` raises with a message identifying the id.
  - [x] 12.5.4 `cycle_view("next")` from the last view wraps to the first; `cycle_view("prev")` from the first wraps to the last.
  - [x] 12.5.5 `cycle_view` with zero views is a no-op (no error).
  - [x] 12.5.6 `cycle_view` with exactly one view registered + active is a no-op — `on_blur`/`on_focus` are not invoked.
  - [x] 12.5.7 `show_view` on a closed panel opens it and activates the requested view.
  - [x] 12.5.8 `cycle_view("forward")` / `cycle_view(nil)` / `cycle_view(42)` each raise a clear error naming the invalid argument (spec scenario "Invalid cycle direction raises").
  - [x] 12.5.9 `ctx.win` ordering on switch (forced by v0.1 review I6): register two views A and B with spy `on_blur` callbacks that capture `ctx.win` on entry. Activate A, then `show_view("B")`. Assert: A's `on_blur` observed `ctx.win == panel.win` on entry; immediately after A's `on_blur` returns and before B's `on_mount`/`on_focus` runs, the panel's stored `ctxs["A"].win` is `nil`. Implement by adding a spy in B's `on_mount` that reads `panel._ctxs["A"].win` (test-only accessor) and confirms it is `nil`.

- [x] 12.6 Command tests:
  - [x] 12.6.1 `:DebugPanel` opens; second `:DebugPanel` while open focuses the window (verify `nvim_get_current_win() == panel.get_win()`).
  - [x] 12.6.2 `:DebugPanelToggle` twice from closed ends in closed; assert open between the two calls.
  - [x] 12.6.3 `:DebugPanelClose` is a no-op when already closed (no callback fired, no error).
  - [x] 12.6.4 `:DebugView <Tab>` completion returns the registered ids; integration check via `vim.fn.getcompletion("DebugView ", "cmdline")`.
  - [x] 12.6.5 `:DebugView nonexistent` prints an error and leaves `current_view()` unchanged.

- [x] 12.7 Winbar tests:
  - [x] 12.7.1 Open panel with three registered views; winbar string contains all three names; the active view's name is in the `DapperPanelActiveView` segment.
  - [x] 12.7.2 After `show_view("B")`, winbar is updated by the time `on_focus(B_buf, ctx)` returns — record winbar value inside the spy `on_focus` and assert.
  - [x] 12.7.3 After first `setup`, `:hi DapperPanelActiveView` reports a `default link` to `Title`; `:hi DapperPanelInactiveView` to `Comment`.

- [x] 12.8 Session-event re-dispatch tests:
  - [x] 12.8.1 Mounted views A and B receive `on_session_event` in registration order for a synthesised event (use the session manager's test hooks to inject a fake dispatch).
  - [x] 12.8.2 Unmounted view B does NOT receive events while A is mounted.
  - [x] 12.8.3 If A's `on_session_event` raises, B still receives the event; the error is logged with A's id (intercept `vim.notify`).
  - [x] 12.8.4 `panel.setup()` called twice does NOT result in two subscriptions — assert by counting handlers under `subscriber_id = "main-panel"` via the session manager's test introspection (or by counting calls to the spy handler).
  - [x] 12.8.5 `session_terminated` does NOT mutate view buffer contents — write content into a view buffer, dispatch a terminated event, assert content unchanged.
  - [x] 12.8.6 Snapshot iteration: a view's `on_session_event` that registers a new view mid-dispatch does not crash the dispatch, and the new view does NOT receive the in-flight event (mirrors session-manager's "subscription mutation during dispatch is well-defined").

- [x] 12.9 Auto-open tests:
  - [x] 12.9.1 Default `auto_open = false`: dispatching `session_started` while closed leaves the panel closed.
  - [x] 12.9.2 `auto_open = true`: dispatching `session_started` while closed opens the panel; the active view is the first registered view if no view was previously active.
  - [x] 12.9.3 `auto_open = true` with a prior active view: dispatching `session_started` opens to the last-active view.
  - [x] 12.9.4 `auto_open = true` with the panel already open: the window handle does not change and no view's `on_mount` is invoked again.
  - [x] 12.9.5 `auto_open = true` with zero views registered: dispatching `session_started` does NOT raise and leaves the panel closed (task 9.2 — auto-open suppressed when `order` is empty so the session-event dispatch is not crashed).
  - [x] 12.9.6 `last_active_id` survives `session_terminated` (forced by v0.1 review I8; spec scenario "last_active_id survives session_terminated"): with `auto_open = true`, activate view A, dispatch `session_terminated`, close panel, dispatch `session_started` — panel auto-opens to A.
  - [x] 12.9.7 Auto-open honours the panes hint (spec scenario "Auto-open honours the panes hint"): `setup({ panes = { { "X" } }, auto_open = true })` BEFORE registering `X`; then register `X`; then dispatch `session_started`. Assert the panel is open and `current_view() == "X"`. Covers the composition of task 9.2 (auto-open delegates to `panel.open()`) with task 7.1 step 3(b) (panes hint resolution).

- [x] 12.10 Multi-pane validation tests:
  - [x] 12.10.1 `setup({ panes = nil })` succeeds.
  - [x] 12.10.2 `setup({ panes = { { "variables" } } })` BEFORE registering `variables` succeeds (does not raise) — `pending_panes_hint` is stored (spec scenario "panes referencing unregistered view id at setup time succeeds"). Then register `variables` and call `panel.open()`: `variables` is activated as the initial view; no `vim.notify` warning is emitted (spec scenario "panes hint resolves at first open").
  - [x] 12.10.3 `setup({ panes = { { "variables" }, { "stack" } } })` raises with a message naming multi-pane as a future proposal.
  - [x] 12.10.4 `setup({ panes = { { "variables", "stack" } } })` raises with the same multi-pane message.
  - [x] 12.10.5 `setup({ panes = { { "missing" } } })` followed by registering some OTHER view `A` and calling `panel.open()`: panel opens with `A` active, `vim.notify` is invoked exactly once at warn level with a message naming `missing` (spec scenario "panes hint still unregistered at open time falls back"). Intercept `vim.notify` with a spy.
  - [x] 12.10.6 Panes hint survives a failed zero-views open (spec scenario "panes hint survives a failed zero-views open"): `setup({ panes = { { "variables" } } })` with NO views registered; `panel.open()` raises per the zero-views guard. Then register `variables` and call `panel.open()` — assert `current_view() == "variables"` and that `vim.notify` was not invoked on the successful open. Guards against a regression where `open()` clears `pending_panes_hint` on entry rather than at step 3(b).

- [x] 12.11 Context tests:
  - [x] 12.11.1 `ctx` received in `on_mount`, `on_focus`, `on_blur`, and a second `on_focus` is the same Lua table (identity check).
  - [x] 12.11.2 `ctx.win` ordering on the I6 path: inside `on_focus` for view V, `ctx.win == panel.get_win()`. Inside `on_blur` for V, `ctx.win == panel.get_win()` on entry. After `on_blur` returns (observed by reading `panel._ctxs["V"].win` from inside the NEXT view's `on_mount` or `on_focus`), `ctx.win == nil`.
  - [x] 12.11.3 `ctx.session == require("nvim-dapper.session")`.

- [x] 12.12 Redraw-request tests:
  - [x] 12.12.1 `request_redraw(active_id)` synchronously invokes `render` before returning.
  - [x] 12.12.2 `request_redraw(inactive_mounted_id)` does NOT invoke `render` immediately; the next `show_view(inactive_mounted_id)` invokes `render` before `nvim_win_set_buf` (i.e. before the user sees the buffer).
  - [x] 12.12.3 `request_redraw(unmounted_id)` is a no-op; the view's buffer is not created.
  - [x] 12.12.4 `request_redraw("unknown")` raises identifying the unknown id.

- [x] 12.13 WinClosed-detection test:
  - [x] 12.13.1 Open the panel, then close it via `nvim_win_close(panel.get_win(), true)` directly (simulating user `:q`); assert `panel.is_open()` returns false and that the active view's `on_blur` fired exactly once.
  - [x] 12.13.2 The WinClosed handler MUST read the closed window from `ev.match`, NOT from `nvim_get_current_win()`. Test by closing the panel window while a *different* window is current — a buggy handler that reads `nvim_get_current_win()` would mis-identify and fail this scenario.
  - [x] 12.13.3 WinClosed augroup dedup (forced by v0.1 review I4; spec scenario "WinClosed autocmd is deduplicated across repeated setup"): call `panel.setup({})` twice, then open and close the panel. The active view's `on_blur` MUST fire exactly once, not twice. Implement by spying `on_blur` and asserting call count == 1.

- [x] 12.14 `_reset` tests:
  - [x] 12.14.1 `_reset` invokes `on_unmount` on every mounted view exactly once.
  - [x] 12.14.2 Post-`_reset`, every previously-mounted view's buffer handle returns false from `nvim_buf_is_valid`.
  - [x] 12.14.3 Post-`_reset` and `setup({})`, `panel.list_views()` is empty and the panel is closed.
  - [x] 12.14.4 Post-`_reset`, the session manager no longer holds a subscription under `subscriber_id = "main-panel"` — assert by dispatching an event and confirming no panel-side handler runs.
  - [x] 12.14.5 Post-`_reset`, the four user commands `:DebugPanel`, `:DebugPanelToggle`, `:DebugPanelClose`, `:DebugView` are still defined (they were re-registered by `_setup_static` inside `_reset` per task 11.1 step 5). Assert via `vim.fn.exists(":DebugPanel") == 2`.
  - [x] 12.14.6 Ordering correctness (forced by v0.1 review M3): with one view active and its buffer holding content, `_reset` does not produce any "buffer substitution" warnings — the panel window is closed before the active view buffer is wiped. Assert via spy on `vim.notify` that no error/warning is emitted during `_reset`.
  - [x] 12.14.7 `_reset` is NOT a public-setup substitute (forced by v0.1 review C3): after `_reset`, `panel.is_open()` is false, `panel.current_view()` is `nil`, and a subsequent `panel.open()` raises (no views registered). Calling `panel.setup({})` after `_reset` is required to subscribe to the session manager.

- [x] 12.15 State-read accessor tests (spec "State-read accessors"):
  - [x] 12.15.1 `panel.current_view()` returns `nil` when the panel is closed (post-setup, pre-open).
  - [x] 12.15.2 `panel.current_view()` returns the active id while the panel is open.
  - [x] 12.15.3 `panel.list_views()` returns a fresh table per call: two calls return tables that are not the same reference; mutating the first does not affect the second.

- [x] 12.16 Singleton-identity tests:
  - [x] 12.16.1 Two `require("nvim-dapper.panel.main")` calls return the same table reference.

## 13. CI enforcement & no-coupling audit

- [x] 13.1 Add a script (or extend an existing test script) that greps files under `lua/nvim-dapper/` (NOT `tests/` — test fixtures legitimately create scratch buffers for unit tests of dispatch logic) for `nvim_open_win`, `nvim_create_buf`, `nvim_win_set_buf`, `:split`, `:vsplit` outside `lua/nvim-dapper/panel/`. Allow files with a top-of-file `-- @allow-window-api` magic comment to opt out. Fail non-zero on any unallowed hit. The lint scope must be spelled out as `lua/nvim-dapper/**/*.lua` in the script itself (not "Lua source files" generally) so future contributors do not accidentally narrow or widen it.
- [x] 13.2 Add a static import audit that fails if any file under `lua/nvim-dapper/panel/main/` requires `"dap"`, `"dap.listeners"`, or accesses `require("dap").session()`.
- [x] 13.3 DEFERRED to the first view proposal that introduces production `register_view` callbacks. Forced by v0.1 review I7: there are no production callbacks to lint in this proposal (only test ones), and linting test bodies for blocking primitives would produce false positives on intentional `vim.wait` synchronization. The view-author blocking-primitive contract IS documented in `docs/contributing.md` (task 14.2). The lint itself lands with `add-variables-view` (or whichever view proposal lands first), so the rule is introduced alongside its first real call site.
- [x] 13.4 Wire 13.1 and 13.2 into the existing test command documented in `README.md`.

## 14. Documentation

- [x] 14.1 Create `docs/main-panel.md` covering: `setup` options (placement, height/width, auto_open, panes), the `register_view(spec)` API and lifecycle ordering (mount → render → win_set_buf → focus), `ctx` shape, the `on_session_event` contract, `request_redraw` semantics, the four user-facing commands, and the winbar highlight groups. The `on_session_event` section MUST call out as a sharp edge (its own subsection, not a buried bullet) that views which have never been activated do NOT receive `on_session_event` callbacks — including `session_terminated`. A view author whose mental model is "I'll clear my view's state on `session_terminated`" must understand: (a) if the view was never activated, there is no buffer and no state to clear, so the missed event is correct, not a bug; (b) any session-lifecycle work that must happen regardless of activation belongs outside the panel (subscribe to the session manager directly under a distinct subscriber id), but this is a strong code smell and should be questioned. The rationale (laziness invariant — fan-out to unmounted views would force the panel to materialise contexts/buffers for views the user has not opened) MUST be stated so future readers do not "fix" the design.
- [x] 14.2 Add a "View author contract" section to `docs/contributing.md`: register via the panel, no direct `nvim_open_win`/`nvim_create_buf`/`nvim_win_set_buf` outside the panel module, no direct `nvim-dap` listeners (subscribe to the session manager via the panel re-dispatch path), no `nvim_create_namespace` (use the extmark pool). Mirror the existing session-manager and extmark-pool boundary rules.
- [x] 14.3 Add a pointer in `README.md` under the existing module list once the panel lands.

## 15. Code-review follow-ups

This section is empty at planning time and is populated during `/opsx:apply` as code review surfaces follow-up items. Subtasks added here mirror the precedent set by `add-extmark-namespace-pool` task §11 (which was likewise empty at proposal time). Do NOT treat this as a placeholder for pre-implementation work — there are no §15 tasks to do before code review begins.
