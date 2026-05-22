# console-view Specification

## Purpose
Define the Console view's registration, rendering, prompt behavior,
session integration, REPL submission, output handling, and action surface.
## Requirements
### Requirement: Registration with the main panel

The console view SHALL register itself with the main panel via
`panel.register_view` with `id = "console"`, `name = "Console"`, and a
`render` function. It MUST also supply `on_mount`, `on_unmount`,
`on_focus`, `on_blur`, and `on_session_event` lifecycle callbacks.
Registration MUST happen at view-module setup time, before the user
opens the panel, but MUST NOT trigger any DAP request, buffer
creation, or namespace allocation until the panel first mounts the
view.

#### Scenario: View module setup registers exactly one view
- **WHEN** `require("nvim-dapper.views.console").setup({})` is invoked once
- **THEN** `panel.list_views()` contains `"console"` exactly once

#### Scenario: View id is reserved
- **WHEN** a third-party module attempts
  `panel.register_view({ id = "console", ... })` after this view's setup
- **THEN** `register_view` raises the standard duplicate-id error
- **AND** the console view's registration is unchanged

#### Scenario: Module setup performs no DAP or buffer work
- **WHEN** `require("nvim-dapper.views.console").setup({})` is invoked
- **THEN** no DAP request is issued
- **AND** no buffer is created
- **AND** the extmark pool has not yet been asked for a namespace

### Requirement: Subscriber id reservation

The console view SHALL hold the session-manager subscriber id
`"console-view"` for its exclusive use. The view MUST subscribe at its
first `on_mount` (not at module setup) and MUST unsubscribe at
`on_unmount`. Re-mount after `on_unmount` MUST re-subscribe.

#### Scenario: First mount subscribes
- **WHEN** the view is mounted for the first time
- **THEN** the session manager holds exactly one subscription under
  `subscriber_id = "console-view"`

#### Scenario: Unmount unsubscribes
- **WHEN** the view's `on_unmount` is invoked
- **THEN** the session manager holds zero subscriptions under
  `subscriber_id = "console-view"`

#### Scenario: Re-mount re-subscribes
- **WHEN** the view is unmounted and then mounted again
- **THEN** the session manager holds exactly one subscription under
  `subscriber_id = "console-view"`

### Requirement: Single namespace from the extmark pool

The view SHALL request exactly one extmark namespace from the central
pool with concern name `"console-view"` at first mount, and SHALL use
that single namespace for every extmark it emits (category prefix
pills, prompt glyph, type-coloured value spans, indent guides,
expand/collapse markers, error pills, paging affordances,
disabled-prompt placeholder). The view MUST NOT call
`vim.api.nvim_create_namespace` directly.

#### Scenario: First mount requests one namespace
- **WHEN** the view is mounted for the first time
- **THEN** `extmark_pool.concern("console-view")` has been called exactly once

#### Scenario: Module audit shows no direct namespace creation
- **WHEN** static import audit runs against `lua/nvim-dapper/views/console/`
- **THEN** no file in that directory calls `vim.api.nvim_create_namespace`

### Requirement: Reuses view-conventions module

The view SHALL require `nvim-dapper.views.conventions` and use its
published constants for tree rendering (`indent_step`,
`marker_collapsed`, `marker_expanded`), empty-state text, loading
placeholders, the jump-to-source contract (stored-candidate window →
first-non-panel-window → new-horizontal-split fallback order), the
retry highlight group, `fetch_policy` (single-in-flight DAP request
queue), the generation-counter staleness contract, and the
`editable_region` TextChanged guard pattern. The view MUST NOT
re-derive these constants locally. The view SHALL reuse the
variables-view-published `DapperVariables*` highlight family for
type-aware value rendering and SHALL NOT introduce parallel
`DapperConsole*` / `DapperRepl*` highlight families.

#### Scenario: Module audit shows conventions import
- **WHEN** static import audit runs against `lua/nvim-dapper/views/console/`
- **THEN** at least one file in that directory requires
  `"nvim-dapper.views.conventions"`

#### Scenario: View does not redefine convention fields
- **WHEN** static lint runs against `lua/nvim-dapper/views/console/`
- **THEN** no file in that directory contains a local definition of
  `tree`, `actions`, `empty_states`, `loading`, `jump_to_source`, or
  `retry` shaped to shadow the conventions module's tables
- **AND** no file in that directory introduces a highlight group whose
  name begins with `DapperConsole` or `DapperRepl`

### Requirement: Session state is read via accessors, not event payload

The view SHALL obtain all live session state — focused session id,
focused thread id, focused frame id, active/paused status —
exclusively through the session manager's pull accessors. The view
MUST NOT read the `data` field of any `dapper.SessionEvent` it
receives (with the sole exception of OUTPUT events, where
`event.body.output`, `event.body.category`, and `event.body.source`
are the canonical payload).

#### Scenario: Stopped handler reads focused frame via accessor
- **WHEN** the view receives a `stopped` event from the panel's re-dispatch
- **THEN** the handler reads the focused frame id via `session.current_frame()`
- **AND** the handler does not read `event.data`

#### Scenario: View source files pass the session-manager-isolation CI lint
- **WHEN** the session-manager-isolation lint runs against
  `lua/nvim-dapper/views/console/`
- **THEN** no file reads the `data` field of a non-`output` session event

### Requirement: Two-region buffer layout

The view's scratch buffer SHALL be laid out as exactly two contiguous
regions in this order:

1. The **transcript region**: an ordered projection of the view's
   internal entry vector. Each entry projects to one or more buffer
   lines per the "Entry rendering" requirement. The first transcript
   line starts at line 1.
2. The **prompt region**: exactly one line at the last line of the
   buffer. When active, the prompt line's buffer text is the
   user-editable expression text only; the visible `> ` prompt glyph is
   rendered as non-editable prompt decoration and MUST NOT be part of
   the buffer text returned by `nvim_buf_get_lines`. When disabled, the
   prompt region visibly presents `> (session running)` or
   `> (no active session)` and is gated by `nomodifiable` per the
   disabled-prompt requirement. The cursor is positioned at the end of
   the active prompt line's expression text on `on_focus`.

