## REMOVED Requirements

The `output-view` capability is retired in full. Every requirement
below is REMOVED with the same reason and migration target.

- **Reason**: The output view is replaced by the new `console-view`
  capability, which renders DAP `OUTPUT` events and REPL transcript
  entries in one chronological scroll region with a pinned prompt at
  the last line. Maintaining two separate panel views with overlapping
  rendering and lifecycle responsibilities produced unnecessary
  context-switching for users and duplicated subscriber / namespace /
  buffer machinery.
- **Migration**: All output-rendering requirements are superseded by
  the corresponding `console-view` requirements: `Appending OUTPUT
  events`, `Output entries render with category-pill virtual text`,
  `Per-category highlight groups`, `Jump-to-source semantics per row
  kind` (output-row clauses), `Configuration shape and validation`
  (`max_entries`, `show_categories`, `clear_on_terminate`,
  `debounce_ms`), and `clear-console` (which replaces `clear-output`).
  The released identifiers (`"output"` view id, `"output-view"`
  subscriber id and extmark concern, `"dapper-output"` filetype,
  `clear-output` action) are now reserved by the console view. Code
  under `lua/nvim-dapper/views/output/` is deleted; tests under
  `tests/views/output/` are deleted.

### Requirement: Registration with the main panel

The output view registration is REMOVED.

#### Scenario: View id is released
- **WHEN** the change is applied
- **THEN** `panel.list_views()` no longer contains `"output"`
- **AND** the view id `"output"` is available for re-use

### Requirement: Subscriber id reservation

The output-view subscriber id reservation is REMOVED.

#### Scenario: Subscriber id is released
- **WHEN** the change is applied
- **THEN** the session manager holds no subscription under
  `subscriber_id = "output-view"` from production code
- **AND** the subscriber id `"output-view"` is available for re-use

### Requirement: Single namespace from the extmark pool

The output-view namespace reservation is REMOVED.

#### Scenario: Extmark concern is released
- **WHEN** the change is applied
- **THEN** no production module requests `extmark_pool.concern("output-view")`

### Requirement: Reuses view-conventions module

The output-view conventions-import requirement is REMOVED (no view exists to apply it to).

#### Scenario: Output view module is gone
- **WHEN** the change is applied
- **THEN** the directory `lua/nvim-dapper/views/output/` does not exist

### Requirement: Appending OUTPUT session events

The output-view OUTPUT-event ingestion requirement is REMOVED; equivalent ingestion behaviour is owned by `console-view`.

#### Scenario: Output ingestion lives on the console view
- **WHEN** an `output` event arrives after the change is applied
- **THEN** the console view appends an `output_entry` per the
  `console-view` "Appending OUTPUT events" requirement

### Requirement: Rolling cap via max_lines

The `max_lines` rolling cap is REMOVED; replaced by `max_entries` on the console view.

#### Scenario: max_lines config key raises
- **WHEN** any code calls `require("nvim-dapper.views.console").setup({ max_lines = 1000 })`
- **THEN** the call raises (the key is unknown on the console view)

### Requirement: Category prefix rendered as virtual-text extmarks

The category-pill virtual-text rendering requirement is REMOVED here; equivalent rendering is owned by `console-view`.

#### Scenario: Console view emits the pills
- **WHEN** an output entry is rendered by the console view
- **THEN** the category pill appears as virt-text per the console-view requirement

### Requirement: Per-category highlight groups

The per-category highlight-group installation requirement is REMOVED here; equivalent installation is owned by `console-view`.

#### Scenario: Console view installs the highlights
- **WHEN** the console view's `setup({})` runs
- **THEN** `DapperOutputStdout` / `Stderr` / `Console` / `Telemetry`
  exist with `default` highlights

### Requirement: jump-to-source action

The output-view jump-to-source action is REMOVED; equivalent behaviour for output rows is owned by `console-view` "Jump-to-source semantics per row kind".

#### Scenario: Console view jump-to-source covers output rows
- **WHEN** the user invokes `jump-to-source` on an output row in the console view
- **THEN** the behaviour is governed by the console-view requirement

### Requirement: clear-output action

The `clear-output` action is REMOVED; replaced by `clear-console`.

#### Scenario: clear-output is no longer a registered action
- **WHEN** the change is applied
- **THEN** no view registers an action named `clear-output`
- **AND** user keymaps targeting `clear-output` MUST be migrated to `clear-console`

### Requirement: Optional clear on session terminated

The output-view `clear_on_terminate` behaviour is REMOVED here; equivalent behaviour (applied to the merged entry vector) is owned by `console-view`.

#### Scenario: clear_on_terminate is a console-view config
- **WHEN** `clear_on_terminate = true` is set on the console view and `session_terminated` arrives
- **THEN** every entry — output and REPL alike — is discarded

### Requirement: Configuration validation

The output-view configuration surface (`max_lines`, `clear_on_terminate`, `debounce_ms`, `show_categories`) is REMOVED on the standalone view; merged into the console view's `setup(opts)` per its "Configuration shape and validation" requirement.

#### Scenario: Config keys live on the console view
- **WHEN** the user wants to configure output-related options
- **THEN** they pass them to `require("nvim-dapper.views.console").setup({...})`

### Requirement: Read-only buffer

The output-view read-only-buffer requirement is REMOVED. The console view enforces transcript-region read-only via the editable-region TextChanged guard (because the prompt must remain editable).

#### Scenario: Console view's transcript region is guarded, not nomodifiable
- **WHEN** a user edits a transcript line in the console view
- **THEN** the edit is reverted on the next scheduler tick per the
  console-view "Transcript-region protection" requirement
