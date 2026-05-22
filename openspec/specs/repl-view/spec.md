# repl-view Specification

## Purpose
TBD - created by archiving change add-repl-view. Update Purpose after archive.

## Requirements

### Requirement: Registration with the main panel

The REPL view SHALL register itself with the main panel via
`panel.register_view` with `id = "repl"`, `name = "REPL"`,
and a `render` function. It MUST also supply `on_mount`,
`on_unmount`, `on_focus`, `on_blur`, and `on_session_event`
lifecycle callbacks. Registration MUST happen at view-module
setup time, before the user opens the panel, but MUST NOT
trigger any DAP request, buffer creation, or namespace
allocation until the panel first mounts the view.

#### Scenario: View module setup registers exactly one view
- **WHEN** `require("nvim-dapper.views.repl").setup({})` is
  invoked once
- **THEN** `panel.list_views()` contains `"repl"` exactly
  once

#### Scenario: View id is reserved
- **WHEN** a third-party module attempts
  `panel.register_view({ id = "repl", ... })` after this
  view's setup
- **THEN** `register_view` raises the standard duplicate-id
  error
- **AND** the REPL view's registration is unchanged

#### Scenario: Module setup performs no DAP or buffer work
- **WHEN** `require("nvim-dapper.views.repl").setup({})` is
  invoked
- **THEN** no DAP request is issued
- **AND** no buffer is created
- **AND** the extmark pool has not yet been asked for a
  namespace

### Requirement: Subscriber id reservation

The REPL view SHALL hold the session-manager subscriber id
`"repl-view"` for its exclusive use. The view MUST subscribe
at its first `on_mount` (not at module setup) and MUST
unsubscribe at `on_unmount`. Re-mount after `on_unmount` MUST
re-subscribe.

#### Scenario: First mount subscribes
- **WHEN** the view is mounted for the first time
- **THEN** the session manager holds exactly one subscription
  under `subscriber_id = "repl-view"`

#### Scenario: Unmount unsubscribes
- **WHEN** the view's `on_unmount` is invoked
- **THEN** the session manager holds zero subscriptions under
  `subscriber_id = "repl-view"`

### Requirement: Single namespace from the extmark pool

The view SHALL request exactly one extmark namespace from the
central pool with concern name `"repl-view"` at first mount,
and SHALL use that single namespace for every extmark it
emits (indent guides, expand/collapse markers, type-coloured
value spans, error pills, paging affordances, the `> ` prompt
glyph, and the disabled-prompt placeholder). The view MUST
NOT call `vim.api.nvim_create_namespace` directly.

#### Scenario: First mount requests one namespace
- **WHEN** the view is mounted for the first time
- **THEN** `extmark_pool.concern("repl-view")` has been
  called exactly once

#### Scenario: Module audit shows no direct namespace creation
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/repl/`
- **THEN** no file in that directory calls
  `vim.api.nvim_create_namespace`

### Requirement: Reuses view-conventions module

The view SHALL obtain
tree/expand/empty-state/loading/jump-to-source/retry constants
by requiring `nvim-dapper.views.conventions` and SHALL NOT
redefine any of the fields published by that module. The view
SHALL reuse the variables-view-published highlight groups —
including the full type-aware family
(`DapperVariables{String,Number,Boolean,Function,Nullish,
Object,Error,Name,Meta}`) — and SHALL NOT introduce a
parallel `DapperRepl*` family.

#### Scenario: View source requires the conventions module
- **WHEN** static import audit runs against
  `lua/nvim-dapper/views/repl/`
- **THEN** at least one file requires
  `"nvim-dapper.views.conventions"`

#### Scenario: View does not redefine convention fields
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/repl/`
- **THEN** no file in that directory contains a local
  definition of `tree`, `actions`, `empty_states`, `loading`,
  `jump_to_source`, or `retry` shaped to shadow the
  conventions module's tables
- **AND** no file in that directory introduces a highlight
  group whose name begins with `DapperRepl`

### Requirement: Session state is read via accessors, not event payload

The view SHALL obtain all live session state — focused session
id, focused thread id, focused frame id, active/paused status —
exclusively through the session manager's pull accessors. The
view MUST NOT read the `data` field of any
`dapper.SessionEvent` it receives.

#### Scenario: Stopped handler reads focused frame via accessor
- **WHEN** the view receives a `stopped` event from the
  panel's re-dispatch
- **THEN** the handler reads the focused frame id via
  `session.current_frame()`
- **AND** the handler does not read `event.data`

#### Scenario: View source files pass the event-data CI lint
- **WHEN** the session-manager isolation lint runs against
  `lua/nvim-dapper/views/repl/`
- **THEN** no file reads the `data` field of a session event

### Requirement: Two-region buffer layout

The view's scratch buffer SHALL be laid out as exactly two
contiguous regions in this order:

1. The **transcript region**: an append-only sequence of
   transcript *entries*. An entry is one of: an
   echoed-expression line (`> <expr>`), a value line (the
   result of an evaluate, rendered with type-aware
   highlights), a loading placeholder, an error row, or — if
   the value's `variablesReference > 0` — a collapsible
   variables-view-style subtree. The first transcript entry
   starts at line 1.
2. The **prompt region**: exactly one line at the last line
   of the buffer of the form `> ` followed by the
   user-editable text (empty after each successful submit).
   The cursor is positioned at the end of the prompt line
   on `on_focus`.

