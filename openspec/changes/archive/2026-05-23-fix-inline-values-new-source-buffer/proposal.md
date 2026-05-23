## Why

Inline value virtual text is missing when stepping into a source file that was
not already open before the debugger stopped. The current inline-values
contract only annotates buffers that are already loaded at the moment the
annotation pipeline runs, which makes stopped-frame source jumps lose the
annotation users expect on the newly displayed buffer.

## What Changes

- Re-annotate the current paused frame when its stopped source buffer becomes
  loaded or displayed after the original `stopped` event.
- Preserve the existing "do not create source buffers just for annotations"
  behavior: inline values react to buffers that Neovim or nvim-dap loads, but
  do not open files themselves.
- Keep generation-based staleness protection so delayed buffer-load work cannot
  place annotations for an old frame after the debugger resumes or stops
  elsewhere.
- Add regression coverage for stepping into a previously unopened source file.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `inline-values`: annotations must appear on a matching source buffer that is
  loaded or displayed after a `stopped`, `frame_changed`, or `focus_changed`
  event while the debugger remains paused on that frame.

## Impact

- Affects `lua/nvim-dapper/views/inline_values/init.lua`.
- Affects inline-values tests under `tests/views/inline_values/`.
- Updates `openspec/specs/inline-values/spec.md` through this change's spec
  delta.
- No public API or configuration changes are expected.