When the entry vector is empty, the transcript region renders the
convention `no-session` empty-state message (when no session is active)
OR the convention `no-data` empty-state message (when a session is
active but no entries have been appended yet). The prompt region is
always present, even when an empty state is rendered above it.

The buffer is a scratch buffer with the following options set at first
mount (and re-asserted on every re-mount): `buftype = "nofile"`,
`bufhidden = "hide"`, `swapfile = false`, `modifiable = true`,
`filetype = "dapper-console"`.

The transcript-region read-only invariant is enforced by the
"Transcript-region protection" requirement via the editable-region
`TextChanged` guard pattern published by `view-conventions`.

The buffer is rendered in exactly one window — the panel's single
window per the main-panel "one window per view" contract.

#### Scenario: Initial mount shows prompt-only layout with no-session message
- **WHEN** the view is mounted for the first time with no active session
- **THEN** the buffer's first line renders the convention `no-session`
  empty-state message
- **AND** the buffer's last line visibly presents `> (no active session)`
- **AND** no entries are present in the vector

#### Scenario: Buffer options are set at first mount
- **WHEN** the view's scratch buffer is created at first mount
- **THEN** `nvim_buf_get_option(buf, "buftype")` returns `"nofile"`
- **AND** `nvim_buf_get_option(buf, "bufhidden")` returns `"hide"`
- **AND** `nvim_buf_get_option(buf, "swapfile")` returns `false`
- **AND** `nvim_buf_get_option(buf, "filetype")` returns `"dapper-console"`
- **AND** `modifiable` is governed by the
  "Disabled prompt blocks input via `nomodifiable`" requirement — it is
  `true` only when the prompt-state is `active` at the end of the most
  recent render

#### Scenario: Mixed entry vector projects in arrival order with prompt at last line
- **WHEN** the entry vector contains, in this order: an output entry
  for `[out] hello`, a REPL entry for submission `1+1` resolved to value
  `2`, an output entry for `[err] oops`
- **THEN** the buffer's lines, top to bottom, are:
  1. `hello` (with `[out] ` virtual-text prefix)
  2. `> 1+1` (echoed-expression line)
  3. `2` (value line)
  4. `oops` (with `[err] ` virtual-text prefix)
  5. an empty active prompt line with visible `> ` prompt decoration

### Requirement: Disabled prompt blocks input via `nomodifiable`

The view SHALL set the buffer's `modifiable` option to `false` when the
prompt region renders a disabled placeholder (`> (session running)` or
`> (no active session)`). When the prompt region renders as active, the
view SHALL set `modifiable` to `true` and the prompt line's buffer text
SHALL contain only the editable expression text, with the visible `> `
prompt glyph rendered as non-editable decoration. Toggling MUST happen as
part of the same render call that swaps the prompt line, so the on-screen
state and the `modifiable` flag never disagree.

The buffer-options invariant (`buftype = "nofile"`, `bufhidden = "hide"`,
`swapfile = false`, `filetype = "dapper-console"`) is unchanged;
`modifiable` is the only option that toggles after mount, and it
toggles strictly on prompt-state transitions.

This is distinct from "Transcript-region protection" below: the
transcript region is protected by the `TextChanged` guard while
`modifiable = true`. The `modifiable = false` state here is a
prompt-input gate, not a transcript-protection mechanism.

#### Scenario: Mount with no active session yields non-modifiable buffer
- **WHEN** the view is mounted for the first time with no active session
- **THEN** after the initial render, `nvim_buf_get_option(buf, "modifiable")`
  returns `false`
- **AND** the prompt region visibly presents `> (no active session)`

#### Scenario: Continued flips the buffer to non-modifiable
- **WHEN** the session manager dispatches `continued` for the focused thread
- **AND** the view re-renders
- **THEN** the prompt region visibly presents `> (session running)`
- **AND** `nvim_buf_get_option(buf, "modifiable")` returns `false`

#### Scenario: Stopped flips the buffer back to modifiable
- **WHEN** the session manager dispatches `stopped`
- **AND** the view re-renders
- **THEN** the active prompt region visibly presents `> ` with the prior
  editable expression text (or empty expression text)
- **AND** the prompt line's buffer text contains only the expression text
- **AND** `nvim_buf_get_option(buf, "modifiable")` returns `true`

#### Scenario: Session_terminated flips the buffer to non-modifiable
- **WHEN** the session manager dispatches `session_terminated`
- **AND** the view re-renders
- **THEN** the prompt region visibly presents `> (no active session)`
- **AND** `nvim_buf_get_option(buf, "modifiable")` returns `false`

### Requirement: Transcript-region protection

The view SHALL guard the transcript region (every line above the
prompt line) against user edits via a buffer-local `TextChanged` +
`TextChangedI` autocmd registered in the view's augroup. Any edit
that modifies a line above the prompt line MUST be reverted by
re-rendering the buffer from internal view state on the next scheduler
tick. Edits to the prompt line proceed normally. The view MUST NOT use
`nomodifiable` to enforce this.

#### Scenario: User deleting a transcript line is reverted
- **WHEN** the user runs `dd` on a transcript line above the prompt
- **THEN** on the next scheduler tick the buffer is restored to its
  pre-edit content
- **AND** the prompt line position is unchanged

#### Scenario: User editing the prompt line is allowed
- **WHEN** the user types `1+1` in insert mode at the end of the prompt line
- **THEN** the buffer's prompt line becomes `> 1+1`
- **AND** no revert is triggered

#### Scenario: User opening a new line inside the transcript is reverted
- **WHEN** the user invokes `o` on a transcript line above the prompt
- **THEN** the buffer is restored to its pre-edit content on the next
  scheduler tick

### Requirement: Prompt-prefix protection

