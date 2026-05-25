---
name: ralph-progress
type: knowledge
triggers: ["/ralph-progress", "morning report", "ralph report", "ralph results", "ralph summary", "how did ralph go", "how is ralph going", "is ralph done", "what did ralph do overnight", "what happened overnight", "anything need my attention", "any questions from ralph"]
agent: CodeActAgent
---

# Ralph Progress — Morning Report

The user wants a rich report on the Ralph loop. Mirrors the Cursor `ralph-progress`
skill (~/.cursor/skills/ralph-progress/SKILL.md).

## What to do

1. Call `ralph_progress()` MCP tool.
2. If response is `{"error": "no_loop"}` → tell user "No Ralph loop on this project — start one with `/ralph`."
3. Render the JSON as a structured markdown report with these sections (in order):
   - **Header** — project, branch, runner kind, started/last-active, current state (use 🟢/🟡/🔴 emoji per state)
   - **🔴 Attention items** (PIN AT TOP if non-empty) — items needing human action
   - **Progress** — `{tasks_done}/{tasks_total}` tasks ✓, `{iters_run}` iters, last outcome
   - **Recent activity** — last 5 iters as a bulleted list
   - **Questions raised** — for each: question, oracle answer, oracle confidence, sentinel verdict (if any)
   - **Failed iters** — iter#, task, lesson learned
   - **Hangs detected** — iter#, killed_at, last pane excerpt
   - **Sentinel reviews** — counts of critical/warning/info per iter
   - **Commits** — `git log --oneline` style, last 20
4. After the report, suggest next steps:
   - Still running → "ETA ~Xm — I'll re-check on `/ralph-progress`. Use `/ralph-stream` to watch the current iter."
   - Done, all clean → "✅ All tasks complete, here's what got built. Review on branch `<branch>`."
   - Done with issues → walk through each attention item, ask user to confirm/fix.

## What NOT to do

- Don't call `ralph_status()` instead — that returns lightweight JSON without the report.
- Don't stop the loop, start a new one, or answer pending questions. Those have their own commands.
- Don't paraphrase oracle answers — quote them verbatim in code blocks so the user can audit.
