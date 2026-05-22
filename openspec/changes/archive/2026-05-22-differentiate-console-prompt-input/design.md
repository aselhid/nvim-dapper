## Context

The console prompt is currently rendered as literal buffer text: `> ` plus the
editable expression. `prompt.read`, `prompt.set`, `prompt.clear`, submit,
history recall, cursor placement, and the TextChanged guard all understand the
same combined line.

That makes the prompt glyph part of the editable surface. If the user focuses
the console from normal mode and enters insert mode with `i`, Neovim inserts
before the cursor. Because the cursor is positioned at the end of the literal
`> ` line, the first typed character can land between the glyph and its trailing
space before the guard repairs the line. The result is corrupted user input
such as `> t est` when the intended expression was `test`.

## Goals / Non-Goals

**Goals:**

- Make the prompt glyph visually present but not part of the user-owned
  expression text.
- Ensure normal-mode insert entry at the focused prompt starts in the expression
  region.
- Keep existing console actions and configuration names unchanged.
- Keep transcript protection and disabled-prompt gating intact.

**Non-Goals:**

- Introduce a multi-line console editor.
- Change REPL submission semantics, history ordering, or DAP request shape.
- Add new keymaps or change the insert-mode `<CR>` submit binding.

## Decisions

1. Render the active prompt glyph as decoration, not editable input.

   The active prompt buffer line will store only the expression text. The `> `
   glyph will be rendered with the console extmark namespace using virtual text
   (or an equivalent non-buffer-text Neovim decoration) at the prompt row.
   `prompt.read` can then return the line directly after trimming expression
   whitespace; it no longer needs to strip `> ` from active prompt text.

   Alternative considered: keep the literal prefix and remap `i` to `a` only in
   the console buffer. That only fixes one entry path and leaves paste, mouse
   cursor placement, text objects, and API writes able to corrupt the combined
   line.

2. Keep prompt helpers expression-only.

   `prompt.set(buf, text)` and `prompt.clear(buf)` should write only expression
   text to the final line when the prompt is active. History recall, submit
   clearing, blur persistence, and redraw preservation will continue to use
   these helpers, so the expression-only model stays centralized.

   Alternative considered: let callers subtract the prompt prefix before calling
   helpers. That would spread prompt ownership rules across submit, recall,
   render, and focus code and make regressions likely.

3. Cursor placement targets the end of the expression buffer line.

   On focus and redraw, the cursor is placed at the end of the last line's
   actual buffer text. With the active prompt glyph moved out of buffer text,
   both `i` and `a` insert into expression text, not inside prompt decoration.

4. Disabled prompts remain non-modifiable placeholders.

   Disabled states may continue to render a literal placeholder line, or may use
   the same decoration approach, but the observable contract remains that the
   prompt displays `> (session running)` or `> (no active session)` and the
   buffer is `nomodifiable`. The key bug only affects active prompts, because
   disabled prompts reject input at the buffer option layer.

## Risks / Trade-offs

- [Risk] Tests that assert raw buffer lines include `> ` for the active prompt
  will need to change. → Mitigation: update tests to assert expression-only
  buffer text plus the presence of prompt decoration where appropriate.
- [Risk] Virtual text affects screen rendering but not `nvim_buf_get_lines`.
  → Mitigation: keep helper APIs (`prompt.display_text` or equivalent test
  helper) for code paths that need a display string, while submission and
  history read raw expression text.
- [Risk] Prompt extmarks could be cleared during full-buffer renders. →
  Mitigation: keep prompt decoration in the same render path and namespace as
  the existing console marks, and cover redraw and submit flows with tests.
- [Risk] Disabled prompt treatment can drift from active prompt treatment. →
  Mitigation: preserve the existing `modifiable = false` assertions for
  disabled states and add one test proving active prompt input remains
  expression-only after reactivation.

## Migration Plan

No user migration is required. The change is internal to the console view and
does not alter setup options, action names, or DAP request payloads.

Rollback is limited to reverting the prompt rendering/helper changes and the
associated tests.

## Open Questions

None.
