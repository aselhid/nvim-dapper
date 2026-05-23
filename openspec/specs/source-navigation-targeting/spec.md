# source-navigation-targeting Specification

## Purpose
TBD - created by archiving change fix-go-to-definition-editing-target. Update Purpose after archive.
## Requirements
### Requirement: Source navigation targets editing source windows

Actions that open a source location from a Dapper view SHALL resolve their
target window from editing/source windows only. A window is ineligible when it
is invalid, belongs to another tabpage, is reported as an owned main-panel
split window, or displays a Dapper-owned panel/view buffer such as `console`,
`stack`, `variables`, `watches`, or `breakpoints`.

When a previously focused editing source window is available, source navigation
MUST use it. When that candidate is unavailable, source navigation MUST search
the current tabpage for the first eligible editing/source window. When no
eligible editing/source window exists, source navigation MUST open a new split
for the source location rather than reusing a Dapper view buffer.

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

#### Scenario: No editing source window opens a split
- **WHEN** a Dapper source-navigation action has a source location
- **AND** the current tabpage has no eligible editing/source window
- **THEN** the action opens the source location in a new split
- **AND** it does not replace the buffer in any Dapper-owned view window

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