The active prompt's `> ` prefix MUST be rendered as prompt decoration,
not editable buffer text. The prompt line buffer text SHALL represent
only user-owned expression input. The TextChanged / TextChangedI guard
MUST continue to protect the transcript region, but active prompt edits
MUST NOT require a repair pass merely to distinguish the prompt glyph
from the submitted expression.

The active prompt decoration MUST remain visually anchored to the left of
the user-owned expression text as expression text is inserted at the start
of the prompt line. The decoration MUST NOT drift to the right of inserted
text.

Backspace at the start of the active prompt expression MUST be a no-op. It
MUST NOT delete or join transcript-region text, and it MUST NOT produce an
error notification. Backspace elsewhere in the active prompt expression
continues to behave as normal text editing.

If an edit path still damages the prompt/transcript boundary, the
TextChanged guard MUST restore the transcript from authoritative state,
restore an empty active prompt expression, and keep the cursor on the
active prompt line.

If legacy or external mutation writes a combined active prompt line that
starts with `> ` into the buffer, `prompt.read` and the submit path MUST
strip that leading glyph before treating the remaining text as the
expression. This compatibility path MUST NOT reintroduce a literal `> `
prefix for normal active prompt rendering.

#### Scenario: Normal-mode insert starts in the expression region
- **WHEN** the console prompt is active, contains no expression text, and
  the user focuses the console from normal mode
- **AND** the user presses `i` and types `test`
- **THEN** the active prompt expression becomes `test`
- **AND** the submitted text read by `prompt.read` is `"test"`, not
  `"t est"` and not `"> t est"`
- **AND** the visible `> ` prompt decoration remains to the left of `test`

#### Scenario: Active prompt buffer text excludes the prompt glyph
- **WHEN** the active prompt is rendered with expression text `a+b`
- **THEN** `nvim_buf_get_lines` for the prompt line returns `a+b`
- **AND** the visible prompt still includes the `> ` prompt decoration

#### Scenario: Backspace at empty active prompt does not cross into transcript
- **WHEN** the console prompt is active and contains no expression text
- **AND** the cursor is at the start of the prompt expression
- **AND** the user presses Backspace
- **THEN** the active prompt expression remains empty
- **AND** the transcript region remains unchanged
- **AND** no error is shown

#### Scenario: Prompt boundary damage restores an empty prompt
- **WHEN** the active prompt line is accidentally joined with the transcript
  line above it
- **THEN** the transcript line is restored from authoritative state
- **AND** the active prompt expression is empty
- **AND** the cursor is on the active prompt line

#### Scenario: Legacy combined prompt text is read compatibly
- **WHEN** external code writes `> a+b` into the active prompt line
- **THEN** the submitted text read by `prompt.read` is `"a+b"`

#### Scenario: User running gg G d on entire buffer is recovered
- **WHEN** the user deletes every line in the buffer
- **THEN** the buffer is restored: every prior entry is re-rendered and
  the active prompt line is restored at the last line with empty
  expression text and visible `> ` prompt decoration

### Requirement: Subscribes to a minimal event set including OUTPUT

The view's `on_session_event` handler SHALL act on exactly five event
kinds: `session_started`, `session_terminated`, `stopped`, `continued`,
and `output` (the canonical names exported by
`lua/nvim-dapper/session/events.lua`). All other event kinds MUST be
ignored. The handler MUST NOT issue a DAP request directly inside the
handler; instead it MUST enqueue work on `vim.schedule`.

#### Scenario: Session_started enables the prompt and shows no-data
- **WHEN** the session manager dispatches `session_started` and the
  view was in the `no-session` empty state
- **THEN** the transcript region renders the convention `no-data` empty-state message
- **AND** the prompt region renders an active `> ` prompt with empty text
- **AND** no DAP request is issued
- **AND** the view bumps the generation counter

#### Scenario: Session_started in-process clears any prior-session entries
- **WHEN** the view has accumulated entries during session A, session A
  has terminated (with `clear_on_terminate = false`, so its entries
  remain visible), and the session manager subsequently dispatches
  `session_started` for session B
- **THEN** the entry vector is cleared and the transcript region renders
  the convention `no-data` empty-state message
- **AND** the in-process history ring buffer is preserved

#### Scenario: Stopped enables the prompt for submission
- **WHEN** the session manager dispatches `stopped`
- **THEN** the prompt region renders as active (submit is enabled)
- **AND** no DAP request is issued in response to the `stopped` itself
- **AND** the generation counter is bumped

#### Scenario: Continued disables the prompt
- **WHEN** the session manager dispatches `continued` for the focused thread
- **THEN** the prompt region renders the disabled placeholder
  `> (session running)` in `DapperVariablesMeta`
- **AND** subsequent invocations of `submit` are no-ops with a
  `vim.notify` at level `WARN`
- **AND** prior entries are unchanged
- **AND** the generation counter is bumped

#### Scenario: Session_terminated disables the prompt
- **WHEN** the session manager dispatches `session_terminated`
- **THEN** the prompt region renders the disabled placeholder
  `> (no active session)` in `DapperVariablesMeta`
- **AND** entry-retention follows the `clear_on_terminate` configuration:
  by default (`false`), entries from the just-ended session remain
  visible; when `true`, every entry is discarded and the transcript
  region renders the `no-session` empty state

#### Scenario: Other event kinds are ignored
- **WHEN** the session manager dispatches `thread_changed`,
  `frame_changed`, `focus_changed`, `adapter_failed`, `attach_failed`,
  or `breakpoint`
- **THEN** the view issues no DAP request
- **AND** the entry vector is unchanged

#### Scenario: Handler does not block the dispatch loop
- **WHEN** `on_session_event` is invoked
- **THEN** the handler returns before any DAP request is issued
- **AND** any DAP request is issued from a subsequent `vim.schedule` callback

### Requirement: Appending OUTPUT events

