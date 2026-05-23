## Context

Dapper-managed stopped-frame source targeting currently sets
`dap.defaults.fallback.switchbuf` to the native `nvim-dap` string policy
`"useopen,split"`. That protects Dapper panel buffers from being replaced when
the stopped source is already visible, but it still opens a new split whenever
the stopped source buffer is not displayed in a current-tab window.

The stopped-source targeting module already has a Dapper `switchbuf(bufnr,
line, column)` function and shared source-navigation helpers that can select an
eligible editing window and place a different buffer into that window. The gap
is that setup installs the string policy instead of this function.

## Goals / Non-Goals

**Goals:**

- Prevent split proliferation while stepping through source files that are not
  already visible.
- Keep all Dapper panel/view windows ineligible for automatic stopped-frame
  source jumps.
- Reuse an existing eligible editing window before opening a new split.
- Preserve default `setup({})` behavior and restore the prior user `switchbuf`
  value when managed targeting is disabled.

**Non-Goals:**

- Change DAP step, continue, or stopped-event protocol handling.
- Disable `nvim-dap`'s automatic stopped-frame source jump.
- Add a new user configuration option.
- Change explicit view-local `jump-to-source` behavior except where it already
  shares the same helper.

## Decisions

1. Install the Dapper `switchbuf` function for managed targeting.

   `nvim-dap` accepts either a string policy or a function at
   `dap.defaults.fallback.switchbuf`. A function can set the requested buffer in
   a chosen eligible window, which native `"useopen,split"` cannot do when the
   buffer is not already visible.

   Alternative considered: use a different native string such as `"uselast"` or
   `"useopen"`. Rejected because `"uselast"` can still target panel buffers and
   `"useopen"` refuses unopened files instead of displaying them.

2. Prefer the last remembered eligible source window, then scan the tabpage.

   This preserves the current resolver behavior and matches explicit Dapper
   source navigation. If the remembered window is closed or no longer eligible,
   the resolver falls back to another non-Dapper window in the same tabpage.

   Alternative considered: always use the current window when it is non-Dapper.
   Rejected because stopped-frame jumps often originate while focus is in a
   panel window after a step keymap.

3. Split only when there is no eligible editing window.

   With no eligible source window, a split is still necessary to avoid replacing
   a Dapper panel buffer. This remains the last-resort behavior and should be
   covered by the existing "only panel windows" scenario.

   Alternative considered: create a hidden buffer without displaying source.
   Rejected because stopped-frame jumps are expected to reveal the current
   execution location.

## Risks / Trade-offs

- Custom `switchbuf` values can be user-specific -> managed targeting remains
  opt-in and stores/restores the previous value.
- Reusing one editing window means stepping across files changes that window's
  buffer -> this is intentional for the managed mode and avoids unbounded layout
  growth.
- The eligibility check depends on Dapper views keeping the `dapper-*`
  filetype convention -> existing panel/view tests and source-navigation tests
  should continue to enforce that convention.

## Migration Plan

1. Update tests to assert managed setup installs the Dapper function and reuses
   one eligible source window for unopened stopped files.
2. Wire managed setup to install `M.switchbuf` instead of `"useopen,split"`.
3. Update README/docs/spec wording from native `"useopen,split"` to
   Dapper-managed `switchbuf`.
4. Rollback is disabling `stopped_frame_source_targeting`, which restores the
   previously configured `nvim-dap` fallback `switchbuf`.
