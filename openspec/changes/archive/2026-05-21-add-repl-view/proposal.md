## Why

The user needs a free-form expression surface — type an expression
against the current frame, see its value, iterate. The REPL is that
surface, and it is the fifth Phase 1 view (`project.md` §5, §7;
`docs/design-v0.5.md` §6). It is the first panel view that takes
*user input* (the four predecessors — variables, stack, breakpoints,
watches — render adapter state with at most a `vim.ui.input` modal
for list mutations). The REPL therefore introduces a small new
surface inside the main panel: a single-line, in-buffer `> ` prompt
appended below an append-only transcript.

Semantically the REPL is variables-view-with-an-input-line: every
submitted expression hits the adapter via `evaluate` (DAP `context =
"repl"`), the response is appended to the transcript, and a response
whose `variablesReference > 0` becomes an expandable subtree using
the variables-view child-fetch / paging contracts verbatim. The view
re-derives nothing: it pulls the tree / loading / empty-state /
jump-to-source surface from `nvim-dapper.views.conventions`.

Unlike watches, the REPL has no per-pause re-evaluation: each
transcript entry is a *one-shot* result frozen at the frame it was
issued against. A new `stopped` or `frame_changed` does not refresh
prior entries (the user is encouraged to re-submit; doing so cheaply
via `<Up>` recall is part of the view).

## What Changes

- Add a `repl` view module that registers with the main panel
  via `panel.register_view` (`id = "repl"`, `name = "REPL"`) and
  renders a two-region buffer: an append-only **transcript** region
  followed by a single-line **prompt** region of the shape `> `.
- Subscribe to the session manager under subscriber id `"repl-view"`
  for exactly four event kinds: `session_started`,
  `session_terminated`, `stopped`, `continued`. The kinds map to:
  * `session_started` → enable the prompt (transition from
    `no-session` empty state to a live prompt; transcript is cleared
    if a prior session ran in this process).
  * `stopped` → annotate the prompt with the now-focused frame id
    so submissions resolve to that frame.
  * `continued` → disable the prompt while the focused thread is
    running (the adapter rejects `evaluate` mid-run); the prompt
    region renders a disabled placeholder until the next `stopped`.
  * `session_terminated` → clear the focused-frame annotation,
    disable the prompt, and render the `no-session` empty state.
- Require `nvim-dapper.views.conventions` for the tree / expand /
  empty-state / loading / jump-to-source / retry conventions and the
  shared `DapperVariables*` highlight groups. No new highlight family
  is introduced; the prompt's `> ` glyph and the disabled-prompt
  placeholder both render under `DapperVariablesMeta`. The user's
  submitted expression line renders under `DapperVariablesName`; the
  result line renders under the same type-aware groups the
  variables-view tree uses.
- Reuse the variables-view's child-fetch policy for expanding
  `variablesReference > 0` results: the row with the result becomes
  expandable and `expand` fetches the children via `variables` with
  `start = 0`, `count = page_size` — the same shape variables-view
  uses, cross-referenced rather than re-derived. Paged child fetches
  use the variables-view-style `load-more` action.
- Register exactly eleven named actions: the six universal
  conventions actions (`expand`, `collapse`, `expand-all-children`,
  `collapse-all-children`, `jump-to-source`, `retry`); the
  variables-view-style `load-more` for paged child fetches of
  expanded results; and four REPL-specific actions — `submit`
  (default-bound to `<CR>` in insert-mode while the cursor is on
  the prompt line), `recall-previous` and `recall-next` (default-
  bound to `<Up>` / `<Down>` in insert-mode while the cursor is
  on the prompt line) for in-session history recall, and
  `clear-transcript` (no default keymap; documented as a command).
- **Submission semantics:** `submit` issues exactly one `evaluate`
  request with `context = "repl"`, `expression = <prompt text>`,
  `frameId = manager.current_frame()`. The prompt line is consumed
  (cleared), the submitted expression is appended to the transcript
  as a `> <expr>` line, a single loading placeholder is appended
  beneath it, and the response (or error) atomically replaces the
  placeholder when it arrives — never partial-write of a half-known
  result.
- **In-session history recall:** an in-process ringbuffer of the
  last `history_size` (default 100) submitted expressions. `<Up>`
  walks back, `<Down>` walks forward; both replace the prompt
  region's text. History does NOT persist across Neovim restarts
  (decided in proposal review); see `docs/design-v0.5.md` §6 for
  the broader transcript-ephemerality rationale.