The view SHALL append a new `output_entry` to its internal entry vector
for every `output` session event whose `category` (DAP category) is
enabled in `show_categories`. If the event's `body.output` contains
embedded newlines, each non-empty sub-line SHALL be appended as a
separate `output_entry` sharing the same `category` and DAP `source`
payload. Entries are appended in event-arrival order and assigned a
monotonically increasing `arrival_seq`. The buffer is re-rendered
(debounced by `debounce_ms`) after each append batch.

#### Scenario: stdout event appended when enabled
- **WHEN** an `output` session event arrives with `category = "stdout"`
  and `show_categories.stdout = true`
- **THEN** the entry vector grows by one `output_entry`
- **AND** the buffer is re-rendered showing the new line above the prompt

#### Scenario: Suppressed category is ignored
- **WHEN** an `output` event arrives with `category = "telemetry"` and
  `show_categories.telemetry = false`
- **THEN** the entry vector does NOT grow

#### Scenario: Multi-line output splits into multiple entries
- **WHEN** an `output` event arrives with `body.output = "line1\nline2\n"`
- **THEN** the entry vector grows by two `output_entry` records
- **AND** each carries the same `category` and `source`

### Requirement: Output entries render with category-pill virtual text

The buffer line for an `output_entry` SHALL contain only the raw output
text. The category prefix (`[out] `, `[err] `, `[con] `, `[tel] `)
SHALL be rendered as a `virt_text` extmark prepended to the line, using
the corresponding highlight group. The view MUST NOT embed the prefix
as literal buffer characters.

#### Scenario: Buffer text contains no prefix characters
- **WHEN** an output entry for `[out] hello` is rendered
- **THEN** `nvim_buf_get_lines` returns a line equal to `"hello"` (no
  `[out]` prefix in the buffer text)

#### Scenario: Category pill appears as virtual text
- **WHEN** a stdout entry is rendered
- **THEN** an extmark with
  `virt_text = {{"[out] ", "DapperOutputStdout"}}` exists at column 0
  of that line

### Requirement: Per-category highlight groups

The view SHALL use four named highlight groups for category-pill
virtual text, defined once (via `vim.api.nvim_set_hl` with
`default = true`) at module setup time so that colorschemes can
override them:

- `DapperOutputStdout`    (falls back to `Normal`)
- `DapperOutputStderr`    (falls back to `DiagnosticError`)
- `DapperOutputConsole`   (falls back to `Comment`)
- `DapperOutputTelemetry` (falls back to `NonText`)

#### Scenario: Highlight groups are defined after setup
- **WHEN** `require("nvim-dapper.views.console").setup({})` is invoked
- **THEN** `vim.fn.hlexists("DapperOutputStdout")` returns 1
- **AND** `vim.fn.hlexists("DapperOutputStderr")` returns 1
- **AND** `vim.fn.hlexists("DapperOutputConsole")` returns 1
- **AND** `vim.fn.hlexists("DapperOutputTelemetry")` returns 1

### Requirement: Submission semantics

The `submit` named action SHALL, when invoked while a session is active
and paused, issue exactly one `evaluate` request with `context = "repl"`,
`expression = <prompt-line expression text trimmed of surrounding
whitespace>`, and `frameId = manager.current_frame()` captured at issue
time. The visible active prompt glyph MUST NOT be included in the
expression because it is prompt decoration, not buffer text.

The action MUST determine its preconditions via the session manager's
pull accessors in the following order: it MUST call
`manager.current_session()`; if the return value is nil, the
no-session no-op-with-notify path fires. Otherwise it MUST call
`manager.is_paused()`; if the return value is false, the running
no-op-with-notify path fires. Only when both accessors indicate an
active and paused session does the issue path fire.

Before issuing, the view MUST perform the following operations in this order:

1. Trim the prompt-line expression text of surrounding whitespace; if
   the result is empty, `submit` is a no-op (no DAP request, no entry
   vector change, no history push).
2. Capture the request's context — current generation,
   `manager.current_frame()`, `manager.current_session()`, and a
   freshly-allocated `entry_id` — into local variables.
3. Enqueue the `evaluate` request (do NOT bump the generation counter here).
4. In a SINGLE `nvim_buf_set_lines` call, append a new `repl_entry` to
   the vector in `loading` state and re-render so the echoed-expression
   line (`> <expr>`) and the per-entry loading placeholder appear above
   the prompt, and the active prompt-line expression text is cleared
   while the visible `> ` prompt decoration remains. The buffer
   mutations MUST be atomic — no intermediate state observable to a
   `TextChanged` handler.
5. Push the submitted expression onto the in-process history ring buffer.
6. Issue the `evaluate` request, carrying the context captured in step 2.

If the session is not active or not paused, `submit` MUST be a no-op
with a `vim.notify` (level `WARN`) explaining why (`"no active session"`
or `"session running"` respectively).

#### Scenario: Submit with paused session issues one evaluate
- **WHEN** the user types `1+1` at the prompt and invokes `submit`
  against a paused session at frame 7
- **THEN** exactly one `evaluate` request is issued with
  `expression = "1+1"`, `context = "repl"`, and `frameId = 7`
- **AND** the entry vector now contains a `repl_entry` whose echoed-line
  is `> 1+1` followed by a per-entry loading placeholder
- **AND** the active prompt line's buffer text is empty and visibly shows
  the `> ` prompt decoration
- **AND** the history ring buffer's most-recent entry is `"1+1"`

#### Scenario: Submit with empty prompt is a no-op
- **WHEN** the user invokes `submit` with the prompt expression text empty
  (or all-whitespace)
- **THEN** no DAP request is issued
- **AND** the entry vector is unchanged
- **AND** the history ring buffer is unchanged

#### Scenario: Submit with no session notifies and is a no-op
- **WHEN** the user invokes `submit` while no session is active
- **THEN** no DAP request is issued
- **AND** the entry vector is unchanged
- **AND** a `vim.notify` at level `WARN` is emitted identifying the
  no-session condition

