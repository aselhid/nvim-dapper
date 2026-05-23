## ADDED Requirements

### Requirement: Panel buffers are protected from stopped-frame source jumps

The main panel's windows and view buffers SHALL remain Dapper-owned UI surfaces
while upstream `nvim-dap` automatic stopped-frame navigation occurs. When
Dapper-managed stopped-frame targeting is enabled, source buffers opened due to
stepping, continuing, or breakpoint stops MUST NOT replace any active Dapper
panel/view buffer.

#### Scenario: Active panel view survives stopped-frame jump

- **WHEN** the main panel is open with an active view buffer
- **AND** Dapper-managed stopped-frame targeting is enabled
- **AND** upstream `nvim-dap` requests a stopped-frame jump to source buffer `S`
- **THEN** the panel window still displays the same active view buffer
- **AND** source buffer `S` is displayed in an eligible editing source window

#### Scenario: Console view survives stopped-frame jump

- **WHEN** the main panel is open with the console view active
- **AND** Dapper-managed stopped-frame targeting is enabled
- **AND** upstream `nvim-dap` requests a stopped-frame jump to source buffer `S`
- **THEN** the console window still displays the console buffer
- **AND** source buffer `S` is displayed in an eligible editing source window
