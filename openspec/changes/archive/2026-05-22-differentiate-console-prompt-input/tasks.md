## 1. Tests

- [x] 1.1 Update `tests/views/console/prompt_spec.lua` to cover active prompt buffer text containing expression text only, while the prompt remains visibly decorated.
- [x] 1.2 Add a regression test for focusing the active console prompt from normal mode, pressing `i`, typing `test`, and verifying `prompt.read(buf)` returns `test`.
- [x] 1.2a Add a regression assertion that the visible prompt decoration remains anchored to the left after typing at the start of the active prompt expression.
- [x] 1.2b Add a regression test that insert-mode Backspace at the start of an empty active prompt is a no-op.
- [x] 1.2c Add a regression test that prompt/transcript boundary damage restores an empty prompt and keeps the cursor on the prompt line.
- [x] 1.3 Update `tests/views/console/rendering_spec.lua` expectations for active prompt raw buffer lines: the final active prompt line is expression-only, while echoed REPL transcript lines still render literal `> <expr>`.
- [x] 1.4 Update `tests/views/console/submit_spec.lua` to verify submit clears only the active prompt expression text and never includes prompt decoration in the evaluated expression or history entry.
- [x] 1.5 Preserve disabled-prompt assertions showing the user-visible `> (session running)` / `> (no active session)` states and `modifiable = false`.

## 2. Prompt Model

- [x] 2.1 Change `lua/nvim-dapper/views/console/prompt.lua` so active prompt helpers read, set, and clear expression text only.
- [x] 2.2 Keep a compatibility path in `prompt.read(buf)` that strips a leading legacy `> ` if external mutation writes a combined prompt line.
- [x] 2.3 Adjust the prompt TextChanged guard so it protects transcript edits and whole-buffer damage without re-prepending a literal `> ` to normal active prompt lines.

## 3. Rendering And Cursor Behavior

- [x] 3.1 Change `lua/nvim-dapper/views/console/tree.lua` so the active prompt row stores only expression text in the buffer and renders the visible `> ` glyph as non-buffer-text prompt decoration using the console namespace.
- [x] 3.1a Anchor the active prompt decoration extmark so inserting expression text at column 0 cannot move the decoration to the right of user input.
- [x] 3.1b Add an insert-mode prompt Backspace action so Backspace at prompt column 0 returns no input instead of editing the transcript boundary.
- [x] 3.1c Adjust TextChanged guard rerender recovery so prompt/transcript boundary damage does not preserve transcript text as prompt input.
- [x] 3.2 Ensure disabled prompt rendering still visibly presents `> (session running)` and `> (no active session)` and leaves the buffer `nomodifiable`.
- [x] 3.3 Update `lua/nvim-dapper/views/console/init.lua` focus/redraw cursor placement so the cursor lands at the end of the expression buffer text for active prompts.
- [x] 3.4 Verify history recall, prompt clearing, blur persistence, and redraw preservation use the expression-only prompt helpers.

## 4. Verification

- [x] 4.1 Run the focused console prompt/rendering/submit tests.
- [x] 4.2 Run the full console-view test set.
- [x] 4.3 Run Lua lint/static checks if the repository exposes a lint command.
- [x] 4.4 Run `openspec status --change "differentiate-console-prompt-input"` and confirm every apply-required artifact is complete before implementation handoff.