#### Scenario: Submit while running notifies and is a no-op
- **WHEN** the user invokes `submit` while the focused thread is running
- **THEN** no DAP request is issued
- **AND** the entry vector is unchanged
- **AND** a `vim.notify` at level `WARN` is emitted identifying the
  running condition

### Requirement: Per-entry loading placeholder

The view SHALL render a per-entry loading placeholder while a
submission's `evaluate` is in flight. Replacement of the placeholder by
the final value-row (or error row, or expandable-subtree root) MUST be
atomic for that entry (a single buffer edit replaces the placeholder
lines).

#### Scenario: Loading placeholder is per-entry
- **WHEN** two REPL submissions are pending `evaluate` and the first
  completes before the second
- **THEN** the first entry renders its value
- **AND** the second entry still renders its per-entry loading placeholder
- **AND** no view-wide loading state is visible

#### Scenario: Placeholder-to-value transition is atomic per entry
- **WHEN** a submission's `evaluate` response arrives and the loading
  placeholder is visible for that entry
- **THEN** the entry is updated in a single buffer edit such that no
  intermediate frame shows both the placeholder and the partial value

### Requirement: Failure rendering is in-tree, never silent

The view SHALL render every failed DAP request (`evaluate`,
`variables`) as a visible error row at the corresponding entry's
position, using `DapperVariablesError` with a short error message and
a `retry` affordance. The view MUST NOT silently omit a failing
submission from the transcript.

#### Scenario: Evaluate failure renders an error row for the entry
- **WHEN** an `evaluate` request for a submission fails with an adapter error
- **THEN** the entry renders with the echoed expression visible and
  the value position showing the failure message in `DapperVariablesError`
- **AND** invoking `retry` on the entry re-issues the `evaluate` request
  with the originally-captured `frameId` (NOT the now-current frame)

#### Scenario: Variables failure on expanded entry renders an error child
- **WHEN** an `expand`-driven `variables` request fails
- **THEN** the entry renders expanded with a single error row as its
  only child
- **AND** invoking `retry` on the row re-issues the `variables` request

#### Scenario: Retry after termination is rejected with a notify
- **WHEN** the user invokes `retry` on an error row but the session
  captured at the original submission is no longer active
- **THEN** no DAP request is issued
- **AND** a `vim.notify` at level `WARN` identifies the no-session condition

### Requirement: Stale-response rejection via generation counter

The view SHALL implement the `view-conventions` generation-counter
staleness contract. The counter MUST be incremented whenever a
`session_started`, `session_terminated`, `stopped`, or `continued`
event arrives, AND whenever `clear-console` fires. Individual `submit`
calls MUST NOT bump the generation. The arrival of an `output` event
MUST NOT bump the generation.

Every DAP request the view issues MUST capture the current generation
at issue time AND the per-entry `entry_id`. The response handler MUST
drop the response if ANY of the following hold:

1. the captured generation is strictly less than the current generation;
2. the per-entry `entry_id` is no longer in the entry vector (e.g. evicted);
3. the response arrives on a different focused session than the one
   captured at issue time.

The three conditions are independent: any one of them is sufficient to
drop the response.

#### Scenario: Response after a stopped is ignored
- **WHEN** the view has issued an `evaluate` request, then a new
  `stopped` event arrives bumping the generation
- **AND** the response arrives after the bump
- **THEN** the response is dropped without mutating the entry vector

#### Scenario: Response after clear-console is ignored
- **WHEN** the view has issued an `evaluate` request, then the user
  invokes `clear-console` (which bumps the generation)
- **AND** the response arrives after the clear
- **THEN** the response is dropped without mutating the entry vector

#### Scenario: Output event during in-flight evaluate does NOT drop the response
- **WHEN** the view has issued an `evaluate` request, then several
  `output` events arrive (and are appended to the vector), then the
  `evaluate` response arrives
- **THEN** the response is NOT dropped (no generation bump occurred)
- **AND** the REPL entry transitions from `loading` to its value/error/expandable state

#### Scenario: Response after eviction is ignored
- **WHEN** the view has issued an `evaluate` request, then enough new
  entries (output OR REPL) arrive to evict the issuing entry per
  `max_entries`
- **AND** the response arrives after the eviction
- **THEN** the response is dropped without mutating the entry vector

#### Scenario: Response for a stale session is ignored
- **WHEN** the view issues an `evaluate` against session A, then session
  A terminates and session B starts
- **AND** the session-A response arrives after session B is focused
- **THEN** the response is dropped

### Requirement: Lazy and viewport-aware fetch policy for expandable REPL results

The view SHALL NOT auto-fetch children for an `evaluate` response whose
`variablesReference > 0`. Children of such an entry MUST be fetched
only when the `expand` named action fires for that entry. The
child-fetch shape (one `variables` request per `expand`, request
parameters, paging behaviour for non-indexed vs indexed child lists)
reuses the variables-view "Lazy and viewport-aware fetch policy"
requirement verbatim — this requirement composes the variables-view
contract rather than restating it. Where the variables-view requirement
conditions paging on `indexedVariables > 0`, the console view follows
the same condition.

Submissions and child fetches MUST be processed under the
single-in-flight DAP request queue published by `view-conventions`
(`conventions.fetch_policy`): at most one DAP request from the view is
in flight at a time, and the cap spans both `evaluate` and `variables`
commands. The cap does NOT apply to OUTPUT-event ingestion (events are
not requests).

#### Scenario: variablesReference > 0 response is not auto-expanded
- **WHEN** a submission's `evaluate` response includes
  `variablesReference = 5`
- **THEN** the REPL entry renders as a collapsed expandable node
- **AND** the view issues zero `variables` requests for reference 5

#### Scenario: Expand on a collapsed entry fetches children
- **WHEN** the user invokes `expand` on a collapsed REPL entry whose
  evaluate result had `variablesReference = 5`
- **THEN** the view issues exactly one `variables` request with
  `variablesReference = 5`, `start = 0`, `count = page_size`

