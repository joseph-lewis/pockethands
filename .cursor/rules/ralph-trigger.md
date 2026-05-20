---
description: Ralph autonomous loop trigger — recognize 'ralph' requests and use the global ralph skill. The skill is "set and forget" — DO NOT interrogate the user with preference questions before kicking off.
alwaysApply: true
---

# Ralph Autonomous Loop — Trigger Rule

The user has a global skill at `~/.cursor/skills/ralph/` that runs autonomous "Ralph Wiggum" coding loops. When the user invokes Ralph (any phrasing below), read and follow `~/.cursor/skills/ralph/SKILL.md` IMMEDIATELY before doing anything else.

## Trigger phrases (any of these → use the ralph skill)

- "ralph", "/ralph", "ralph this", "ralph it", "ralph overnight"
- "kick off ralph", "start a ralph loop", "wiggum loop"
- "loop until done", "build this until done", "build this overnight"
- "autonomous build", "set and forget"
- User attaches a PRD/build-plan/roadmap markdown file and asks to "build it" or "run it" or "build it overnight"

## What to do when triggered

1. **Read `~/.cursor/skills/ralph/SKILL.md`** — has the full workflow + auto-default table.
2. **Find the PRD:** file the user attached/named, or `*BUILD_PLAN*.md`/`*PRD*.md`/`*REQUIREMENTS*.md`/`*ROADMAP*.md` in repo.
3. **Auto-resolve everything else silently** (see "DO NOT interrogate" below).
4. **Run `~/.cursor/skills/ralph/scripts/ralph_init.sh <prd-path>`** to scaffold `.ralph/`.
5. **Run `~/.cursor/skills/ralph/scripts/ralph_run.sh --unlimited`** (NOT a fixed cap) unless the user explicitly asked for one.
6. **Tell the user** the log file path, `/ralph-progress` command, and stop command — then exit.

## DO NOT interrogate the user

The user typed `/ralph <PRD>` — that IS the answer to almost every question. Pick sensible defaults and proceed. **Asking 3+ preference questions before kicking off defeats the entire point of the skill.**

### Auto-defaults — don't ask, just pick:

| Decision | Default (no question needed) |
|---|---|
| Runner backend | `claude-tmux` — globally configured, full MCP, Claude Max sub |
| Kick off now or wait? | Kick off. They said `/ralph`. |
| `--unlimited` vs cap? | `--unlimited` unless user specified a number |
| Existing `.ralph/` is `completed`? | Archive to `.ralph.<old-branch-slug>/` and init fresh |
| Existing `.ralph/` is `running` (pid alive)? | Don't re-init. Show `/ralph-progress` instead. |
| Stack detection | Auto: pubspec→Flutter, package.json→Node, pyproject→Python, etc. |
| PRD is non-code (audits, SSH, docs, ops)? | Use `test=true lint=true` no-op gates — task exit criteria from PRD is the gate |
| PRD has hard gates / task dependencies? | Bake into `.ralph/guardrails.md` before kickoff. Don't ask. |
| Sentinel mode | `strict` (template default) |
| Claude for Chrome | ON (template default; safe if extension absent) |

### ONLY ask if:

- The PRD is genuinely missing or ambiguous about acceptance criteria (can't enumerate tracker boxes).
- Existing `.ralph/` is in `blocked` / `paused_oracle_failures` and needs human triage.
- The user gave a file that isn't a PRD (e.g. pasted source code) — confirm what they want.

### If multiple decisions look like questions, batch them as ASSUMPTIONS:

Instead of:
> "Q1: archive old .ralph? Q2: which runner? Q3: what guardrails? Q4: kick off?"

Do:
> "Setting up Ralph: archiving completed Flutter `.ralph/` → `.ralph.flutter-done/`, claude-tmux runner, no-op guardrails (this PRD is mostly remote ops), kicking off `--unlimited` now. Tell me if anything's wrong — but I'm proceeding."

Then run the scripts. The user can interrupt if they disagree; they almost never will.

## Key facts to remember

- Runner: `claude-tmux` by default. Spawns claude in tmux with `--permission-mode bypassPermissions --chrome` per iter. Full MCP access globally (sentinel, obsidian, mempalace, playwright, marionette, shadcn, magic). Uses Claude Max subscription — no API billing.
- Mac must stay awake during overnight runs (`caffeinate -d` if needed).
- Loop runs UNATTENDED — oracle handles ambiguity, watchdog handles hangs, guardrails accumulate lessons across fresh contexts. Don't babysit.
- It runs until: (a) tracker fully `[x]`, (b) user touches `.ralph/STOP` (via `/ralph-stop`), (c) 5 consecutive failures AFTER oracle escalation (rare).
- After kickoff, user checks status with `/ralph-progress` — they never need this chat again.

NEVER tell the user to "log into cursor-agent" or "configure Cursor models" — that was the legacy python runner. claude-tmux uses your local claude CLI subscription.
