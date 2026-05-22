## REMOVED Requirements

The `repl-view` capability is retired in full. Every requirement below
is REMOVED with the same reason and migration target.

- **Reason**: The REPL view is replaced by the new `console-view`
  capability, which renders DAP `OUTPUT` events and REPL transcript
  entries in one chronological scroll region with a pinned prompt at
  the last line. Maintaining two separate panel views with overlapping
  rendering and lifecycle responsibilities produced unnecessary
  context-switching for users.
- **Migration**: All REPL-rendering and submission requirements are
  preserved verbatim on the console view (`Two-region buffer layout`,
  `Transcript-region protection`, `Prompt-prefix protection`,
  `Subscribes to a minimal event set including OUTPUT`, `Submission
  semantics`, `Per-entry loading placeholder`, `Failure rendering is
  in-tree, never silent`, `Stale-response rejection via generation
  counter`, `Lazy and viewport-aware fetch policy for expandable REPL
  results`, `Paged fetching for large child lists`, `Entry vector
  bounding via max_entries`, `History recall`, `Type-aware value
  rendering uses the variables-view groups`, `Named-action surface`,
  `Jump-to-source semantics per row kind`, `Configuration shape and
  validation`, `Test reset hook`, `CI enforcement of view ownership`).
  The released identifiers (`"repl"` view id, `"repl-view"` subscriber
  id and extmark concern, `"dapper-repl"` filetype, `clear-transcript`
  action) are now reserved by the console view. The action
  `clear-transcript` is renamed to `clear-console`. The config keys
  `max_transcript_entries` is renamed to `max_entries`. Code under
  `lua/nvim-dapper/views/repl/` is deleted; tests under
  `tests/views/repl/` are deleted.

### Requirement: Registration with the main panel

The REPL view registration is REMOVED.

#### Scenario: View id is released
- **WHEN** the change is applied
- **THEN** `panel.list_views()` no longer contains `"repl"`

### Requirement: Subscriber id reservation

The REPL-view subscriber id reservation is REMOVED.

#### Scenario: Subscriber id is released
- **WHEN** the change is applied
- **THEN** no production module subscribes under `subscriber_id = "repl-view"`

### Requirement: Single namespace from the extmark pool

The REPL-view namespace reservation is REMOVED.

#### Scenario: Extmark concern is released
- **WHEN** the change is applied
- **THEN** no production module requests `extmark_pool.concern("repl-view")`

### Requirement: Reuses view-conventions module

The REPL-view conventions-import requirement is REMOVED.

#### Scenario: REPL view module is gone
- **WHEN** the change is applied
- **THEN** the directory `lua/nvim-dapper/views/repl/` does not exist

### Requirement: Session state is read via accessors, not event payload

REMOVED here; equivalent invariant lives on the console view.

#### Scenario: Console view obeys the accessor invariant
- **WHEN** the console view handles `stopped` / `continued` / `session_started` / `session_terminated`
- **THEN** it reads focused-session state exclusively via accessors

### Requirement: Two-region buffer layout

REMOVED here; the layout is preserved verbatim on the console view.

#### Scenario: Console view uses the same two-region layout
- **WHEN** the console view is mounted
- **THEN** its buffer is laid out as transcript-region above, prompt-region at the last line

### Requirement: Transcript-region protection

REMOVED here; preserved on the console view.

#### Scenario: Console view guards its transcript region
- **WHEN** a user edits a line above the prompt in the console view
- **THEN** the edit is reverted per the console-view requirement

### Requirement: Prompt-prefix protection

REMOVED here; preserved on the console view.

#### Scenario: Console view restores the prompt prefix
- **WHEN** a user backspaces through the prompt prefix in the console view
- **THEN** the `> ` prefix is restored on the next scheduler tick

### Requirement: Subscribes to a minimal event set

REMOVED here; the console view subscribes to the union of REPL events and OUTPUT events.

#### Scenario: Console view handles five event kinds
- **WHEN** the console view is mounted
- **THEN** its `on_session_event` acts on
  `session_started`, `session_terminated`, `stopped`, `continued`, and `output`

### Requirement: Submission semantics

REMOVED here; preserved verbatim on the console view.

#### Scenario: Console view's submit is identical
- **WHEN** the user invokes `submit` against a paused session
- **THEN** exactly one `evaluate` with `context = "repl"`, the trimmed
  expression, and the captured `frameId` is issued