#### Scenario: Submissions drain serially
- **WHEN** the user invokes `submit` three times in rapid succession
  with no prior request in flight
- **THEN** the count of in-flight DAP requests is at most 1 at any time
- **AND** subsequent `evaluate` requests are issued only after the
  current one completes (or fails)

### Requirement: Paged fetching for large child lists

The view SHALL reuse the variables-view "Paged fetching for large child
lists" requirement verbatim for any expanded REPL entry whose
`variablesReference` resolves to a child list larger than the configured
`page_size`. The view MUST render a `load-more` row at the tail of a
partially-fetched child list, and the `load-more` named action MUST
issue exactly one `variables` request with the next page's `start` /
`count` parameters.

#### Scenario: Large list renders a load-more row
- **WHEN** an `expand`-driven `variables` request returns fewer rows
  than the response's `totalCount` (e.g. 100 of 1000)
- **THEN** the entry's expanded child list renders the fetched rows
  followed by a single `load-more` row in `DapperVariablesMeta`

#### Scenario: load-more issues the next page
- **WHEN** the user invokes `load-more` on a load-more row for an entry
  with 100 of 1000 fetched
- **THEN** the view issues exactly one `variables` request with
  `start = 100`, `count = page_size`
- **AND** the response is appended to the child list before the
  (possibly re-rendered) load-more row

### Requirement: Entry vector bounding via max_entries

The view SHALL bound the entry vector at `max_entries` (default 500).
When a new entry (output OR REPL) would cause the entry count to exceed
the bound, the oldest entries SHALL be evicted in FIFO order until the
count is at or below the bound, regardless of entry kind. Eviction MUST
drop any per-entry state (loading placeholders, expansion sets,
generation tokens, child pagination) for the evicted entries; in-flight
requests whose entry has been evicted MUST be dropped on response per
"Stale-response rejection".

#### Scenario: Submission past the bound evicts the oldest entry
- **WHEN** `max_entries = 3` and the vector already contains three
  entries, and a fourth entry is appended (REPL or output)
- **THEN** the oldest entry is removed from the buffer
- **AND** the vector now contains three entries: the former second,
  third, and the new fourth

#### Scenario: FIFO eviction is kind-agnostic
- **WHEN** `max_entries = 3` and the vector contains, in order, an
  output entry O1, a REPL entry R1, an output entry O2, and a fourth
  output entry O3 is appended
- **THEN** O1 (the oldest) is evicted
- **AND** the vector now contains R1, O2, O3 in that order

#### Scenario: Evicted REPL entry's in-flight request is dropped on response
- **WHEN** `max_entries = 3` and the oldest entry is a REPL entry with
  an `evaluate` request still in flight when it is evicted by a fourth append
- **AND** the in-flight response arrives after eviction
- **THEN** the response is dropped without mutating the vector

### Requirement: History recall

The view SHALL maintain an in-process ring buffer of the most recent
`history_size` (default 100) submitted REPL expressions. Successful
submission (one that issues an `evaluate`) MUST push the submitted
expression onto the ring; duplicate consecutive submissions are still
pushed (no deduplication). The `recall-previous` named action MUST
replace the prompt-line text with the previous entry; `recall-next`
walks forward. Past the oldest entry, the prompt MUST remain at the
oldest entry (no wraparound). Past the most-recent entry, the prompt
MUST be cleared. Unsubmitted text in the prompt is discarded by
`recall-previous` and not restored by `recall-next`.

The ring buffer is in-process: it is NOT persisted across Neovim
restarts and is not stored on disk. `clear-console` does NOT clear the
ring.

#### Scenario: Recall-previous walks back through history
- **WHEN** the user has submitted `a`, `b`, `c` in that order and
  invokes `recall-previous` once
- **THEN** the prompt line text becomes `c`

#### Scenario: Recall-previous past oldest stays at oldest
- **WHEN** the user has submitted `a`, `b`, `c` and invokes
  `recall-previous` four times
- **THEN** the prompt line text is `a` after the third invocation
- **AND** the fourth invocation leaves the prompt line text at `a`

#### Scenario: Recall-next past newest clears the prompt
- **WHEN** the user has submitted `a`, `b`, `c`, invoked
  `recall-previous` once (prompt now `c`), then invokes `recall-next`
- **THEN** the prompt line text is empty

#### Scenario: History is not persisted
- **WHEN** the view has accumulated history entries and the Neovim
  process exits and re-launches
- **THEN** the view's ring buffer at the next mount is empty
- **AND** no on-disk file under `stdpath('data')/nvim-dapper/` was
  written by the view

### Requirement: Type-aware value rendering uses the variables-view groups

The view SHALL render each REPL entry's value (and each child variable's
value within an expanded subtree) using the variables-view type-aware
highlight family:

- `DapperVariablesString`, `DapperVariablesNumber`,
  `DapperVariablesBoolean`, `DapperVariablesFunction`,
  `DapperVariablesNullish`, `DapperVariablesObject`,
  `DapperVariablesError`, `DapperVariablesName`,
  `DapperVariablesMeta`.

The view MUST NOT define new `DapperConsole*` or `DapperRepl*` groups
or any parallel type-aware family. The echoed-expression line
(`> <expr>`) SHALL render under `DapperVariablesName`; the `> ` glyph
itself and any disabled-prompt placeholder text SHALL render under
`DapperVariablesMeta`.

#### Scenario: Typed value uses the variables-view group
- **WHEN** a submission's `evaluate` response has `type = "string"` and
  `result = "hello"`
- **THEN** the value span renders with `DapperVariablesString`

#### Scenario: Echoed-expression line uses the variables-view name group
- **WHEN** the user submits `foo.bar`
- **THEN** the echoed `> foo.bar` line renders with the `> ` glyph in
  `DapperVariablesMeta` and the expression text in `DapperVariablesName`

#### Scenario: No DapperConsole or DapperRepl groups are defined
- **WHEN** static lint runs against `lua/nvim-dapper/views/console/`
- **THEN** no file defines or `hi default link`-s a group whose name
  begins with `DapperConsole` or `DapperRepl`

