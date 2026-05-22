---
name: openspec-archive-change
description: Archive a completed OpenSpec change after checking artifacts, tasks, and spec sync.
license: MIT
compatibility: Requires openspec CLI.
---

# OpenSpec Archive Change

Use this skill when the user wants to finalize and archive an OpenSpec change.

## Select The Change

If the user provides a change name, use it. If not, do not guess. Run:

```bash
openspec list --json
```

Show active changes and ask the user which one to archive.

## Check Completion

Run:

```bash
openspec status --change "<name>" --json
```

Parse:

- `schemaName`
- artifacts
- artifact statuses

Warn if any artifacts are not `done`, and ask whether to proceed.

Check the task artifact, typically `tasks.md`, if present:

- Count `- [ ]` incomplete tasks.
- Count `- [x]` complete tasks.

Warn if incomplete tasks exist, and ask whether to proceed.

## Assess Spec Sync

If delta specs exist at `openspec/changes/<name>/specs/`, compare them with corresponding main specs at:

```text
openspec/specs/<capability>/spec.md
```

Summarize adds, modifications, removals, and renames before archiving. Ask whether to sync first when differences exist.

If the user chooses to sync, perform or coordinate the spec sync before archiving. If they choose not to sync, clearly report that sync was skipped.

## Archive

Create the archive directory:

```bash
mkdir -p openspec/changes/archive
```

Use the current date for the archive target:

```text
openspec/changes/archive/YYYY-MM-DD-<name>
```

If the target already exists, stop and report the conflict. Do not overwrite.

Move the change directory:

```bash
mv openspec/changes/<name> openspec/changes/archive/YYYY-MM-DD-<name>
```

Preserve `.openspec.yaml` by moving the whole directory.

## Final Response

Summarize:

- Change name.
- Schema.
- Archive location.
- Spec sync status.
- Any warnings about incomplete artifacts or tasks.
