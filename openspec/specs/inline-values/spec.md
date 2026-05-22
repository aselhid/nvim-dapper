# inline-values Specification

## Purpose
Define how inline value requests are scheduled, rendered, refreshed,
and scoped to debugger session state.

## Requirements

### Requirement: Module setup

The inline-values module SHALL expose a `setup(opts)` function at the require
path `nvim-dapper.views.inline_values`. Calling `setup` MUST:
- Accept an optional `opts` table with a boolean key `enabled` (default `true`).
- Reject unknown keys with a clear error.
- Reject `enabled` values that are not boolean with a clear error.
- Subscribe to the session manager under subscriber id `"inline-values"` on
  first call if `enabled` is true.
- Be idempotent: a second `setup` call with the same options MUST NOT
  create a second subscription or a second namespace request.

#### Scenario: Default setup subscribes
- **WHEN** `require("nvim-dapper.views.inline_values").setup({})` is invoked
- **THEN** the session manager holds exactly one subscription under
  `subscriber_id = "inline-values"`

#### Scenario: Setup with enabled=false does not subscribe
- **WHEN** `setup({ enabled = false })` is invoked
- **THEN** the session manager holds zero subscriptions under
  `subscriber_id = "inline-values"`

#### Scenario: Unknown option is rejected
- **WHEN** `setup({ unknown_key = true })` is invoked
- **THEN** the call raises an error whose message names the unknown key

#### Scenario: Idempotent re-setup
- **WHEN** `setup({})` is called twice in succession
- **THEN** the session manager still holds exactly one subscription under
  `subscriber_id = "inline-values"`

### Requirement: Single namespace from the extmark pool

The module SHALL request exactly one extmark namespace from the central pool
with concern name `"inline-values"` on first `setup` call when `enabled` is
true. The namespace MUST NOT be requested during `require` (lazy acquisition).
The same namespace id MUST be reused across all annotated source buffers.

#### Scenario: Namespace acquired on setup
- **WHEN** `setup({})` is called
- **THEN** the extmark pool holds exactly one namespace entry for concern
  `"inline-values"`

#### Scenario: No namespace on require
- **WHEN** `require("nvim-dapper.views.inline_values")` is evaluated without
  calling `setup`
- **THEN** the extmark pool holds zero namespace entries for concern
  `"inline-values"`

### Requirement: Annotation on stopped

When the session manager fires a `stopped` event the module SHALL:
1. Read `event.frame_id` and `event.session_id` to identify the focused frame.
2. Issue a DAP `scopes` request for the frame.
3. For each non-expensive scope, issue a DAP `variables` request.
4. For each variable returned, scan all open Neovim buffers whose absolute
   path matches the stopped frame's `source.path`.
5. On each matching line (first occurrence of the variable name as a whole
   word), append a `virt_text` extmark at `eol` position with text
   `  <name> = <value>` using `DapperVariablesName` for the name portion and
   the type-appropriate highlight from the conventions module for the value.
6. Multiple variables on the same line SHALL be concatenated in a single
   `virt_text` chunk separated by `  `.

#### Scenario: Variables annotated after stopped
- **WHEN** a `stopped` session event is received with a frame whose source
  path matches a loaded buffer
- **AND** the frame's scope contains a variable `x` with value `42` on line 5
- **THEN** line 5 of the matching buffer has a `virt_text` extmark containing
  `x = 42` in the `"inline-values"` namespace

#### Scenario: No annotation when source path has no matching buffer
- **WHEN** a `stopped` event is received with a frame whose source path does
  not match any currently loaded buffer
- **THEN** no extmarks are added in the `"inline-values"` namespace

#### Scenario: Annotation respects max_vars cap
- **WHEN** a scope returns more variables than the configured `max_vars`
- **THEN** at most `max_vars` variables are annotated and the rest are silently
  skipped

### Requirement: Clear on resume

The module SHALL clear all `"inline-values"` extmarks from every annotated
buffer when it receives a `continued`, `session_terminated`, `adapter_failed`,
or `attach_failed` session event.

#### Scenario: Annotations cleared on continued
- **WHEN** a `continued` session event is received after annotations have been
  placed
- **THEN** all extmarks in the `"inline-values"` namespace are removed from
  every previously annotated buffer

#### Scenario: Annotations cleared on session_terminated
- **WHEN** a `session_terminated` session event is received
- **THEN** all extmarks in the `"inline-values"` namespace are removed from
  every previously annotated buffer

### Requirement: Re-annotation on frame change

The module SHALL re-annotate (clear then re-fetch-and-place) when it receives
a `frame_changed` or `focus_changed` event, using the new `event.frame_id`.

#### Scenario: Re-annotation on frame_changed
- **WHEN** a `frame_changed` event is received after annotations are placed
- **THEN** the old annotations are removed
- **AND** new annotations are placed for the new frame's variables

### Requirement: Staleness guard

The module SHALL use a monotonic generation counter that is incremented on
every `stopped`, `frame_changed`, and `focus_changed` event. A DAP response
handler MUST discard its result if the generation captured at request time is
strictly less than the current generation at response time.

#### Scenario: Stale response is discarded
- **WHEN** a `stopped` event triggers a scopes request (generation N)
- **AND** a second `stopped` event arrives before the first response (generation N+1)
- **THEN** the response for generation N is discarded and no extmarks are placed
  for it

### Requirement: Configuration options

The module SHALL accept the following options in `setup`:
- `enabled` (boolean, default `true`): when `false`, the module does not
  subscribe and does not annotate.
- `max_vars` (integer ≥ 1, default `50`): maximum number of variables to
  annotate per scope.
- `max_lines` (integer ≥ 1, default `10000`): buffers with more lines than
  this threshold are skipped entirely.

#### Scenario: max_vars defaults to 50
- **WHEN** `setup({})` is called
- **THEN** the effective `max_vars` is `50`

#### Scenario: max_lines defaults to 10000
- **WHEN** `setup({})` is called
- **THEN** the effective `max_lines` is `10000`

#### Scenario: Non-integer max_vars is rejected
- **WHEN** `setup({ max_vars = 1.5 })` is called
- **THEN** an error is raised naming `max_vars`

### Requirement: Reset hook

The module SHALL expose a `_reset()` function for the test harness that:
- Unsubscribes from the session manager.
- Clears all annotations from all annotated buffers.
- Resets config to defaults.
- Allows a subsequent `setup` call to reinitialise cleanly.

#### Scenario: Reset restores initial state
- **WHEN** `setup({})` is called followed by `_reset()`
- **THEN** `setup({})` can be called again without error
- **AND** the session manager holds exactly one subscription after the second
  `setup` call