### Requirement: Named-action surface

The view module SHALL expose `view.action(name, handler)` and
`view.dispatch(name, ctx)`. The following actions MUST be registered by
the view at module setup:

- `expand` — expand the expandable row at the cursor.
- `collapse` — collapse the row at the cursor.
- `expand-all-children` — expand the row at the cursor and all its
  already-fetched children.
- `collapse-all-children` — collapse the row and its descendants.
- `jump-to-source` — open the source location for the row at the
  cursor per "Jump-to-source semantics".
- `retry` — re-issue the failed request associated with the row at the
  cursor (re-uses the originally captured `frameId` for evaluate
  retries; re-uses the same `variablesReference` for variables retries).
- `load-more` — issue the next page for the load-more row at the cursor.
- `submit` — submit the prompt-line text per "Submission semantics".
  No-op if the prompt line text is empty, if no session is active, or
  if the focused thread is running.
- `recall-previous` — replace the prompt-line text with the previous
  history entry.
- `recall-next` — replace the prompt-line text with the next history entry.
- `clear-console` — discard every entry in the vector (output and
  REPL alike) and re-render the empty-state message above the prompt
  line. The history ring buffer is NOT cleared. The prompt-line text
  is NOT cleared. The generation counter is bumped.

The view MUST NOT install any keymaps for these actions (`debugger-keybinds`
owns wiring). Invoking `view.dispatch(name)` for an unregistered name
MUST raise a clear error naming the missing action. The three
side-effecting prompt actions (`submit`, `recall-previous`,
`recall-next`) and `clear-console` are human tools per `project.md`
§3.2; they MUST NOT show a confirmation prompt.

#### Scenario: Module setup registers the eleven actions
- **WHEN** the view module is loaded and `setup({})` is invoked
- **THEN** `view.list_actions()` returns a table containing exactly the
  names `"expand"`, `"collapse"`, `"expand-all-children"`,
  `"collapse-all-children"`, `"jump-to-source"`, `"retry"`,
  `"load-more"`, `"submit"`, `"recall-previous"`, `"recall-next"`,
  `"clear-console"`

#### Scenario: View installs no keymaps
- **WHEN** the view is mounted and `on_focus` returns
- **THEN** the view's buffer has no buffer-local keymaps installed by
  the view module

#### Scenario: Dispatch on unknown action raises
- **WHEN** `view.dispatch("nope", ctx)` is invoked
- **THEN** the call raises an error identifying the unknown action

#### Scenario: clear-console clears entries but not history
- **WHEN** the user has submitted `a`, `b`, `c` and invokes `clear-console`
- **THEN** the entry vector is empty
- **AND** the transcript region renders the appropriate empty-state message
- **AND** invoking `recall-previous` immediately afterwards replaces the
  prompt-line text with `c` (history is preserved)
- **AND** the generation counter has been bumped

#### Scenario: clear-console also clears output entries
- **WHEN** the vector contains both REPL and output entries, and the
  user invokes `clear-console`
- **THEN** every entry — REPL and output alike — is removed from the vector

### Requirement: Jump-to-source semantics per row kind

The view SHALL implement `jump-to-source` as follows:

- For a **child variable row** inside an expanded REPL entry's subtree:
  re-use the jump-to-source contract defined by `view-conventions`
  (stored-candidate window → first-non-panel-window →
  new-horizontal-split fallback order).
- For an **output entry row** whose underlying OUTPUT event carries a
  DAP `source` payload with a known path: open that source per the
  same `view-conventions` fallback order.
- For an **output entry row with no source payload**: `vim.notify` at
  level `INFO` identifying the no-source condition.
- For a **REPL entry-root row** (echoed-expression line or its value
  position): `vim.notify` at level `INFO` identifying the no-source
  condition.
- For the **prompt line**: `vim.notify` at level `INFO` identifying the
  no-source condition.

#### Scenario: Jump-to-source on a child variable row jumps
- **WHEN** the user invokes `jump-to-source` on a child variable row
  inside an expanded REPL entry whose underlying variable has a known
  source location
- **THEN** the jump-to-source contract from view-conventions is honoured

#### Scenario: Jump-to-source on an output row with source jumps
- **WHEN** the user invokes `jump-to-source` on an output entry row
  whose OUTPUT event carried a `source` payload
- **THEN** the source file is opened per the view-conventions fallback order

#### Scenario: Jump-to-source on an output row with no source notifies
- **WHEN** the user invokes `jump-to-source` on an output entry row
  whose OUTPUT event carried no `source` payload
- **THEN** the view emits a `vim.notify` at level `INFO`
- **AND** no window focus change occurs

#### Scenario: Jump-to-source on the prompt notifies
- **WHEN** the user invokes `jump-to-source` while the cursor is on
  the prompt line
- **THEN** the view emits a `vim.notify` at level `INFO`
- **AND** no window focus change occurs

### Requirement: Configuration shape and validation

The view's `setup(opts)` SHALL accept exactly the following options,
defaulting and validating each:

- `max_entries` (integer >= 1, default 500): the entry-vector bound per
  "Entry vector bounding via max_entries".
- `clear_on_terminate` (boolean, default false): if true, every entry
  is cleared on `session_terminated`; if false (the default), entries
  from the just-ended session remain visible.
- `debounce_ms` (integer >= 0, default 16): the trailing-edge redraw
  debounce.
- `show_categories` (table, default
  `{ stdout=true, stderr=true, console=true, telemetry=false }`):
  per-category OUTPUT-event ingestion gating. All values MUST be booleans.
- `page_size` (integer >= 1, default 100): the child-list page size for
  `expand` and `load-more`.
- `history_size` (integer >= 1, default 100): the history-ring-buffer
  entry count per "History recall".

