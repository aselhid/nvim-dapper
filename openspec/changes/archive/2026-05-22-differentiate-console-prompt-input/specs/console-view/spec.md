## MODIFIED Requirements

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