- **No-session and continued states:** when `current_session()`
  returns nil, the buffer renders the convention `no-session`
  empty-state message in the transcript region and the prompt
  region renders a disabled placeholder (`> (no active session)`)
  under `DapperVariablesMeta`. The `submit` action is a no-op with a
  user-facing `vim.notify` (level `WARN`) explaining why. The same
  pattern applies during `continued` (running state), with the
  message `"Session running"`. Submissions are NOT queued in v1
  (decided in proposal review).
- **Transcript-region protection:** the transcript region above the
  prompt line is read-only — the buffer is `modifiable = true`
  (otherwise the prompt is unusable) but every line above the
  prompt line is guarded by a `TextChanged` / `TextChangedI` hook
  that reverts any edit outside the prompt region. The prompt
  region is exactly one line and lives at the last line of the
  buffer; the hook detects writes to any earlier line and re-renders
  from view state.
- **Lazy / viewport-aware fetch:** one `evaluate` per submission,
  child fetches deferred to `expand` per variables-view D4, paged
  child fetching identical to variables-view's "Paged fetching for
  large lists" requirement. The transcript is bounded by
  `max_transcript_entries` (default 500); older entries are dropped
  from the head of the buffer when the bound is exceeded.

## Capabilities

### New Capabilities

- `repl-view`: the REPL view as a registered consumer of the main
  panel — append-only transcript plus single-line in-buffer prompt,
  per-submission `evaluate` with `context = "repl"`, full reuse of
  the variables-view child-fetch / paging / lazy-presentation
  contracts for results whose `variablesReference > 0`, in-process
  history recall, and the standard subscriber-id / extmark-pool /
  event / CI-lint contracts.

### Modified Capabilities

- `view-conventions`: lifts four cross-view patterns that watches-view
  and the REPL view both follow into the conventions module so future
  views compose them rather than re-derive: the single-in-flight DAP
  request queue, the generation-counter stale-response rejection
  mechanism (taxonomy of bump events stays per-view), the
  `clear_on_terminate` configuration convention for views with across-
  session rendered state, and the editable-region `TextChanged` guard
  pattern for views with a user-editable region inside an otherwise
  read-only buffer. These are *additive* documentation requirements
  (`conventions.fetch_policy`, `conventions.staleness`,
  `conventions.clear_on_terminate`, `conventions.editable_region`); no
  existing convention field is removed or reshaped. Watches-view and
  any future paused-state view continue to enumerate their own bump-
  event set; the convention covers only the shared mechanism.

The session manager already exposes a typed event stream covering the
four event kinds the REPL needs, plus the view-allowed
`dap.session():request(...)` channel for adapter requests (per
`dap-session-manager` spec's view-isolation rule narrowed in
`add-variables-view`). No `dap-session-manager` delta is required.

## Coordination with sibling proposals

This proposal ships after `add-watches-view` and is the fifth (of
six) Phase 1 views. Its only soft dependency on the four prior
view changes is the `nvim-dapper.views.conventions` module
(landed by `extract-view-conventions-module`); no other view's
source code is read or modified. There is no `dap-session-manager`
delta, so the recommended landing order is straightforward: this
proposal can land at any time after `add-watches-view` and
independently of any concurrent breakpoints-view follow-ups.

The sixth Phase 1 view (output view) is a separate, later
proposal. The REPL view explicitly does NOT consume the
session-manager `output` event kind — that is the output-view's
domain, and folding adapter stdout/stderr into the REPL
transcript would conflate two distinct surfaces.

## Impact

- New source tree: `lua/nvim-dapper/views/repl/` and tests under
  `tests/views/repl/`.
- Reserves session-manager subscriber id `"repl-view"` and
  extmark-pool concern name `"repl-view"` (one namespace request,
  `project.md` §3.5).
- Reserves filetype `dapper-repl`.
- Reserves panel view id `"repl"` and human name `"REPL"`.
- No on-disk persistence reserved (transcript and history are
  ephemeral per `proposal-review` decisions). No `stdpath('data')`
  files are written.
- No modifications to existing specs. Re-uses the view-conventions
  module and the existing view-allowed
  `dap.session():request(...)` channel.
- Out of scope (explicit): persisting the transcript or history
  across Neovim restarts; merging adapter `output` events into the
  REPL transcript (`add-output-view`); `setVariable` from inside
  result-tree expansions (variables-view explicitly defers writes
  too); arbitrary-line input (multi-line expressions — v1 is one
  line per submission, terminating `<CR>` on the prompt line);
  syntax-highlighted prompt input via Treesitter / LSP (v1 prompt
  is plain text); per-project / per-workspace history;
  command-style REPL meta-syntax (`.clear`, `.help` — the named
  action surface and `:DebugReplClear` user command cover the
  v1 needs); keybind wiring outside the view buffer itself
  (`add-debugger-keybinds`).
