## Context

The main panel today owns exactly one window and one switcher. All registered
views (stack, variables, watches, breakpoints, console) compete for that
single slot. project.md §5 reserves the right to a multi-pane layout *via
config*, but the current placement layer (`bottom`/`right`/`float`) and the
view registry both assume one window.

We have just merged REPL + Output into a single `console` view (commit
c9834a2). With that consolidation in place, the five registered views split
cleanly into "structural state" (stack/variables/watches/breakpoints) and
"interaction loop" (console). A two-pane layout that pins the interaction
loop on the right while keeping the structural views as a peer-switchable
set on the left is now a small extension to existing primitives rather than
a new primitive.

Constraints from project.md:
- §5: only the four UI primitives are allowed; multi-pane is a config of
  primitive #1, not a fifth primitive.
- §2.4: no UI freezes — pane creation must reuse the existing
  "mount-before-attach" discipline so neither pane shows a one-frame
  flash.
- main-panel/spec.md "Single-window panel primitive" is the requirement
  that this change explicitly modifies; everything else in the existing
  spec (`on_mount` once per session, `on_blur`/`on_focus` discipline,
  augroup `{ clear = true }` reuse, session subscriber id reservation,
  buflisted/bufhidden settings) stays load-bearing and is reused per pane.

## Goals / Non-Goals

**Goals:**
- Opt-in `layout = "split"` config that produces a 50/50 horizontal split
  inside the existing placement region (`bottom`/`right`/`float`).
- Each pane owns its own window, its own active view, and its own
  view-cycle list. View ids remain globally unique.
- Left pane registers `stack`, `variables`, `watches`, `breakpoints`;
  right pane registers `console`. View modules opt into a pane at
  registration time.
- Single-window layout is unchanged for users who don't opt in. Default is
  `layout = "single"`, preserving existing behavior bit-for-bit.
- Session events re-dispatch into mounted views in *both* panes, in
  registration order.
- Panes are bound as a unit: closing either pane closes the panel; reopen
  restores both with last-active views.

**Non-Goals:**
- More than two panes, vertical-stacked panes, or user-resizable splits
  beyond a fixed 50/50 default. (A future change can add geometry knobs.)
- Drag-and-drop reassignment of a view between panes at runtime.
- Per-pane placement modes (e.g. left pane bottom + right pane float).
  Both panes live in one placement region.
- A new UI primitive. This is a configuration of primitive #1
  (project.md §5).
- Changing the console view's internals or any structural view's render
  logic. The change is in the panel container, not in views.

## Decisions

### D1: Pane membership is declared at registration, not assigned later

`panel.register_view(spec)` gains an optional `pane` field with values
`"left"` or `"right"`. In single-window layout the field is recorded but
ignored — all views share one switcher. In split layout each pane only
shows views whose `pane` matches.

- **Why not runtime move?** A view's `on_mount` allocates a buffer and
  installs autocmds/extmarks bound to the window it focuses on; moving
  a mounted buffer between windows requires no work, but moving the
  *concept* of which switcher owns it would force the cycle list to
  mutate at runtime and complicate `cycle_view` semantics. Declaring at
  registration keeps the registry append-only (matching the existing
  insertion-order contract) and keeps switcher behavior identical to
  today, scoped per pane.
- **Why optional, not required?** Existing single-window users (and the
  default config) must not be forced to annotate every view. When the
  field is absent in single-window mode, registration succeeds as today.
  In split mode, a view registered without a `pane` MUST raise a clear
  error at registration time (fail-fast over silent placement).

### D2: Two windows, two view slots, one panel module

The panel module continues to own the lifecycle. Internally `panel.win`
becomes `panel.wins = { left = ..., right = ... }` (or `nil` for slots
not in use). Single-window mode stores its window in `wins.left` and
treats `wins.right` as `nil`, so `panel.is_open()` and `panel.get_win()`
keep working through a thin compatibility shim.

- **Why not two panel modules?** The session subscription is the heaviest
  shared invariant (subscriber id `"main-panel"`, idempotent setup). Two
  modules would need to coordinate that subscription. Keeping one module
  with two slots preserves the existing reservation and re-dispatch
  contract unchanged.