Unknown option keys MUST raise. Invalid values (wrong type,
out-of-range integers, non-boolean values inside `show_categories`,
etc.) MUST raise with a message naming the offending key. The keys
`max_lines` and `max_transcript_entries` MUST be treated as unknown
keys (and therefore raise) — this is the deliberate rename from the
retired `output-view` / `repl-view` configs.

#### Scenario: Default options apply when setup is called with empty table
- **WHEN** `setup({})` is invoked
- **THEN** `max_entries = 500`, `clear_on_terminate = false`,
  `debounce_ms = 16`,
  `show_categories = { stdout=true, stderr=true, console=true, telemetry=false }`,
  `page_size = 100`, `history_size = 100`

#### Scenario: Unknown option raises
- **WHEN** `setup({ foo = 1 })` is invoked
- **THEN** the call raises an error identifying `foo` as an unknown option

#### Scenario: Legacy option names raise
- **WHEN** `setup({ max_lines = 1000 })` or
  `setup({ max_transcript_entries = 200 })` is invoked
- **THEN** the call raises an error identifying the legacy key and
  naming `max_entries` as the replacement

#### Scenario: Invalid max_entries raises
- **WHEN** `setup({ max_entries = 0 })` is invoked
- **THEN** the call raises an error identifying `max_entries` and the
  constraint (>= 1)

#### Scenario: clear_on_terminate true clears every entry on termination
- **WHEN** the view is set up with `clear_on_terminate = true`, has a
  mix of REPL and output entries from a live session, and the session
  manager dispatches `session_terminated`
- **THEN** every entry — REPL and output alike — is discarded
- **AND** the transcript region renders the `no-session` empty-state message

### Requirement: Test reset hook

The view module SHALL expose a private `_reset()` test hook that
restores the module's internal state to its post-load, pre-`setup`
form. `_reset` MUST, in this order: clear pending fetch state and the
generation counter; unsubscribe from the session manager if subscribed;
release the extmark namespace handle back to the pool; clear all
internal tables (the entry vector, history ring buffer, expansion
sets, per-entry generation tokens, config, source-window candidate).
`_reset` MUST NOT delete any on-disk file (the console view writes no
on-disk files in v1; the hook documents this invariant by asserting no
`stdpath('data')/nvim-dapper/console*` file exists before *or* after
the call).

`console_view._reset()` MUST NOT attempt to deregister the view from
the panel. The canonical reset cycle is
`panel._reset(); console_view._reset(); panel.setup({}); console_view.setup({})`.

#### Scenario: _reset clears subscription and state
- **WHEN** the view has been set up, mounted, submitted at least once,
  ingested at least one output event, and `_reset()` is invoked
- **THEN** the session manager holds no subscription under `"console-view"`
- **AND** the view's internal state is empty (entry vector size 0,
  history ring empty)
- **AND** no on-disk file is read or written by `_reset`

#### Scenario: setup after view-only reset raises duplicate-id
- **WHEN** the view is set up, then `console_view._reset()` is invoked
  (without `panel._reset()`), then `console_view.setup({})` is invoked
- **THEN** the second `setup` raises the panel's standard duplicate-id
  error identifying `"console"`

#### Scenario: Canonical reset cycle is clean
- **WHEN** `panel._reset()` then `console_view._reset()` then
  `panel.setup({})` then `console_view.setup({})` are invoked in that order
- **THEN** no error is raised
- **AND** `panel.list_views()` contains `"console"` exactly once
- **AND** the session manager holds exactly one subscription under
  `"console-view"` after the next mount

### Requirement: CI enforcement of view ownership

A CI lint MUST reject the following from any file under
`lua/nvim-dapper/views/console/`:

- calls to `vim.api.nvim_open_win`, `vim.api.nvim_create_buf`,
  `vim.api.nvim_win_set_buf`, `:split`, or `:vsplit`;
- calls to `vim.api.nvim_create_namespace`;
- imports of `dap.listeners` or any access to `require("dap").session`
  other than the exact call shape
  `require("dap").session():request(command, args, callback)`;
- local definitions of fields named `tree`, `actions`, `empty_states`,
  `loading`, `jump_to_source`, or `retry` shaped to shadow the
  view-conventions surface;
- highlight-group definitions or `hi default link` calls whose group
  name begins with `DapperConsole` or `DapperRepl`;
- any call to `vim.fn.readfile`, `vim.fn.writefile`, `vim.fn.delete`,
  `io.open`, `io.read`, `io.write`, `vim.fn.system`, `vim.uv.fs_open`,
  `vim.uv.fs_write`, `vim.uv.fs_unlink`, or `vim.uv.fs_rename`. The
  console view persists no state to disk in v1; the ban is
  unconditional.

The lint MUST also reject the presence of `vim.keymap.set`,
`vim.api.nvim_buf_set_keymap`, `vim.api.nvim_set_keymap`, or `:map`-family
commands inside `lua/nvim-dapper/views/console/` (keybinds are owned
by `debugger-keybinds`).

#### Scenario: View calling vim.api.nvim_create_namespace fails CI
- **WHEN** a file under `lua/nvim-dapper/views/console/` calls
  `vim.api.nvim_create_namespace("console-view")`
- **THEN** the lint step fails identifying the file and the disallowed call

#### Scenario: View installing a keymap fails CI
- **WHEN** a file under `lua/nvim-dapper/views/console/` calls
  `vim.keymap.set("n", "<CR>", ...)`
- **THEN** the lint step fails identifying the file and the disallowed call

#### Scenario: View defining a parallel highlight group fails CI
- **WHEN** a file under `lua/nvim-dapper/views/console/` defines
  `DapperConsoleValue` or `DapperReplValue` or any group starting with
  `DapperConsole` / `DapperRepl`
- **THEN** the lint step fails identifying the file and the disallowed group

#### Scenario: View calling vim.fn.writefile fails CI
- **WHEN** a file under `lua/nvim-dapper/views/console/` calls
  `vim.fn.writefile(...)`
- **THEN** the lint step fails identifying the file and the disallowed call

