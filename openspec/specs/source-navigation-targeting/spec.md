# source-navigation-targeting Specification

## Purpose
TBD - created by archiving change fix-go-to-definition-editing-target. Update Purpose after archive.
## Requirements
### Requirement: Source navigation targets editing source windows

Actions that open a source location from a Dapper view SHALL resolve their
target window from editing/source windows only. A window is ineligible when it
is invalid, belongs to another tabpage, is reported as an owned main-panel
split window, or displays a Dapper-owned panel/view buffer such as `console`,
`stack`, `variables`, `watches`, or `breakpoints`, or displays a special
non-source buffer such as `dap-repl`, terminal, prompt, help, quickfix, nofile,
or an unnamed scratch buffer.

When a previously focused editing source window is available, source navigation
MUST use it. When that candidate is unavailable, source navigation MUST search
the current tabpage for the first eligible editing/source window. When no
eligible editing/source window exists, source navigation MUST open a new split
for the source location rather than reusing a Dapper view buffer or any other
special helper window.

Source-window eligibility MUST reject every open main-panel split, not only the
single window returned by `panel.get_win()`. Multi-split panels therefore
cannot have their view buffers replaced by jump-to-source, go-to-definition, or
similar source-navigation actions.

#### Scenario: Console buffer is skipped during fallback
- **WHEN** a Dapper source-navigation action is invoked from a panel view
- **AND** the stored source window candidate is no longer valid
- **AND** the current tabpage contains both a console view window and an
  editing source window
- **THEN** the action targets the editing source window
- **AND** the console view window remains on the console buffer

#### Scenario: Dapper view candidate is rejected
- **WHEN** source-navigation bookkeeping has a stored candidate window that
  displays a Dapper-owned view buffer
- **AND** another eligible editing source window exists in the current tabpage
- **THEN** the stored candidate is ignored
- **AND** the action targets the eligible editing source window

#### Scenario: Special helper windows are skipped during fallback
- **WHEN** a Dapper source-navigation action is invoked from a panel view
- **AND** the stored source window candidate is no longer valid
- **AND** the current tabpage contains a `dap-repl` window, a terminal window,
  and one editing source window
- **THEN** the action targets the editing source window
- **AND** neither the REPL nor terminal window has its buffer replaced

#### Scenario: Unnamed scratch window is not reused as source
- **WHEN** a Dapper source-navigation action is invoked from a panel view
- **AND** the only non-panel current-tab window has an empty buffer name
- **THEN** that unnamed window is not selected as the target
- **AND** the action opens the source location in a new split

#### Scenario: No editing source window opens a split
- **WHEN** a Dapper source-navigation action has a source location
- **AND** the current tabpage has no eligible editing/source window
- **THEN** the action opens the source location in a new split
- **AND** it does not replace the buffer in any Dapper-owned view window or
  special helper window

#### Scenario: Every main-panel split is skipped during fallback
- **WHEN** a Dapper source-navigation action is invoked from a panel view
- **AND** the stored source window candidate is no longer valid
- **AND** the current tabpage contains a multi-split main panel and one
  editing source window
- **THEN** the action targets the editing source window
- **AND** no main-panel split window has its buffer replaced

#### Scenario: Panel split candidate is rejected even when it is not get_win
- **WHEN** source-navigation bookkeeping has a stored candidate window that is
  an open main-panel split
- **AND** that split is not the current `panel.get_win()` fallback window
- **AND** another eligible editing source window exists in the current tabpage
- **THEN** the stored panel split candidate is ignored
- **AND** the action targets the eligible editing source window

### Requirement: Source navigation respects DAP source forms

Actions that open DAP source locations SHALL preserve the DAP source semantics
provided by the adapter. If a source has `sourceReference > 0`, Dapper MUST NOT
treat `source.path` as an authoritative local filename; it MUST resolve content
through the DAP source request path for the associated session, or no-op with
an info notification when no session context is available. Source-reference
buffers MUST be isolated by session id because DAP source references are only
valid for their owning session.

If a source has a URI path, Dapper MUST open it through Neovim's URI buffer
handling rather than by passing the raw URI string to `:edit`. If a source has a
plain local path and no positive `sourceReference`, Dapper MAY continue opening
that path as a normal file.

#### Scenario: Source reference is fetched through session source request
- **WHEN** a Dapper view dispatches `jump-to-source` for a node whose DAP source
  has `sourceReference = 42`
- **AND** the node carries the owning DAP session
- **THEN** Dapper requests or reuses source content for reference `42` from
  that session
- **AND** Dapper does not execute `:edit` against `source.path` as a local file

#### Scenario: Same source reference from different sessions stays isolated
- **WHEN** session `A` and session `B` both expose a DAP source with
  `sourceReference = 7`
- **AND** a Dapper view jumps to each source
- **THEN** Dapper uses distinct buffers for the two source-reference locations
- **AND** content from session `A` is never reused as the source buffer for
  session `B`

#### Scenario: Source reference without session context no-ops
- **WHEN** a Dapper view dispatches `jump-to-source` for a DAP source with
  `sourceReference > 0`
- **AND** no owning session context is available
- **THEN** Dapper emits an info notification
- **AND** no local file is opened from `source.path`

#### Scenario: URI source path uses URI buffer handling
- **WHEN** a Dapper view dispatches `jump-to-source` for a DAP source whose
  path is `file:///tmp/example.ts`
- **AND** the source has no positive `sourceReference`
- **THEN** Dapper opens the URI's target buffer
- **AND** it does not pass the raw URI string to `:edit`