- **Why not generalize to N panes?** §5 says multi-pane is allowed via
  config but does not invite an arbitrary tiling system. Two panes
  cover the immediate need (structural / interaction) and bound the
  surface area we have to spec.

### D3: Split layout is built on top of an existing placement, not a fourth placement

`layout = "split"` is orthogonal to `placement`. With
`placement = "bottom", layout = "split"`, the placement adapter opens
its bottom split as today; the split-layout layer then runs a
`vsplit` inside that window and attaches each pane's buffer to its
window using the same "attach buffer before redraw" rule.

- **Why orthogonal?** Users may want a bottom shelf today and try a
  floating shelf tomorrow; making `layout` independent of `placement`
  avoids a combinatorial enumeration of placement values like
  `"bottom-split"`, `"float-split"`, etc.
- **Why fixed 50/50?** Matches the prompt and keeps geometry validation
  small. Knobs come later.

### D4: View-switching becomes pane-scoped

- `panel.show_view(id)` looks up the pane that owns `id` in split mode,
  focuses that pane's window, runs the standard
  blur-(maybe-mount)-attach-focus dance on that pane's window, and
  returns. In single-window mode, behavior is unchanged.
- `panel.cycle_view("next"|"prev")` cycles within the *focused* pane's
  view list. If the focused window is neither pane (user moved
  elsewhere), cycle is a no-op with a clear log line — never silently
  cycle on a pane the user is not in.
- `panel.current_view()` returns the active view of the focused pane in
  split mode; in single-window mode it returns the single active view
  (unchanged).
- New accessor `panel.pane_view(pane)` returns the active view id of the
  named pane (or `nil`), used by tests and future statusline.

### D5: Close-as-a-unit, open-restores-both

If the user closes either pane window (`:q`, mouse, etc.), the
`WinClosed` autocmd (already in place per existing spec, reading from
`ev.match`) closes the other pane in the same tick and clears
`panel.wins`. Reopening via `:DebugPanel` re-runs the split-layout
construction and restores each pane to its last-active view.

- **Why bind close?** Otherwise we get an asymmetric half-open state
  whose lifecycle would need its own scenarios. Forcing close-as-unit
  keeps the lifecycle a binary (open/closed) and lets the existing
  state-read accessors stay simple.
- **Last-active view per pane is remembered in module state** (not
  buffer state); the buffers persist due to `bufhidden = "hide"` so
  reopening is cheap.

### D6: Session re-dispatch fans out to both panes

The existing rule — every event invokes `on_session_event(buf, event,
ctx)` on every *mounted* view in registration order — is preserved.
Mounted views in either pane both receive the event. Pane membership
does not gate dispatch; it only gates which switcher a view appears
in.

## Risks / Trade-offs

- **Risk:** A view registered without a `pane` in split mode would be
  invisible if we accepted it silently. → **Mitigation:** raise at
  registration time when `layout = "split"` and `pane` is missing.
- **Risk:** Asymmetric pane close (user closes only the left window) →
  **Mitigation:** D5 binds close as a unit via the existing `WinClosed`
  autocmd. Repeated `setup()` still goes through `augroup ... { clear =
  true }`, so the autocmd does not stack.
- **Risk:** Existing tests that assert `panel.get_win()` returns a
  single window could break if `wins` is exposed naively. →
  **Mitigation:** keep `panel.get_win()` returning the focused pane's
  window in split mode and the only window in single mode; add
  `panel.pane_win(pane)` for new tests.
- **Risk:** `cycle_view` semantics change subtly for users who keep
  cursor outside the panel and rely on cycling from elsewhere. →
  **Mitigation:** in split mode, define cycle-from-outside as a no-op
  (and document it) rather than guessing a pane. Single-window mode is
  unchanged.
- **Trade-off:** Fixed 50/50 may not suit every screen width. Accepted
  for v1; geometry knobs are a follow-up.
- **Trade-off:** Pane membership is static per registration. Users who
  want `watches` on the right would have to override the view module's
  declared pane via a future config; out of scope here.
