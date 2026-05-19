---
description: Trigger rule for the ralph-progress morning report skill. Recognize requests to check on a running or finished Ralph loop.
alwaysApply: true
---

# Ralph Progress — Trigger Rule

The user has a global skill at `~/.cursor/skills/ralph-progress/` that produces a one-shot morning report for an autonomous Ralph loop. When the user asks any of the variants below, read and follow `~/.cursor/skills/ralph-progress/SKILL.md`.

## Trigger phrases

- "/ralph-progress", "/ralph-status", "/ralph-report"
- "ralph status", "ralph progress", "is ralph done", "is ralph still running"
- "how did ralph go", "what did ralph do overnight", "morning report"
- "ralph results", "ralph summary"
- "anything from ralph need my attention", "any questions from ralph"
- "did ralph finish", "did ralph complete"

## What to do when triggered

1. Read `~/.cursor/skills/ralph-progress/SKILL.md` for full workflow.
2. Find the project: default = current `$PWD` or nearest `.ralph/` ancestor. If the user mentions a specific project, search `~/src/Projects/`.
3. Run `bash ~/.cursor/skills/ralph-progress/scripts/report.sh --project-root <path>` and capture stdout.
4. Print the report verbatim to the user, then add a 2-3 sentence human summary at the top focusing on whatever is most relevant ("✅ done, X tasks shipped" / "still running, on iter N of about M" / "🔴 loop blocked, here's why").
5. If "Items needing attention" section had anything, walk through them one by one and tell the user what to do.

## Key facts

- This is READ-ONLY. Never modify `.ralph/` files.
- Don't start or stop loops from this skill. Use `/ralph` (start) and `/ralph-stop` (stop).
- If `pending_questions > 0` AND `loop_alive == 0`, the loop crashed mid-question — alert the user, suggest manual oracle invocation.
- Low-confidence oracle answers should be highlighted as 🔴 — the agent's best guess may have been wrong.