When the transcript is empty (no entries yet emitted in the
current Neovim process), the transcript region renders the
convention `no-session` empty-state message (when no session
is active) OR the convention `no-data` empty-state message
(when a session is active but no expressions have been
submitted yet). The prompt region is always present, even
when an empty state is rendered above it.

The buffer is a scratch buffer with the following options set
at first mount (and re-asserted on every re-mount):

- `buftype = "nofile"` (no file-backed semantics, no
  `fixendofline` interaction with the prompt's last-line
  detection — see design's prompt-position risk);
- `bufhidden = "hide"` (closing the view's window keeps the
  buffer in memory so re-mount can reattach without losing
  the transcript and history);
- `swapfile = false` (no swap-file artefacts; the view writes
  no on-disk state);
- `modifiable = true` (the prompt line must be user-editable);
- `filetype = "dapper-repl"` (reserves the view's filetype
  per the "Coordination" reservations in the proposal).

The read-only invariant on the transcript region is enforced
by the "Transcript-region protection" requirement via the
editable-region `TextChanged` guard pattern published by
`view-conventions`.

The buffer is rendered in exactly one window — the panel's
single window per the main-panel "one window per view"
contract. The view does NOT support being displayed
simultaneously in multiple windows; behaviour when a user
manually `:buffer dapper-repl`s the view's buffer into another
window is unsupported in v1 (the `TextChanged` guard still
fires buffer-wide, so the read-only invariant is preserved,
but prompt-cursor positioning in the secondary window is
undefined).

#### Scenario: Initial mount shows prompt-only layout with no-session message
- **WHEN** the view is mounted for the first time with no
  active session
- **THEN** the buffer's first line renders the convention
  `no-session` empty-state message
- **AND** the buffer's last line is `> ` (the prompt region)
- **AND** no transcript entries are present

#### Scenario: After two submissions transcript has both entries above the prompt
- **WHEN** the user has submitted `1+1` and `2+2` against a
  paused session and both have returned with scalar results
- **THEN** the buffer contains transcript entries for both
  submissions in order, followed by the prompt line at the
  last line
- **AND** the prompt line text is empty (`> `)

#### Scenario: Buffer options are set at first mount
- **WHEN** the view's scratch buffer is created at first
  mount
- **THEN** `nvim_buf_get_option(buf, "modifiable")` returns
  `true`
- **AND** `nvim_buf_get_option(buf, "buftype")` returns
  `"nofile"`
- **AND** `nvim_buf_get_option(buf, "bufhidden")` returns
  `"hide"`
- **AND** `nvim_buf_get_option(buf, "swapfile")` returns
  `false`
- **AND** `nvim_buf_get_option(buf, "filetype")` returns
  `"dapper-repl"`

### Requirement: Transcript-region protection

The view SHALL guard the transcript region (every line above
the prompt line) against user edits via a buffer-local
`TextChanged` + `TextChangedI` autocmd registered in the
view's augroup. Any edit (insert, delete, or replace) that
modifies a line above the prompt line MUST be reverted by
re-rendering the buffer from internal view state on the next
scheduler tick. Edits to the prompt line (the last line)
proceed normally. The view MUST NOT use `nomodifiable` to
enforce this — the prompt must remain editable.

#### Scenario: User deleting a transcript line is reverted
- **WHEN** the user runs `dd` on a transcript line above the
  prompt
- **THEN** on the next scheduler tick the buffer is restored
  to its pre-edit content
- **AND** the prompt line position is unchanged

#### Scenario: User editing the prompt line is allowed
- **WHEN** the user types `1+1` in insert mode at the end of
  the prompt line
- **THEN** the buffer's prompt line becomes `> 1+1`
- **AND** no revert is triggered

### Requirement: Prompt-prefix protection

The `TextChanged` / `TextChangedI` guard MUST also protect the
`> ` prefix on the prompt line (the last buffer line). If the
user deletes into or through the prefix (e.g. backspace before
any input removes the trailing space, leaving `>` followed by
typed text), the guard MUST restore the `> ` prefix on the next
scheduler tick, preserving whatever text the user typed after
the (partial) prefix. Any leading `>` or space characters at
the front of the damaged line are stripped before the prefix is
re-prepended so that the recovered text is clean.

The cursor MUST be repositioned to the end of the restored line
for every window that displays the buffer.

#### Scenario: Backspace before any input cannot delete the prompt glyph
- **WHEN** the user presses backspace at the start of the
  editable portion of the prompt (e.g. the cursor is at column
  2, immediately after `>`), removing the trailing space
- **AND** then types `a+b`
- **THEN** on the next scheduler tick the prompt line is
  restored to `> a+b`
- **AND** the submitted text read by `prompt.read` is `"a+b"`,
  not `">a+b"`

#### Scenario: Deleting the entire prefix is recovered
- **WHEN** the user deletes the entire `> ` prefix from the
  prompt line (leaving only whatever was typed after it, or an
  empty line)
- **THEN** on the next scheduler tick the prompt line is
  restored with `> ` prepended and the cursor placed at the end

#### Scenario: User opening a new line inside the transcript is reverted
- **WHEN** the user invokes `o` on a transcript line above
  the prompt
- **THEN** the buffer is restored to its pre-edit content on
  the next scheduler tick

#### Scenario: User running gg G d on entire buffer is reverted
- **WHEN** the user deletes every line in the buffer
  (including the prompt)
- **THEN** the buffer is restored: every prior transcript
  entry is re-rendered and the prompt line is restored at the
  last line with empty text

### Requirement: Subscribes to a minimal event set

The view's `on_session_event` handler SHALL act on exactly
four event kinds: `session_started`, `session_terminated`,
`stopped`, and `continued` (the canonical names exported by
`lua/nvim-dapper/session/events.lua`). All other event kinds
MUST be ignored. The handler MUST NOT issue a DAP request
directly inside the handler; instead it MUST enqueue work on
`vim.schedule`.

The REPL view explicitly does NOT subscribe to
`frame_changed`: a transcript entry's frame is frozen at
submit time, and the prompt's next submission resolves to
`current_frame()` at the moment of `submit`, so frame changes
between submissions are picked up implicitly.

The REPL view explicitly does NOT subscribe to
`focus_changed` in v1. v1 assumes the user interacts with a
single focused session at a time; the prompt's enabled /
disabled state is determined by the focused session's pause
state at submit time (via the accessor checks in "Submission
semantics"), and any divergence between the rendered prompt
state and the focused-session state caused by a focus switch
without an intervening `stopped`/`continued` is acceptable in
v1 — submit-time accessor checks still guard correctness. A
follow-up proposal MAY subscribe to `focus_changed` to keep
the prompt-state rendering accurate across focus switches;
that expansion is out of scope for v1.

#### Scenario: Session_started enables the prompt
- **WHEN** the session manager dispatches `session_started`
  and the view was in the `no-session` empty state
- **THEN** the transcript region renders the convention `no-data`
  empty-state message (no transcript entries are present; this
  is the active-session-with-zero-submissions state per the
  "Two-region buffer layout" requirement)
- **AND** the prompt region renders an active `> ` prompt
  with empty text in `DapperVariablesName`-styled input area
- **AND** no DAP request is issued
- **AND** the view bumps the generation counter (in-flight
  responses from any prior in-process session are dropped by
  the staleness check)

#### Scenario: Session_started in-process clears any prior-session transcript
- **WHEN** the view has accumulated transcript entries during
  session A in the current Neovim process, session A has
  terminated (and `clear_on_terminate = false`, so its entries
  remain visible), and the session manager subsequently
  dispatches `session_started` for session B
- **THEN** the transcript region is cleared and renders the
  convention `no-data` empty-state message
- **AND** the in-process history ring buffer is preserved
  (history is per-process, not per-session, per design D8)

#### Scenario: Stopped enables the prompt for submission
- **WHEN** the session manager dispatches `stopped`
- **THEN** the prompt region renders as active (submit is
  enabled)
- **AND** no DAP request is issued in response to the
  `stopped` itself (the REPL does not re-evaluate prior
  entries)

#### Scenario: Continued disables the prompt
- **WHEN** the session manager dispatches `continued` for
  the focused thread
- **THEN** the prompt region renders the disabled placeholder
  `> (session running)` in `DapperVariablesMeta`
- **AND** subsequent invocations of `submit` are no-ops with
  a `vim.notify` at level `WARN`
- **AND** prior transcript entries are unchanged

#### Scenario: Session_terminated disables the prompt and clears focused frame
- **WHEN** the session manager dispatches `session_terminated`
- **THEN** the prompt region renders the disabled placeholder
  `> (no active session)` in `DapperVariablesMeta`
- **AND** the transcript-retention behaviour follows the
  `clear_on_terminate` configuration option per the "Configuration
  shape and validation" requirement: by default (`false`),
  transcript entries from the just-ended session remain visible;
  when set to `true`, every transcript entry is discarded and the
  transcript region renders the `no-session` empty state

#### Scenario: Other event kinds are ignored
- **WHEN** the session manager dispatches `output`,
  `thread_changed`, `frame_changed`, `focus_changed`,
  `adapter_failed`, `attach_failed`, or `breakpoint`
- **THEN** the view issues no DAP request
- **AND** the rendered buffer is unchanged

#### Scenario: Handler does not block the dispatch loop
- **WHEN** `on_session_event` is invoked
- **THEN** the handler returns before any DAP request is
  issued
- **AND** any DAP request is issued from a subsequent
  `vim.schedule` callback

### Requirement: Submission semantics

The `submit` named action SHALL, when invoked while a session
is active and paused, issue exactly one `evaluate` request
with `context = "repl"` (the DAP-reserved value that lets the
adapter relax side-effect checks against the REPL surface;
distinct from variables-view / watches-view `context =
"variables"` / `"watch"`), `expression = <prompt-line text
trimmed of leading `> ` glyph and trailing whitespace>`, and
`frameId = manager.current_frame()` captured at issue time.

The action MUST determine its preconditions via the session
manager's pull accessors in the following order: it MUST call
`manager.current_session()`; if the return value is nil, the
no-session no-op-with-notify path fires. Otherwise it MUST
call `manager.is_paused()`; if the return value is false, the
running no-op-with-notify path fires. Only when both accessors
indicate an active and paused session does the issue path
fire.

Before issuing, the view MUST perform the following operations
in this order:

1. Trim the prompt-line text of its leading `> ` glyph and
   surrounding whitespace; if the result is empty, `submit`
   is a no-op (no DAP request, no transcript change, no
   history push).
2. Capture the request's context — current generation,
   `manager.current_frame()`, `manager.current_session()`,
   and a freshly-allocated per-entry id — into local
   variables.
3. Enqueue the `evaluate` request (do NOT bump the generation
   counter here). The generation is only bumped by session
   events (`session_started`, `session_terminated`, `stopped`,
   `continued`) and `clear-transcript`. Bumping on submit
   would drop pending tasks from rapid successive submissions.
4. In a SINGLE `nvim_buf_set_lines` call, append the echoed
   expression line (`> <expr>`, styled in
   `DapperVariablesName` for the expression and
   `DapperVariablesMeta` for the `> ` glyph) and the per-row
   loading placeholder beneath it (styled per the convention
   `loading` table), and clear the prompt-line text (the
   `> ` glyph remains, the user's text is consumed). The
   three buffer mutations are atomic — no intermediate
   single-mutation state is observable to a `TextChanged`
   handler.
5. Push the submitted expression onto the in-process history
   ringbuffer (per the "History recall" requirement).
6. Issue the `evaluate` request, carrying the context
   captured in step 2.

If the session is not active or not paused (as determined by
the accessor checks above), `submit` MUST be a no-op with a
`vim.notify` (level `WARN`) explaining why (`"no active
session"` or `"session running"` respectively).

#### Scenario: Submit with paused session issues one evaluate
- **WHEN** the user types `1+1` at the prompt and invokes
  `submit` against a paused session at frame 7
- **THEN** exactly one `evaluate` request is issued with
  `expression = "1+1"`, `context = "repl"`, and
  `frameId = 7`
- **AND** the transcript now contains `> 1+1` followed by a
  per-row loading placeholder
- **AND** the prompt line is `> ` (text cleared)
- **AND** the history ringbuffer's most-recent entry is
  `"1+1"`

#### Scenario: Submit with empty prompt is a no-op
- **WHEN** the user invokes `submit` with the prompt text
  empty (or all-whitespace)
- **THEN** no DAP request is issued
- **AND** the transcript is unchanged
- **AND** the history ringbuffer is unchanged

#### Scenario: Submit with no session notifies and is a no-op
- **WHEN** the user invokes `submit` while no session is
  active
- **THEN** no DAP request is issued
- **AND** the transcript is unchanged
- **AND** a `vim.notify` is emitted at level `WARN` with a
  message identifying the no-session condition
- **AND** the history ringbuffer is unchanged

#### Scenario: Submit while running notifies and is a no-op
- **WHEN** the user invokes `submit` while the focused
  thread is running
- **THEN** no DAP request is issued
- **AND** the transcript is unchanged
- **AND** a `vim.notify` is emitted at level `WARN` with a
  message identifying the running condition

### Requirement: Per-entry loading placeholder

The view SHALL render a per-entry loading placeholder (rather
than a single view-wide placeholder) while a submission's
`evaluate` is in flight. Replacement of the placeholder by
the final value-row (or error row, or expandable-subtree
root) MUST be atomic for that entry (a single buffer edit
replaces the placeholder lines).

#### Scenario: Loading placeholder is per-entry
- **WHEN** two submissions are pending `evaluate` and the
  first completes before the second
- **THEN** the first entry renders its value
- **AND** the second entry still renders its per-entry
  loading placeholder
- **AND** no view-wide loading state is visible

#### Scenario: Placeholder-to-value transition is atomic per entry
- **WHEN** a submission's `evaluate` response arrives and
  the loading placeholder is visible for that entry
- **THEN** the entry is updated in a single buffer edit such
  that no intermediate frame shows both the placeholder and
  partial value

### Requirement: Failure rendering is in-tree, never silent

The view SHALL render every failed DAP request (`evaluate`,
`variables`) as a visible error row at the corresponding
transcript position, using `DapperVariablesError` with a
short error message and a `retry` affordance. The view MUST
NOT silently omit a failing submission from the transcript.

#### Scenario: Evaluate failure renders an error row for the entry
- **WHEN** an `evaluate` request for a submission fails with
  an adapter error
- **THEN** the transcript entry renders with the echoed
  expression visible and the value position showing the
  failure message in `DapperVariablesError`
- **AND** invoking `retry` on the entry re-issues the
  `evaluate` request with the *originally captured* frame id
  (NOT the now-current frame; retries are faithful to the
  submission's original context)

#### Scenario: Variables failure on expanded entry renders an error child
- **WHEN** an `expand`-driven `variables` request fails
- **THEN** the entry renders expanded with a single error
  row as its only child
- **AND** invoking `retry` on the row re-issues the
  `variables` request

#### Scenario: Retry after termination is rejected with a notify
- **WHEN** the user invokes `retry` on an error row but the
  session captured at the original submission is no longer
  active
- **THEN** no DAP request is issued
- **AND** a `vim.notify` at level `WARN` identifies the
  no-session condition

### Requirement: Stale-response rejection via generation counter

The view SHALL implement the conventions module's
**generation-counter staleness contract** (per `view-conventions`
"Stale-response rejection via generation counter"). The view's
per-view bump-event taxonomy is: the counter MUST be incremented
whenever a `session_started`, `session_terminated`, `stopped`, or
`continued` event arrives, AND whenever `clear-transcript` fires.
Individual `submit` calls MUST NOT bump the generation — doing so
would silently drop queued responses from rapid successive
submissions (each submit would invalidate the previous one's
in-flight request).

Every DAP request the view issues MUST capture the current
generation at issue time AND a per-entry identity token. Its
response handler MUST drop the response if ANY of the following
hold:

1. the captured generation is strictly less than the current
   generation (the conventions-contract floor — fires on
   `session_started`, `session_terminated`, `stopped`, `continued`,
   or `clear-transcript`);
2. the per-entry token is no longer in the transcript (e.g. the
   entry was evicted by transcript bounding);
3. the response arrives on a *different focused session* than the
   one captured at issue time.

The three conditions are independent: any one of them is
sufficient to drop the response.

#### Scenario: Response after a stopped is ignored
- **WHEN** the view has issued an `evaluate` request, then a new
  `stopped` event arrives bumping the generation
- **AND** the response arrives after the bump
- **THEN** the response is dropped without mutating the
  transcript

#### Scenario: Response after a continued is ignored
- **WHEN** the view has issued an `evaluate` request, then a
  `continued` event arrives bumping the generation
- **AND** the response arrives after the bump
- **THEN** the response is dropped without mutating the
  transcript

#### Scenario: Response after clear-transcript is ignored
- **WHEN** the view has issued an `evaluate` request, then the
  user invokes `clear-transcript` (which bumps the generation)
- **AND** the response arrives after the clear
- **THEN** the response is dropped without mutating the
  transcript

#### Scenario: Response after eviction is ignored
- **WHEN** the view has issued an `evaluate` request, then enough
  new submissions arrive to evict the issuing entry per
  `max_transcript_entries`
- **AND** the response arrives after the eviction
- **THEN** the response is dropped without mutating the
  transcript (the per-entry-token condition fires)

#### Scenario: Response for a stale session is ignored
- **WHEN** the view issues an `evaluate` against session A, then
  session A terminates and session B starts
- **AND** the session-A response arrives after session B is
  focused
- **THEN** the response is dropped (both the generation and the
  focused-session conditions fire)

### Requirement: Lazy and viewport-aware fetch policy for expandable results

The view SHALL NOT auto-fetch children for an `evaluate`
response whose `variablesReference > 0`. Children of such an
entry MUST be fetched only when the `expand` named action
fires for that entry. The child-fetch shape (one `variables`
request per `expand`, request parameters, paging behaviour for
non-indexed vs indexed child lists) reuses the variables-view
"Lazy and viewport-aware fetch policy" requirement verbatim —
this requirement composes the variables-view contract rather
than restating it. Where the variables-view requirement
conditions paging on `indexedVariables > 0`, the REPL view
follows the same condition.

Submissions and child fetches MUST be processed under the
single-in-flight DAP request queue published by
`view-conventions` (`conventions.fetch_policy`): at most one
DAP request from the view is in flight at a time, and the cap
spans both `evaluate` and `variables` commands (cross-kind
serial drain). New requests enqueue behind in-flight ones and
drain in submission order.

#### Scenario: variablesReference > 0 response is not auto-expanded
- **WHEN** a submission's `evaluate` response includes
  `variablesReference = 5`
- **THEN** the transcript entry renders as a collapsed
  expandable node
- **AND** the view issues zero `variables` requests for
  reference 5 in response to the evaluate

#### Scenario: Expand on a collapsed entry fetches children
- **WHEN** the user invokes `expand` on a collapsed entry
  whose evaluate result had `variablesReference = 5`
- **THEN** the view issues exactly one `variables` request
  with `variablesReference = 5`, `start = 0`,
  `count = page_size`

#### Scenario: Submissions drain serially
- **WHEN** the user invokes `submit` three times in rapid
  succession with no prior request in flight
- **THEN** the count of in-flight DAP requests is at most 1
  at any time
- **AND** subsequent `evaluate` requests are issued only
  after the current one completes (or fails)

### Requirement: Paged fetching for large child lists

The view SHALL reuse the variables-view "Paged fetching for
large child lists" requirement verbatim for any expanded
entry whose `variablesReference` resolves to a child list
larger than the configured `page_size`. The view MUST render
a `load-more` row at the tail of a partially-fetched child
list, and the `load-more` named action MUST issue exactly one
`variables` request with the next page's `start` / `count`
parameters.

#### Scenario: Large list renders a load-more row
- **WHEN** an `expand`-driven `variables` request returns
  fewer rows than the response's `totalCount` (e.g. 100 of
  1000)
- **THEN** the entry's expanded child list renders the
  fetched rows followed by a single `load-more` row in
  `DapperVariablesMeta`

#### Scenario: load-more issues the next page
- **WHEN** the user invokes `load-more` on a load-more row
  for an entry with 100 of 1000 fetched
- **THEN** the view issues exactly one `variables` request
  with `start = 100`, `count = page_size`
- **AND** the response is appended to the child list before
  the (possibly re-rendered) load-more row

### Requirement: Transcript bounding

The view SHALL bound the transcript at `max_transcript_entries`
(default 500). When a new submission would cause the
transcript-entry count to exceed the bound, the *oldest*
entries SHALL be evicted in FIFO order until the count is at
or below the bound. Eviction MUST drop any per-entry state
(loading placeholders, expandable subtree state, generation
tokens) for the evicted entries; in-flight requests whose
entry has been evicted MUST be dropped on response per the
"Stale-response rejection" requirement.

The bound is on *entries* (each submitted expression is one
entry, regardless of how many lines its expanded result
spans). The transcript-region buffer-line count is
incidentally affected but is not the bound.

#### Scenario: Submission past the bound evicts the oldest entry
- **WHEN** `max_transcript_entries = 3` and the transcript
  already has three entries, and the user submits a fourth
- **THEN** the oldest entry is removed from the buffer
- **AND** the transcript now contains three entries: the
  former second, third, and the new fourth

#### Scenario: Evicted entry's in-flight request is dropped on response
- **WHEN** `max_transcript_entries = 3` and the oldest entry
  has an `evaluate` request still in flight when it is
  evicted by a fourth submission
- **AND** the in-flight response arrives after eviction
- **THEN** the response is dropped without mutating the
  transcript

### Requirement: History recall

The view SHALL maintain an in-process ring buffer of the most
recent `history_size` (default 100) submitted expressions.
Successful submission (one that issues an `evaluate`) MUST
push the submitted expression onto the ring; duplicate
consecutive submissions are still pushed (no deduplication).
The `recall-previous` named action MUST replace the prompt
line text with the previous entry (walking back through the
ring); `recall-next` walks forward. If the user issues
`recall-previous` past the oldest entry, the prompt MUST
remain at the oldest entry (no wraparound). If the user
issues `recall-next` past the most-recent entry, the prompt
MUST be cleared (the "draft" position past the end of
history).

Any unsubmitted text typed into the prompt by the user before
invoking `recall-previous` MUST be discarded — v1 does NOT
preserve the draft and return to it via `recall-next`. The
draft position past the most-recent entry is always empty.
This matches a minimal v1 surface; restoring an unsubmitted
draft on `recall-next` past newest is a follow-up.

The ring buffer is in-process: it is not persisted across
Neovim restarts and is not stored on disk.

#### Scenario: Recall-previous walks back through history
- **WHEN** the user has submitted `a`, `b`, `c` in that
  order and invokes `recall-previous` once
- **THEN** the prompt line text becomes `c`

#### Scenario: Recall-previous past oldest stays at oldest
- **WHEN** the user has submitted `a`, `b`, `c` and invokes
  `recall-previous` four times
- **THEN** the prompt line text is `a` after the third
  invocation
- **AND** the fourth invocation leaves the prompt line text
  at `a`

#### Scenario: Recall-next past newest clears the prompt
- **WHEN** the user has submitted `a`, `b`, `c`, invoked
  `recall-previous` once (prompt now `c`), then invokes
  `recall-next`
- **THEN** the prompt line text is empty

#### Scenario: Unsubmitted draft is discarded by recall-previous
- **WHEN** the user has submitted `a`, `b`, `c`, then types
  the unsubmitted draft `xyz` at the prompt, then invokes
  `recall-previous`
- **THEN** the prompt line text becomes `c`
- **AND** subsequent `recall-next` (past newest) clears the
  prompt to empty (the draft `xyz` is NOT restored)

#### Scenario: History is not persisted
- **WHEN** the view has accumulated history entries and the
  Neovim process exits and re-launches
- **THEN** the view's ring buffer at the next mount is empty
- **AND** no on-disk file under `stdpath('data')/nvim-dapper/`
  was written by the view

### Requirement: Type-aware value rendering uses the variables-view groups

The view SHALL render each entry's value (and each child
variable's value within an expanded subtree) using the
variables-view type-aware highlight family per the
variables-view "Type-aware value rendering with default-linked
highlights" requirement:

- `DapperVariablesString`, `DapperVariablesNumber`,
  `DapperVariablesBoolean`, `DapperVariablesFunction`,
  `DapperVariablesNullish`, `DapperVariablesObject`,
  `DapperVariablesError`, `DapperVariablesName`,
  `DapperVariablesMeta`.

The view MUST NOT define new `DapperRepl*` groups or any
parallel type-aware family. The echoed-expression line
(`> <expr>`) SHALL render under `DapperVariablesName`; the
`> ` glyph itself and any disabled-prompt placeholder text
SHALL render under `DapperVariablesMeta`.

#### Scenario: Typed value uses the variables-view group
- **WHEN** a submission's `evaluate` response has
  `type = "string"` and `result = "hello"`
- **THEN** the value span renders with
  `DapperVariablesString`

#### Scenario: Echoed-expression line uses the variables-view name group
- **WHEN** the user submits `foo.bar`
- **THEN** the echoed `> foo.bar` line renders with the
  `> ` glyph in `DapperVariablesMeta` and the expression
  text in `DapperVariablesName`

#### Scenario: No DapperRepl* groups are defined
- **WHEN** static lint runs against
  `lua/nvim-dapper/views/repl/`
- **THEN** no file defines or `hi default link`-s a group
  whose name begins with `DapperRepl`

### Requirement: Named-action surface

The view module SHALL expose `view.action(name, handler)`
and `view.dispatch(name, ctx)`. The following actions MUST be
registered by the view at module setup:

- `expand` — expand the expandable row at the cursor (an
  entry root with `variablesReference > 0`, or a child
  variable).
- `collapse` — collapse the row at the cursor.
- `expand-all-children` — expand the row at the cursor and
  all its already-fetched children.
- `collapse-all-children` — collapse the row and its
  descendants.
- `jump-to-source` — open the source location for the child
  variable row at the cursor (transcript-entry root rows
  notify-and-no-op; the prompt line notifies-and-no-ops).
- `retry` — re-issue the failed request associated with the
  row at the cursor (re-uses the originally captured
  `frameId` for evaluate retries; re-uses the same
  `variablesReference` for variables retries).
- `load-more` — issue the next page for the load-more row
  at the cursor.
- `submit` — submit the prompt-line text per the
  "Submission semantics" requirement. No-op if the prompt
  line text is empty, if no session is active, or if the
  focused thread is running.
- `recall-previous` — replace the prompt-line text with the
  previous history entry (per the "History recall"
  requirement).
- `recall-next` — replace the prompt-line text with the
  next history entry (per the "History recall" requirement).
- `clear-transcript` — discard every transcript entry and
  re-render the empty-state message above the prompt line.
  History (the ring buffer) is NOT cleared by this action.
  The prompt-line text is NOT cleared by this action.

The view MUST NOT install any keymaps for these actions
(`add-debugger-keybinds` owns wiring). Invoking
`view.dispatch(name)` for an unregistered name MUST raise a
clear error naming the missing action. The three
side-effecting prompt actions (`submit`, `recall-previous`,
`recall-next`) are human tools per `project.md` §3.2; they
MUST NOT show a confirmation prompt.

#### Scenario: Module setup registers the eleven actions
- **WHEN** the view module is loaded and `setup({})` is
  invoked
- **THEN** `view.list_actions()` returns a table containing
  exactly the names `"expand"`, `"collapse"`,
  `"expand-all-children"`, `"collapse-all-children"`,
  `"jump-to-source"`, `"retry"`, `"load-more"`, `"submit"`,
  `"recall-previous"`, `"recall-next"`, `"clear-transcript"`

#### Scenario: View installs no keymaps
- **WHEN** the view is mounted and `on_focus` returns
- **THEN** the view's buffer has no buffer-local keymaps
  installed by the view module

#### Scenario: Dispatch on unknown action raises
- **WHEN** `view.dispatch("nope", ctx)` is invoked
- **THEN** the call raises an error identifying the unknown
  action

#### Scenario: clear-transcript clears entries but not history
- **WHEN** the user has submitted `a`, `b`, `c` and invokes
  `clear-transcript`
- **THEN** the transcript region renders the appropriate
  empty-state message
- **AND** invoking `recall-previous` immediately afterwards
  replaces the prompt-line text with `c` (history is
  preserved)

### Requirement: Jump-to-source defers to variables-view for child rows; no-ops on entry-root and prompt rows

The view SHALL implement `jump-to-source` for child variable
rows inside an expanded entry's subtree by re-using the
jump-to-source contract defined by the view-conventions
module (stored-candidate window → first-non-panel-window →
new-horizontal-split fallback order). For an
entry-root row (the echoed-expression line or its value
position) the action MUST `vim.notify` at level `INFO`
with a message identifying that the entry itself has no
source location, and MUST NOT alter window focus. For the
prompt line the action MUST `vim.notify` at level `INFO`
with a message identifying that the prompt has no source
location.

#### Scenario: Jump-to-source on a child variable row jumps
- **WHEN** the user invokes `jump-to-source` on a child
  variable row inside an expanded entry whose underlying
  variable has a known source location
- **THEN** the jump-to-source contract from view-conventions
  is honoured (the previously-focused source window is
  reused, with the documented fallback order if it is no
  longer valid)

#### Scenario: Jump-to-source on an entry root notifies and no-ops
- **WHEN** the user invokes `jump-to-source` on a transcript
  entry's root row
- **THEN** the view emits a `vim.notify` at level `INFO`
  identifying the no-source condition
- **AND** no window focus change occurs

#### Scenario: Jump-to-source on the prompt notifies and no-ops
- **WHEN** the user invokes `jump-to-source` while the
  cursor is on the prompt line
- **THEN** the view emits a `vim.notify` at level `INFO`
  identifying the no-source condition
- **AND** no window focus change occurs

### Requirement: Configuration shape and validation

The view's `setup(opts)` SHALL accept exactly the following
options, defaulting and validating each:

- `page_size` (integer >= 1, default 100): the child-list
  page size for `expand` and `load-more`.
- `max_transcript_entries` (integer >= 1, default 500): the
  transcript-bounding entry count per "Transcript bounding".
- `history_size` (integer >= 1, default 100): the
  history-ring-buffer entry count per "History recall".
- `debounce_ms` (integer >= 0, default 16): the trailing-edge
  redraw debounce.
- `clear_on_terminate` (boolean, default false): if true,
  the transcript is cleared on `session_terminated`; if
  false (the default), transcript entries from the
  just-ended session remain visible per "Subscribes to a
  minimal event set".

Unknown option keys MUST raise. Invalid values (wrong type,
out-of-range integers, etc.) MUST raise with a message
naming the offending key.

#### Scenario: Default options apply when setup is called with empty table
- **WHEN** `setup({})` is invoked
- **THEN** `page_size = 100`, `max_transcript_entries = 500`,
  `history_size = 100`, `debounce_ms = 16`,
  `clear_on_terminate = false`

#### Scenario: Unknown option raises
- **WHEN** `setup({ foo = 1 })` is invoked
- **THEN** the call raises an error identifying `foo` as an
  unknown option

#### Scenario: Negative page_size raises
- **WHEN** `setup({ page_size = 0 })` is invoked
- **THEN** the call raises an error identifying `page_size`
  and the constraint (>= 1)

#### Scenario: clear_on_terminate true clears on termination
- **WHEN** the view is set up with `clear_on_terminate =
  true`, has transcript entries from a live session, and the
  session manager dispatches `session_terminated`
- **THEN** every transcript entry is discarded
- **AND** the transcript region renders the `no-session`
  empty-state message

### Requirement: Test reset hook

The view module SHALL expose a private `_reset()` test hook
that restores the module's internal state to its post-load,
pre-`setup` form. `_reset` MUST, in this order: clear pending
fetch state and the generation counter; unsubscribe from the
session manager if subscribed; release the extmark namespace
handle back to the pool; clear all internal tables
(transcript entries, history ring buffer, expansion sets,
per-entry generation tokens, config, source-window
candidate). `_reset` MUST NOT delete any on-disk file (the
REPL view writes no on-disk files; the hook documents this
invariant by asserting no `stdpath('data')/nvim-dapper/repl*`
file exists before *or* after the call).

`repl_view._reset()` MUST NOT attempt to deregister the view
from the panel. The canonical reset cycle is
`panel._reset(); repl_view._reset(); panel.setup({});
repl_view.setup({})`.

#### Scenario: _reset clears subscription and state
- **WHEN** the view has been set up, mounted, submitted at
  least once, and `_reset()` is invoked
- **THEN** the session manager holds no subscription under
  `"repl-view"`
- **AND** the view's internal state is empty
- **AND** no on-disk file is read or written by `_reset`

#### Scenario: setup after view-only reset raises duplicate-id
- **WHEN** the view is set up, then `repl_view._reset()` is
  invoked (without `panel._reset()`), then
  `repl_view.setup({})` is invoked again
- **THEN** the second `setup` raises the panel's standard
  duplicate-id error identifying `"repl"`

#### Scenario: Canonical reset cycle is clean
- **WHEN** `panel._reset()` then `repl_view._reset()` then
  `panel.setup({})` then `repl_view.setup({})` are invoked
  in that order
- **THEN** no error is raised
- **AND** `panel.list_views()` contains `"repl"` exactly
  once
- **AND** the session manager holds exactly one subscription
  under `"repl-view"` after the next mount

### Requirement: CI enforcement of view ownership

A CI lint MUST reject the following from any file under
`lua/nvim-dapper/views/repl/`:

- calls to `vim.api.nvim_open_win`,
  `vim.api.nvim_create_buf`, `vim.api.nvim_win_set_buf`,
  `:split`, or `:vsplit`;
- calls to `vim.api.nvim_create_namespace`;
- imports of `dap.listeners` or any access to
  `require("dap").session` other than the exact call shape
  `require("dap").session():request(command, args,
  callback)`;
- local definitions of fields named `tree`, `actions`,
  `empty_states`, `loading`, `jump_to_source`, or `retry`
  shaped to shadow the view-conventions surface;
- highlight-group definitions or `hi default link` calls
  whose group name begins with `DapperRepl`;
- any call to `vim.fn.readfile`, `vim.fn.writefile`,
  `vim.fn.delete`, `io.open`, `io.read`, `io.write`,
  `vim.fn.system`, `vim.uv.fs_open`, `vim.uv.fs_write`,
  `vim.uv.fs_unlink`, or `vim.uv.fs_rename` anywhere in the
  REPL-view directory. The REPL view persists no state to
  disk in v1; the ban is unconditional and enforces the
  proposal-level "no persistence" decision.

The lint MUST also reject the presence of `vim.keymap.set`,
`vim.api.nvim_buf_set_keymap`, `vim.api.nvim_set_keymap`, or
`:map`-family commands inside `lua/nvim-dapper/views/repl/`
(keybinds are owned by `add-debugger-keybinds`).

#### Scenario: View calling vim.api.nvim_create_namespace fails CI
- **WHEN** a file under `lua/nvim-dapper/views/repl/` calls
  `vim.api.nvim_create_namespace("repl-view")`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View installing a keymap fails CI
- **WHEN** a file under `lua/nvim-dapper/views/repl/` calls
  `vim.keymap.set("n", "<CR>", ...)`
- **THEN** the lint step fails identifying the file and the
  disallowed call

#### Scenario: View defining a parallel highlight group fails CI
- **WHEN** a file under `lua/nvim-dapper/views/repl/`
  defines `DapperReplValue` or any other group starting
  with `DapperRepl`
- **THEN** the lint step fails identifying the file and the
  disallowed group name

#### Scenario: View calling vim.fn.writefile fails CI
- **WHEN** a file under `lua/nvim-dapper/views/repl/` calls
  `vim.fn.writefile(...)`
- **THEN** the lint step fails identifying the file and the
  disallowed call (the REPL view persists no state in v1)

#### Scenario: View calling vim.uv.fs_open fails CI
- **WHEN** a file under `lua/nvim-dapper/views/repl/` calls
  `vim.uv.fs_open(...)` (or `vim.loop.fs_open`)
- **THEN** the lint step fails identifying the file and the
  disallowed call
