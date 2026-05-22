# Codex Project Instructions

## Project Workflow

For implementation tasks that change behavior, use the OpenSpec workflow already present in this repository.

1. Check for an active OpenSpec change before coding:
   - Run `openspec list --json`.
   - If the user names a change, read its artifacts under `openspec/changes/<name>/`.
   - Review `openspec/changes/archive/` for similar past work when relevant.
2. Keep OpenSpec artifacts in sync with implementation decisions.
3. Prefer test-first development:
   - Understand existing code patterns before editing.
   - Add or update a failing test before implementation when practical.
   - Implement the smallest focused change that passes.
   - Refactor only when it improves the completed change.
4. Run relevant verification before finishing:
   - Project tests for touched behavior.
   - Lua lint/static checks if available.
   - OpenSpec task status if working from a change.
5. For code reviews, lead with bugs, regressions, missing tests, and risks. Address critical and high-severity issues before treating the work as done.

## OpenSpec Skills

This repository carries converted Codex skill instructions in `.codex/skills/`.

Use these skill files by intent:

- `openspec-explore`: When the user wants to investigate, compare options, or clarify requirements without implementing.
- `openspec-propose`: When the user wants a new OpenSpec change proposal with artifacts.
- `openspec-apply-change`: When the user wants to implement tasks from an OpenSpec change.
- `openspec-archive-change`: When the user wants to finalize and archive a completed change.

When one of these intents is present, read the matching `.codex/skills/<name>/SKILL.md` before proceeding.

## Guardrails

- Do not implement application code during OpenSpec exploration mode.
- Do not let `openspec/changes/<name>/tasks.md` drift from completed implementation work.
- Do not archive a change without warning about incomplete artifacts or tasks.
- Keep code edits minimal and scoped to the selected OpenSpec task.
