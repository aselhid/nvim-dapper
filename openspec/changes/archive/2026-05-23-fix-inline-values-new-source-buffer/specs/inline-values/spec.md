## MODIFIED Requirements

### Requirement: Annotation on stopped

When the session manager fires a `stopped` event the module SHALL:
1. Read `event.frame_id` and `event.session_id` to identify the focused frame.
2. Resolve the stopped frame's `source.path` without creating source buffers
   solely for inline annotations.
3. Issue a DAP `scopes` request for the frame when at least one loaded Neovim
   buffer has an absolute path matching the stopped frame's `source.path`.
4. For each non-expensive scope, issue a DAP `variables` request.
5. For each variable returned, scan all open Neovim buffers whose absolute
   path matches the stopped frame's `source.path`, preferring matches at or
   after the stopped frame's 1-indexed `line` before considering earlier lines.
   When earlier lines are considered, the nearest preceding match SHALL be
   preferred over a top-of-file match.
6. On each selected matching line (first occurrence of the variable name as a
   whole word in the frame-line-anchored scan order), append a `virt_text`
   extmark at `eol` position with text
   `  <name> = <value>` using `DapperVariablesName` for the name portion and
   the type-appropriate highlight from the conventions module for the value.
7. Multiple variables on the same line SHALL be concatenated in a single
   `virt_text` chunk separated by `  `.

If no matching buffer is loaded when the stopped frame source is resolved, the
module SHALL remember the current generation and stopped source path. If a
matching listed source buffer is later loaded or displayed while the debugger
is still paused on the same generation, the module SHALL run the same
annotation flow for that buffer without waiting for another `stopped`,
`frame_changed`, or `focus_changed` event.

The module MUST NOT open, edit, or display source buffers solely to satisfy
inline annotation.

#### Scenario: Variables annotated after stopped
- **WHEN** a `stopped` session event is received with a frame whose source
  path matches a loaded buffer
- **AND** the frame's scope contains a variable `x` with value `42` on line 5
- **THEN** line 5 of the matching buffer has a `virt_text` extmark containing
  `x = 42` in the `"inline-values"` namespace

#### Scenario: Same-file caller does not capture callee variables
- **WHEN** a `stopped` session event is received for a frame in function
  `funC` whose source path matches a loaded buffer
- **AND** the same buffer also contains an earlier function `funB` that calls
  `funC` and uses the same variable name `x`
- **AND** the `funC` frame reports a `line` inside `funC`
- **AND** the frame's scope contains a variable `x` with value `42`
- **THEN** the `virt_text` extmark for `x = 42` is placed on the selected
  `funC` occurrence at or nearest to the stopped frame line
- **AND** no `x = 42` extmark is placed on the earlier `funB` occurrence

#### Scenario: Source buffer loaded after stopped is annotated
- **WHEN** a `stopped` session event is received with a frame whose source
  path does not yet match any loaded buffer
- **AND** the debugger remains paused on the same frame generation
- **AND** a listed source buffer with that path is later loaded or displayed
- **AND** the frame's scope contains a variable `x` with value `42` on line 5
- **THEN** line 5 of the newly available buffer has a `virt_text` extmark
  containing `x = 42` in the `"inline-values"` namespace

#### Scenario: No annotation when source path never has a matching buffer
- **WHEN** a `stopped` event is received with a frame whose source path does
  not match any currently loaded buffer
- **AND** no matching listed source buffer is loaded or displayed before the
  debugger resumes or stops elsewhere
- **THEN** no extmarks are added in the `"inline-values"` namespace

#### Scenario: Inline values do not open missing source buffers
- **WHEN** a `stopped` event is received with a frame whose source path does
  not match any currently loaded buffer
- **THEN** the inline-values module does not create, edit, display, or list a
  source buffer for that path

#### Scenario: Annotation respects max_vars cap
- **WHEN** a scope returns more variables than the configured `max_vars`
- **THEN** at most `max_vars` variables are annotated and the rest are silently
  skipped

#### Scenario: Deferred annotation is cancelled by newer generation
- **WHEN** a `stopped` event records a pending source path for generation N
- **AND** a second `stopped`, `frame_changed`, or `focus_changed` event advances
  the inline-values generation before that source buffer is loaded
- **AND** a listed source buffer matching the generation N path is later loaded
  or displayed
- **THEN** no extmarks are placed for generation N
