## Why

The user needs a single place to see *what is currently armed* — every
breakpoint, function breakpoint, exception filter, and logpoint —
and to enable, disable, remove, or edit each one without hunting
through source buffers. This is the third Phase 1 view
(`project.md` §7) and the first view whose actions are
side-effecting against the running session (toggle / remove / edit
condition). It exercises the human-vs-agent split (`project.md`
§3.2): these actions are human tools triggered by explicit user
action and therefore do NOT require a confirmation flow, even
though they mutate session state. The proposal records that
distinction explicitly so the contrast with an eventual
agent-proposed breakpoint tool remains visible.

## What Changes

- Add a `breakpoints` view module that registers with the main
  panel via `panel.register_view` (`id = "breakpoints"`,
  `name = "Breakpoints"`) and renders the currently armed
  breakpoints — source breakpoints (grouped by source path),
  function breakpoints, exception filters — as a collapsible,
  viewport-aware list. Logpoints render alongside source
  breakpoints with a distinct affordance.
- Subscribe to the session manager under subscriber id
  `"breakpoints-view"` for exactly three event kinds:
  `session_started`, `session_terminated` (the canonical
  event-kind name exported by
  `lua/nvim-dapper/session/events.lua`), and a new
  `breakpoint` event kind introduced by the modified
  `dap-session-manager` capability. All other kinds are
  ignored.
- Require `nvim-dapper.views.variables.conventions` for the
  tree/expand/empty/loading/jump-to-source/retry conventions and
  the shared `DapperVariables*` highlight groups. The view
  introduces exactly one new highlight group,
  `DapperBreakpointsDisabled`, to render disabled vs. enabled
  breakpoints (a semantic the existing groups cannot carry); the
  proposal justifies the addition explicitly per "Reusable view-
  author conventions" rules.
- Register the six universal named actions plus three view-specific
  side-effecting actions: `toggle-enabled`, `remove`,
  `edit-condition`. All three call `dap.session():request(...)` to
  mutate the adapter's breakpoint state via DAP `setBreakpoints` /
  `setFunctionBreakpoints` / `setExceptionBreakpoints`. Per
  `project.md` §3.2, these are *human* tools (triggered by an
  explicit user keybind) — no confirmation flow is required; the
  proposal records the distinction.
- **BREAKING (additive) for `dap-session-manager`:** add a
  `breakpoint` event kind to the manager's typed event stream,
  emitted on (a) DAP `event_breakpoint` arrivals (verification,
  change, removal), (b) the local `setBreakpoints` /
  `setFunctionBreakpoints` / `setExceptionBreakpoints` responses
  that this view will issue, and (c) the session's
  bootstrap-time pre-armed-breakpoint set. The manager remains a
  pure state/event module: no DAP request orchestration is added.
