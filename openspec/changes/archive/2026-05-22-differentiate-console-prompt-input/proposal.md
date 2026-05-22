## Why

The console prompt currently stores the `> ` glyph and the user's expression in
the same editable buffer text. When a user focuses the console from normal mode
and presses `i`, the first typed character can land between `>` and the prompt
space, so typing `test` can become `> t est` and submit the wrong expression.

## What Changes

- Make the console distinguish prompt decoration from user-owned input.
- Preserve the visible `> ` prompt while ensuring normal insert entry starts in
  the editable expression area.
- Keep submission, history recall, prompt clearing, and disabled prompt behavior
  operating on expression text only.
- Add tests for normal-mode insert entry at the prompt prefix boundary.
- No breaking API changes.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `console-view`: prompt input ownership and cursor-entry semantics for the
  editable console prompt line.

## Impact

- Affected code: `lua/nvim-dapper/views/console/prompt.lua`,
  `lua/nvim-dapper/views/console/tree.lua`,
  `lua/nvim-dapper/views/console/init.lua`, and focused console-view tests.
- Affected behavior: console prompt rendering, prompt reads/writes, prompt
  guard recovery, focus/cursor placement, and submit/history interactions.
- No new dependencies.
