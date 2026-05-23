## 1. Regression Coverage

- [x] 1.1 Update managed setup coverage to expect
  `dap.defaults.fallback.switchbuf` to be a function instead of
  `"useopen,split"`.
- [x] 1.2 Add a stopped-source targeting regression where an eligible source
  window exists, the stopped source buffer is not currently visible, and
  `targeting.switchbuf` reuses the existing source window without increasing
  the current-tab window count.
- [x] 1.3 Add coverage for repeated stopped-source jumps across multiple
  unopened buffers, confirming the same eligible source window is reused and no
  additional splits are created.
- [x] 1.4 Keep or update the existing only-Dapper-windows regression to confirm
  a new split is still opened when no eligible source/editing window exists.

## 2. Implementation

- [x] 2.1 Change Dapper-managed setup in
  `lua/nvim-dapper/stopped_source_targeting.lua` to install the module's
  `switchbuf` function at `dap.defaults.fallback.switchbuf`.
- [x] 2.2 Update disable/reset logic so it restores the previous fallback
  `switchbuf` only when the installed value is the Dapper-managed function.
- [x] 2.3 Ensure the switchbuf path remembers the reused target window after
  opening an unopened stopped source buffer there.
- [x] 2.4 Preserve default `require("nvim-dapper").setup({})` behavior that
  leaves existing `nvim-dap` `switchbuf` values unchanged.

## 3. Documentation And Spec Sync

- [x] 3.1 Update README stopped-frame source targeting docs to describe the
  Dapper-managed `switchbuf` function and existing-window reuse behavior.
- [x] 3.2 Update `docs/keymaps.md` wording that currently describes the managed
  behavior as native `"useopen,split"`.
- [x] 3.3 Confirm the change spec remains aligned with the implemented behavior
  before marking tasks complete.

## 4. Verification

- [x] 4.1 Run the stopped-source targeting test file.
- [x] 4.2 Run the relevant lint/static check if available.
- [x] 4.3 Run `openspec status --change "avoid-step-source-split-proliferation"`
  and confirm all required artifacts are complete.