### Requirement: Per-entry loading placeholder

REMOVED here; preserved on the console view.

#### Scenario: Console view renders per-entry loading
- **WHEN** two REPL submissions are pending
- **THEN** each shows its own loading placeholder

### Requirement: Failure rendering is in-tree, never silent

REMOVED here; preserved on the console view.

#### Scenario: Console view renders error rows
- **WHEN** an `evaluate` fails
- **THEN** an in-place error row with retry is rendered

### Requirement: Stale-response rejection via generation counter

REMOVED here; preserved on the console view (renamed bump event:
`clear-transcript` → `clear-console`; output events do NOT bump).

#### Scenario: Console view bumps on the right event taxonomy
- **WHEN** any of `session_started` / `session_terminated` / `stopped` / `continued` / `clear-console` fires
- **THEN** the generation counter is bumped
- **AND** `output` events do NOT bump

### Requirement: Lazy and viewport-aware fetch policy for expandable results

REMOVED here; preserved on the console view.

#### Scenario: Console view defers child fetches to expand
- **WHEN** an `evaluate` response has `variablesReference > 0`
- **THEN** no `variables` request is issued until `expand` fires

### Requirement: Paged fetching for large child lists

REMOVED here; preserved on the console view.

#### Scenario: Console view renders load-more rows
- **WHEN** an expand returns a partial child list per `page_size`
- **THEN** a load-more row is rendered at the tail

### Requirement: Transcript bounding

REMOVED here; renamed to "Entry vector bounding via `max_entries`" on the console view (one FIFO bound across the merged entry vector).

#### Scenario: Console view bounds the merged vector
- **WHEN** `max_entries = N` and a new entry would exceed it
- **THEN** the oldest entry — output or REPL — is evicted

### Requirement: History recall

REMOVED here; preserved on the console view (in-process, not cleared by `clear-console`).

#### Scenario: Console view history walks correctly
- **WHEN** the user invokes `recall-previous` / `recall-next` on the console view's prompt
- **THEN** the prompt-line text is replaced per the ring-buffer walk semantics

### Requirement: Type-aware value rendering uses the variables-view groups

REMOVED here; preserved on the console view (no `DapperConsole*` / `DapperRepl*` parallel families).

#### Scenario: Console view uses DapperVariables* groups
- **WHEN** a REPL value is rendered in the console view
- **THEN** it uses the `DapperVariables{String,Number,...}` family

### Requirement: Named-action surface

REMOVED here; the console view's action surface is similar but renames `clear-transcript` → `clear-console` and drops `clear-output`. The eleven actions registered by the console view are listed in its "Named-action surface" requirement.

#### Scenario: clear-transcript is gone
- **WHEN** the change is applied
- **THEN** no view registers an action named `clear-transcript`
- **AND** the console view registers `clear-console` instead

### Requirement: Jump-to-source defers to variables-view for child rows; no-ops on entry-root and prompt rows

REMOVED here; preserved on the console view as part of "Jump-to-source semantics per row kind" (which also handles output rows).

#### Scenario: Console view's jump-to-source is unified
- **WHEN** the user invokes `jump-to-source` on any row kind in the console view
- **THEN** the per-row-kind behaviour matches the console-view requirement

### Requirement: Configuration shape and validation

REMOVED here; merged into the console view's `setup(opts)`.

#### Scenario: Legacy REPL config keys raise on the console view
- **WHEN** `setup({ max_transcript_entries = 200 })` is called on the console view
- **THEN** the call raises an unknown-option error naming `max_entries` as the replacement

### Requirement: Test reset hook

REMOVED here; the console view exposes its own `_reset()` per its requirement of the same name.

#### Scenario: console_view._reset replaces repl_view._reset
- **WHEN** tests need to reset the view between test cases
- **THEN** they invoke `require("nvim-dapper.views.console")._reset()`

### Requirement: CI enforcement of view ownership

REMOVED here; the console view has its own CI enforcement requirement covering `lua/nvim-dapper/views/console/`.

#### Scenario: Lint ownership shifts to the console directory
- **WHEN** the lint runs after the change
- **THEN** the directory `lua/nvim-dapper/views/repl/` is not checked (it does not exist)
- **AND** the directory `lua/nvim-dapper/views/console/` is checked per the console-view requirement
