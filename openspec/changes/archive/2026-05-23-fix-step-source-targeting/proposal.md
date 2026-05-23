## Why

When a user steps while focus is inside a Dapper panel, upstream `nvim-dap`
automatically jumps to the newly stopped frame and can replace the panel
buffer with the source file. This breaks the panel as a stable debug surface:
stepping should reveal source in an editing window, not mutate a Dapper-owned
view window.

## What Changes

- Add Dapper-owned stopped-frame source targeting for upstream `nvim-dap`
  jumps triggered by `stopped` events after step/continue/breakpoint pauses.
- Route automatic stopped-frame navigation to an eligible editing source
  window, using the same Dapper-buffer exclusion policy as explicit
  `jump-to-source` actions.
- Open a source split outside the panel when no eligible editing window exists.
- Preserve user-supplied `nvim-dap` `switchbuf` behavior unless Dapper is
  explicitly configured to manage stopped-frame source targeting.
- Preserve existing Dapper view `jump-to-source` behavior from the completed
  `fix-go-to-definition-editing-target` change.

## Capabilities

### New Capabilities

- `dap-stopped-source-targeting`: Dapper-managed target-window selection for
  upstream `nvim-dap` automatic stopped-frame source jumps.

### Modified Capabilities

- `debugger-keybinds`: Global step/continue actions must cooperate with
  Dapper-managed stopped-frame source targeting when that targeting is enabled.
- `main-panel`: Panel/view buffers must remain protected from upstream
  `nvim-dap` stopped-frame source jumps.

## Impact

- Affected implementation is expected around `lua/nvim-dapper/init.lua`,
  `lua/nvim-dapper/keymaps/global.lua`, and a small shared source-navigation
  helper module.
- The implementation may set or wrap `require("dap").defaults.*.switchbuf`
  through an explicit Dapper configuration option.
- Tests should cover stepping/stopped-frame navigation while focus is in stack,
  variables, watches, breakpoints, and console panel buffers.
- No new external dependencies are expected.
