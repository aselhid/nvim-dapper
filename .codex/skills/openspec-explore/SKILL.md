---
name: openspec-explore
description: Explore ideas, investigate problems, compare options, or clarify OpenSpec requirements without implementing application code.
license: MIT
compatibility: Requires openspec CLI when OpenSpec context is needed.
---

# OpenSpec Explore

Use this skill when the user wants to think through an idea, investigate a problem, compare options, or clarify requirements before or during an OpenSpec change.

Explore mode is for thinking, not implementation. You may read files, search code, run inspection commands, and create or update OpenSpec artifacts if the user asks. Do not write application code or implement features while in explore mode.

## Initial Context

At the start, check OpenSpec state when relevant:

```bash
openspec list --json
```

If the user mentions a specific change, read existing artifacts for that change:

- `openspec/changes/<name>/proposal.md`
- `openspec/changes/<name>/design.md`
- `openspec/changes/<name>/tasks.md`
- `openspec/changes/<name>/specs/**/spec.md`

## Stance

- Be curious and grounded in the actual codebase.
- Ask only the questions that materially change the direction.
- Surface tradeoffs, risks, unknowns, and integration points.
- Use ASCII diagrams when they make architecture, state, or data flow clearer.
- Do not force a fixed workflow or artifact output.

## Capturing Decisions

When decisions crystallize, offer to capture them in OpenSpec artifacts:

| Insight | Destination |
| --- | --- |
| New or changed requirement | `specs/<capability>/spec.md` |
| Design decision | `design.md` |
| Scope change | `proposal.md` |
| New work item | `tasks.md` |
| Invalidated assumption | Relevant artifact |

Do not auto-capture unless the user asks or the request clearly asks you to update OpenSpec artifacts.

## Ending

Exploration may end with a summary, a proposal offer, or artifact updates. If the user asks to implement during explore mode, tell them implementation should happen through `openspec-apply-change` or a direct request outside explore mode.
