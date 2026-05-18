## Why

The main panel exists but has no production views. The variables view is
the highest-value Phase 1 view for the debugger-forward identity
(`project.md` §2.1) and is also the most latency-critical surface in the
entire UI: naive eager fetching of scopes and variables is the dominant
performance complaint across prior-art debuggers (design-doc §3.6,
constitution §3.4). Resolving it first establishes the tree, lazy-fetch,
empty-state, loading-state, jump-to-source, and named-action conventions
that the three sibling Group A views (`stack`, `breakpoints`, `watches`)
will adopt by reference.

## What Changes

- Add a new `variables` view module that registers with the main panel
  via `panel.register_view` and renders the current frame's scopes and
  variables as a collapsible, lazy, viewport-aware tree.
- Subscribe to the session manager under a new subscriber id
  (`"variables-view"`) for `stopped`, `frame_changed`, `continued`, and
  `terminated`. No other event kinds are consumed.
- Define five reusable view-author conventions surfaced as explicit
  spec deliverables (not buried in implementation): **tree-rendering
  recipe**, **expand/collapse named-action shape**, **empty-state
  shape**, **loading-state shape**, **jump-to-source named-action
  shape**. Subsequent Group A proposals reference these by name.
- Define a **named-action surface** (`view.action(name, handler)`-style
  registration) the view uses to publish `expand`, `collapse`,
  `expand-all-children`, `collapse-all-children`, and `jump-to-source`
  as actions. Keybindings to these actions are explicitly NOT part of
  this proposal — they are owned by `add-debugger-keybinds`.
- **BREAKING for the session-manager CI lint:** narrow the existing
  isolation lint so files under `lua/nvim-dapper/views/` may call
  `require("dap").session():request(...)` for the express purpose of
  issuing DAP `scopes` and `variables` requests. All other forms of
  `dap.session` access and any use of `dap.listeners` remain forbidden
  everywhere outside `lua/nvim-dapper/session/`. The session manager
  itself remains a pure state/event module — it does NOT gain a
  request-proxy API. The narrowing is the minimum surface needed for
  views to do their job without an over-broad helper that would invite
  further coupling.

## Capabilities

### New Capabilities

- `variables-view`: the variables view as a registered consumer of the
  main panel, including its lazy/viewport-aware fetch policy, expensive-
  scope handling, large-array paging, lazy-variable (`presentationHint.lazy`)
  handling, type-aware value rendering, jump-to-source, the five
  view-author conventions listed above, and the named-action surface.

### Modified Capabilities

- `dap-session-manager`: narrow the CI isolation lint in
  "Downstream isolation enforced by CI" to permit view files to call
  `dap.session():request(command, args, cb)` for `scopes` and
  `variables` requests only. No behavioural change to the manager itself.

## Impact

- New source tree: `lua/nvim-dapper/views/variables/` and tests under
  `tests/views/variables/`.
- Reserves session-manager subscriber id `"variables-view"` and
  extmark-pool concern name `"variables-view"` (one namespace request,
  per `project.md` §3.5).
- Reserves filetype `dapper-variables` (already implied by the panel's
  per-view filetype convention).
- Modifies the CI lint script that enforces session-manager isolation
  to add a narrow allowance for view files calling
  `dap.session():request(...)`. No behavioural change to the session
  manager module.
- Establishes load-bearing conventions consumed by the upcoming
  `add-stack-view`, `add-breakpoints-view`, and `add-watches-view`
  proposals. Those proposals will reference this spec's named
  conventions rather than re-derive them.
- Out of scope (explicit): `setVariable` write path, hover/preview
  floats, hex/binary numeric toggles, per-type custom visualizers
  (`project.md` §4), watch pinning, inline virtual-text rendering
  (`add-inline-virtual-text-values`), keybind wiring
  (`add-debugger-keybinds`).
