## 1. Regression Coverage

- [x] 1.1 Add unit coverage for the stopped-frame target resolver rejecting `dapper-*` buffers as targets.
- [x] 1.2 Add coverage for preferring the last focused eligible source window when the current window is a Dapper panel.
- [x] 1.3 Add coverage for falling back to another current-tab eligible source window when the stored candidate is closed.
- [x] 1.4 Add coverage for opening a new non-Dapper source split when only Dapper panel windows are present.
- [x] 1.5 Add integration-style coverage showing stack, variables, watches, breakpoints, and console buffers survive a simulated `nvim-dap` stopped-frame jump.
- [x] 1.6 Add coverage that default `require("nvim-dapper").setup({})` preserves a pre-existing `dap.defaults.fallback.switchbuf`.

## 2. Target Resolver

- [x] 2.1 Extend or extract shared source-navigation logic so automatic stopped-frame jumps and explicit view `jump-to-source` actions use the same Dapper-buffer eligibility rule.
- [x] 2.2 Track the most recently focused eligible editing source window without treating Dapper panel/view buffers as candidates.
- [x] 2.3 Implement the Dapper-managed `switchbuf` function with the signature expected by `nvim-dap`.
- [x] 2.4 Ensure the `switchbuf` function sets the target buffer and cursor in an eligible source window when one exists.
- [x] 2.5 Ensure the no-source-window fallback opens a split outside the Dapper panel and places the cursor at the stopped location.

## 3. Configuration Wiring

- [x] 3.1 Add a Dapper setup option for enabling managed stopped-frame source targeting.
- [x] 3.2 Wire the option from `require("nvim-dapper").setup(...)` to the resolver installation code.
- [x] 3.3 Install Dapper's `switchbuf` only when the option is enabled.
- [x] 3.4 Preserve existing user-provided `dap.defaults.fallback.switchbuf` values when the option is not enabled.
- [x] 3.5 Keep global step/continue action wrappers as thin `nvim-dap` calls.

## 4. Documentation

- [x] 4.1 Document the new setup option and explain why it is recommended when using Dapper panels.
- [x] 4.2 Document how the option interacts with custom `nvim-dap` `switchbuf` configuration.
- [x] 4.3 Update README or keymap docs with a minimal example for protected stepping.

## 5. Verification

- [x] 5.1 Run the new stopped-frame source-targeting tests.
- [x] 5.2 Run affected keymaps, panel, and source-navigation tests.
- [x] 5.3 Run relevant Lua lint/static checks.
- [x] 5.4 Run `openspec status --change "fix-step-source-targeting"` and confirm the change is ready to apply.
