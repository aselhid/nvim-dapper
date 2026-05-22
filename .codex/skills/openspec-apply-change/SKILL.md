---
name: openspec-apply-change
description: Implement pending tasks from an OpenSpec change.
license: MIT
compatibility: Requires openspec CLI.
---

# OpenSpec Apply Change

Use this skill when the user wants to implement, continue, or work through tasks from an OpenSpec change.

## Select The Change

If the user provides a change name, use it. Otherwise:

- Infer the change only when the conversation clearly identifies it.
- Auto-select if exactly one active change exists.
- If multiple active changes exist and no clear change is named, run:

  ```bash
  openspec list --json
  ```

  Then ask the user which change to apply.

Announce the selected change and how the user can override it.

## Inspect Status

Run:

```bash
openspec status --change "<name>" --json
```

Parse:

- `schemaName`
- artifacts and statuses
- which artifact contains tasks

Then run:

```bash
openspec instructions apply --change "<name>" --json
```

Handle these states:

- `blocked`: explain the missing artifacts and suggest continuing/proposing the change.
- `all_done`: report that all tasks are complete and suggest archiving.
- Otherwise continue.

## Read Context

Read every file listed under `contextFiles` in the apply instructions output. Do not assume specific filenames; follow the CLI output.

Show:

- Schema.
- Progress as `N/M tasks complete`.
- Remaining task overview.
- Dynamic instruction from the CLI when useful.

## Implement Tasks

Loop through pending tasks until complete or blocked:

1. Announce the current task.
2. Make minimal scoped code changes.
3. Add or update focused tests when practical, preferably before implementation.
4. Run relevant verification.
5. Mark the task complete in the task artifact by changing `- [ ]` to `- [x]`.
6. Continue to the next task.

Pause and ask the user when:

- A task is unclear.
- Implementation reveals a design issue that should change artifacts first.
- A command or dependency blocks progress.
- The user interrupts or redirects.

## Codex Behavior

- Use `update_plan` for the task list.
- Use repo patterns over new abstractions.
- Keep OpenSpec artifacts synchronized with actual implementation.
- Do not mark a task complete until the implementation and verification for that task are done.

## Final Response

Report:

- Tasks completed this session.
- Overall progress.
- Verification run and results.
- Whether the change is ready to archive.
