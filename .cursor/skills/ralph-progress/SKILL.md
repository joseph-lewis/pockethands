---
name: ralph-progress
description: Morning-after report for an autonomous Ralph loop. Shows current status, tasks done/remaining, every question + oracle answer, failed iters with reasons, hangs, Sentinel verdicts, and any items that still need human attention. The user typically wakes up after an overnight Ralph run and asks "how did it go", "is ralph done", "what did ralph do overnight", "ralph status", "/ralph-progress", "ralph results", "ralph report", "did ralph finish", or just "morning report". This skill reads `.ralph/` state files and synthesizes them into a single human-readable summary. Read-only, never modifies anything. Works with both runner kinds (claude-tmux + python).
---

# Ralph Progress — Morning Report

After an overnight Ralph loop, this skill answers in one shot:

- Is the loop still running, finished, or stopped?
- How many tasks got done?
- What's left?
- What questions came up overnight, and how were they answered?
- Did anything fail?
- Anything needing human attention?

## When to use

Triggers (any of these → run this skill):

- "/ralph-progress", "/ralph-status" (skill commands)
- "ralph status", "ralph progress", "how is ralph going", "is ralph done"
- "morning report", "ralph report", "ralph results"
- "what did ralph do overnight", "what happened overnight"
- "anything need my attention", "any questions from ralph"
- "ralph summary"

## Workflow

1. **Find the project.** Default = current `$PWD` or nearest ancestor with `.ralph/`.
   - If user mentions a specific project name, search `~/src/Projects/` for matching `.ralph/` dirs.
2. **Run the report script** — `bash ~/.cursor/skills/ralph-progress/scripts/report.sh --project-root <path>`.
3. **Print the report** to the user, formatted nicely. Highlight any 🔴 items that need attention.
4. **Suggest next steps**:
   - If loop is still running → status command + ETA estimate
   - If loop is done with no issues → "✅ all clean, here's what got built (commits…)"
   - If loop is done with issues → walk through each: "this question was raised and the oracle answered X — confirm if you agree", "this iter failed because Y — agent learned this lesson in guardrails.md"

## What the report shows

| Section | Content |
|---|---|
| Header | Project name, branch, runner kind, started/last-active time, current state |
| Progress | Tasks done / total, iters run, last iter outcome |
| Loop status | Running (pid alive)? Stopped (`.ralph/STOP` touched)? Completed? Blocked? |
| Recent activity | Last 5 iter outcomes from runner.log |
| Questions raised | For each: question, oracle answer, sentinel verdict (if any), iter# |
| Failed iters | iter#, task it was trying, lesson appended to guardrails.md |
| Hangs detected | iter#, time, what was happening |
| Sentinel reviews | If `sentinel.enabled`, count of critical/warning/info findings per iter |
| Commits | `git log --oneline ralph/<branch>` — last 20 commits |
| Attention items | 🔴 anything that still needs human action (rare with oracle, but possible: low-confidence oracle answers, BLOCKED status, mid-loop stop) |

## What the skill does NOT do

- Does not stop the loop (use `/ralph-stop`)
- Does not start a new loop (use `/ralph`)
- Does not modify any `.ralph/` files (read-only)
- Does not answer pending questions (the oracle does that autonomously during the loop)
