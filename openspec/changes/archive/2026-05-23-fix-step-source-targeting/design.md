## Context

`nvim-dap` automatically opens the top stack frame after a `stopped` event.
Its default target selection is controlled by `dap.defaults.*.switchbuf`, falling
back to Neovim's global `'switchbuf'` or `"uselast"`. With `"uselast"`,
`nvim-dap` treats the current window as eligible when the current buffer has
`buftype == ""`; Dapper panel buffers are scratch buffers with `filetype =
"dapper-..."` but most still have empty `buftype`. When focus is inside a
Dapper view, the automatic jump can therefore replace the panel view buffer with
the stopped source file.

The completed `fix-go-to-definition-editing-target` change already introduced
source-window eligibility for explicit Dapper `jump-to-source` actions. This
change applies the same principle to upstream `nvim-dap` stopped-frame jumps,
which happen independently of Dapper view dispatch.

## Goals / Non-Goals

**Goals:**

- Prevent upstream `nvim-dap` stopped-frame jumps from replacing Dapper panel
  buffers.
- Prefer the user's editing source window when stepping, continuing, or hitting
  a breakpoint while focus is inside a panel.
- Reuse one Dapper-owned eligibility policy for automatic stopped-frame jumps
  and explicit view `jump-to-source` actions.
- Preserve user-configured `nvim-dap` `switchbuf` behavior unless Dapper is
  explicitly configured to manage it.

**Non-Goals:**

- Change DAP protocol requests, step commands, or adapter behavior.
- Remove or disable `nvim-dap`'s automatic stopped-frame jump entirely.
- Change Dapper view-local `jump-to-source` semantics beyond sharing helper
  code where useful.
- Make the main panel import `dap` or observe `dap.listeners` directly.

## Decisions

1. Add a Dapper-managed `switchbuf` function instead of patching `nvim-dap`
   listeners.

   `nvim-dap` already exposes `switchbuf` as the supported target-selection
   extension point. Installing a function there lets Dapper choose a window
   while leaving `nvim-dap` responsible for source resolution, sign placement,
   and stopped-frame lifecycle.

   Alternative considered: add Dapper `event_stopped` listeners that re-open
   source after `nvim-dap` jumps. Rejected because the panel buffer may already
   be clobbered before the listener can correct the target.

2. Make stopped-frame targeting opt-in or explicitly Dapper-managed.

   Users may already set `dap.defaults.fallback.switchbuf` or per-adapter
   defaults. Dapper must not silently replace custom behavior on a plain
   `setup({})`. The recommended config is a top-level option that enables
   Dapper-managed stopped-frame targeting and, when enabled, installs or wraps
   the relevant `switchbuf` function.

   Alternative considered: always install the Dapper `switchbuf` function.
   Rejected because it would be a behavioral change for users who rely on
   native `nvim-dap` target selection.

3. Keep target eligibility filetype-based and tab-local.

   A source target window is eligible only if it is valid, belongs to the
   current tabpage, and does not display a `dapper-*` filetype buffer. This
   matches the existing Dapper source-navigation helper and excludes all current
   panel views, including console.

   Alternative considered: exclude only the currently focused panel window.
   Rejected because split-panel layouts can expose another Dapper pane as the
   alternate or first fallback window.

4. Track a last eligible source window outside the panel.

   The resolver should prefer the last focused eligible editing window when a
   stopped-frame jump arrives. If that window is invalid or ineligible, it
   should scan the current tab for another eligible window. If no eligible
   window exists, it should open a split from the panel context rather than
   setting the panel window's buffer.

   Alternative considered: rely only on current tab window order. Rejected
   because the first non-panel window is not always the source window the user
   came from.

## Risks / Trade-offs

- Custom `switchbuf` behavior can be subtle across global, fallback, and
  adapter-specific defaults. Mitigation: make the Dapper-managed policy
  explicit, test fallback defaults first, and document how user-provided
  functions interact with the option.
- A filetype-based Dapper-buffer check depends on future views keeping the
  `dapper-*` convention. Mitigation: this convention is already used by the
  panel and source-navigation helper; add regression tests for each current
  view buffer.
- Opening a split when no source window exists can affect user layout.
  Mitigation: use it only as the last resort and keep the split outside the
  Dapper panel window.

## Migration Plan

1. Add the Dapper stopped-frame target resolver behind a configuration option.
2. Update docs to recommend enabling it when using Dapper panels with
   `nvim-dap` stepping.
3. Keep default behavior unchanged unless the user opts in.
4. Rollback is disabling the option, which restores `nvim-dap`'s previous
   `switchbuf` behavior.
