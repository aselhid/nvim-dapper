## ADDED Requirements

### Requirement: Step actions cooperate with stopped-frame targeting

The global debugger action facade SHALL keep `step_over`, `step_into`,
`step_out`, and `continue` as thin wrappers around upstream `nvim-dap`
debugger commands. When Dapper-managed stopped-frame targeting is enabled,
the source-window protection MUST be provided through the configured
stopped-frame target resolver rather than by changing the command wrappers'
DAP behavior.

#### Scenario: Step over uses dap and protected target resolution

- **WHEN** global keymaps are enabled
- **AND** Dapper-managed stopped-frame targeting is enabled
- **AND** the user invokes the `step_over` action while focus is in a Dapper
  panel buffer
- **THEN** Dapper calls `require("dap").step_over()`
- **AND** the subsequent stopped-frame source jump does not replace the Dapper
  panel buffer

#### Scenario: Continue uses dap and protected target resolution

- **WHEN** global keymaps are enabled
- **AND** Dapper-managed stopped-frame targeting is enabled
- **AND** the user invokes the `continue` action while focus is in a Dapper
  panel buffer
- **THEN** Dapper calls `require("dap").continue()`
- **AND** the subsequent stopped-frame source jump does not replace the Dapper
  panel buffer
