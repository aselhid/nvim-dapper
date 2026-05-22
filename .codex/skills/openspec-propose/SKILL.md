---
name: openspec-propose
description: Create a new OpenSpec change and generate the artifacts required before implementation.
license: MIT
compatibility: Requires openspec CLI.
---

# OpenSpec Propose

Use this skill when the user wants to create a new change proposal from a change name or a description of what they want to build or fix.

## Input

The user should provide either:

- A kebab-case change name.
- A natural-language description to convert into a kebab-case change name.

If the request is too vague to identify the change, ask a concise clarification question before creating files.

## Steps

1. Create the change:

   ```bash
   openspec new change "<name>"
   ```

2. Inspect artifact order and readiness:

   ```bash
   openspec status --change "<name>" --json
   ```

   Parse:

   - `applyRequires`
   - `artifacts`
   - artifact statuses and dependencies

3. Create artifacts in dependency order until all `applyRequires` artifacts are complete.

   For each ready artifact:

   ```bash
   openspec instructions <artifact-id> --change "<name>" --json
   ```

   Use the returned:

   - `context` as private project guidance.
   - `rules` as constraints.
   - `template` as the artifact structure.
   - `instruction` as artifact-specific guidance.
   - `outputPath` as the file to create.
   - `dependencies` as files to read first.

   Do not copy raw `context`, `rules`, `<context>`, `<rules>`, or `<project_context>` blocks into output artifacts.

4. After each artifact, re-run status:

   ```bash
   openspec status --change "<name>" --json
   ```

   Stop once every artifact listed in `applyRequires` is `done`.

5. Show final status:

   ```bash
   openspec status --change "<name>"
   ```

## Codex Behavior

- Use `update_plan` for artifact progress when the proposal requires multiple files.
- Prefer reasonable assumptions when context is sufficient.
- Ask the user only when a required artifact cannot be created responsibly from available context.
- If a change with the same name already exists, ask whether to continue it or choose a new name.
- Verify each expected artifact file exists before moving on.

## Final Response

Summarize:

- Change name and location.
- Artifacts created.
- Whether the change is ready for implementation.
- The next command or request to use for implementation.