- Lazy / viewport-aware fetch: the breakpoint *list* is small
  (bounded by the user's own breakpoint count) and held in the
  session manager's state, so the view renders it without issuing
  any DAP request of its own for the list. The view defers
  *per-row source-line previews* (a single-line excerpt from the
  source buffer at the breakpoint's line) until the row enters
  the viewport, so a hundred breakpoints don't trigger a hundred
  source reads at mount.
- **Out of scope (explicit):** source-buffer sign rendering at
  breakpoint lines. That is a separate visual concern with its
  own `extmark_pool.concern(...)` namespace and will be the
  subject of `add-breakpoints-signs`. This view renders the
  *panel list*, not the source signs.

## Capabilities

### New Capabilities

- `breakpoints-view`: the breakpoints view as a registered
  consumer of the main panel — list-render shape, three
  side-effecting human-action contracts, the new
  `DapperBreakpointsDisabled` highlight group, reuse of the
  variables-view conventions module, source-line preview lazy
  load, and the standard subscriber-id / extmark-pool / event /
  CI-lint contracts.

### Modified Capabilities

- `dap-session-manager`: add a `breakpoint` event kind to the
  typed event stream, emitted on DAP `event_breakpoint`
  arrivals, on local breakpoint-mutation responses, and on
  session bootstrap; no DAP request orchestration is added.

## Coordination with sibling proposals

This proposal ships alongside `add-stack-view` and
`add-watches-view`. The three together register four panel
views (with `add-variables-view` already merged) and modify
two specs (`dap-session-manager` is touched by this proposal
and by `add-stack-view`; the `add-watches-view` does not
modify it). Cross-cutting concerns:

- **Session-manager delta merge.** `add-stack-view`'s delta
  adds `focus_frame` / `observe_frames` to the manager and
  does NOT change the event-stream kind set. This proposal's
  delta adds the `breakpoint` event kind (bumping the kind
  set from 10 to 11) and the three breakpoint accessors.
  The two deltas modify disjoint requirements, but both
  touch the `MODIFIED Requirements: Typed event stream`
  block. When applying both deltas, the resulting `kind` set
  MUST contain all 11 names — the OpenSpec merge must not
  drop entries. Recommended order: land `add-stack-view`'s
  delta first (it leaves the kind set alone), then this
  proposal's delta (which bumps it).
- **Recommended view-ship order.** `add-stack-view` →
  `add-watches-view` → this proposal. Stack-view has the
  smallest manager-delta and proves variables-view's
  conventions module is reusable. Watches-view has no
  manager delta and adds the persistence layer.
  Breakpoints-view lands last; it has the largest cross-spec
  footprint and benefits from patterns the prior two
  establish (per-row loading, error+retry, list-mutation
  atomicity).
- **Cross-view concurrency on `stopped`.** Each of stack /
  variables / watches issues its own DAP requests on
  `stopped` (one `stackTrace`, one `scopes`, N `evaluate`).
  No view coordinates with the others; per-view serial-drain
  is the contract, and the adapter receives the three views'
  requests in parallel on a `stopped` burst. This proposal
  adds no new fan-out at `stopped` (breakpoints view issues
  no list-fetch DAP request), so the burst footprint is
  unchanged here — but the global behaviour should be
  documented in `docs/contributing.md` once any of the three
  lands.
- **Shared `docs/contributing.md` edits.** All three
  proposals add a contributing.md entry reserving their
  subscriber id, extmark concern, filetype, and named
  actions. Whichever proposal lands first should establish
  the section structure (one subsection per view, in panel
  registration order); subsequent proposals append. The
  three edits will conflict trivially if applied in
  parallel.
- **Setup convenience.** Consider extending
  `lua/nvim-dapper/init.lua`'s `setup` to register all four
  views in a canonical order — currently each view's setup
  is independent and the winbar order depends on user
  `require` order. Not strictly in scope here, but worth a
  follow-up if user reports show inconsistent orderings.

## Impact

- New source tree: `lua/nvim-dapper/views/breakpoints/` and tests
  under `tests/views/breakpoints/`.
- Reserves session-manager subscriber id `"breakpoints-view"` and
  extmark-pool concern name `"breakpoints-view"` (one namespace
  request, `project.md` §3.5).
- Reserves filetype `dapper-breakpoints` (panel per-view-filetype
  convention).
- Reserves highlight group `DapperBreakpointsDisabled` (default-
  linked to `Comment`); justified because no existing
  `DapperVariables*` group carries the
  enabled-vs-disabled-vs-unverified semantic for breakpoint
  status. No other parallel highlight family is introduced.
- Modifies the session manager to introduce the `breakpoint`
  event kind, breakpoint-state tracking, and a small accessor
  surface (`current_breakpoints()`,
  `current_function_breakpoints()`,
  `current_exception_filters()`). The manager's CI lints (no DAP
  requests, no UI work) are unchanged.
- Out of scope (explicit): source-buffer sign rendering (separate
  `add-breakpoints-signs` proposal), conditional-breakpoint
  expression editor UI (handled by `edit-condition` invoking a
  `vim.ui.input` for now; a richer editor is a follow-up),
  setting NEW breakpoints from this view (the view operates on
  the armed list; *creating* breakpoints from source buffers is
  `add-debugger-keybinds`'s `:toggle-breakpoint` action), data
  breakpoints, instruction breakpoints (out of scope per
  `project.md` §4), keybind wiring
  (`add-debugger-keybinds`).
