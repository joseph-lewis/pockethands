---
name: goal
description: Per-chat objective tracker for Cursor sessions with token budgets. Use when the user says "set goal", "set objective", "track this goal", "/goal", "goal status", "pause goal", "resume goal", "complete goal", "what's my goal", "how many tokens used", "show goals", or wants to set a token/time budget on the current Cursor chat. The skill records the objective, tracks tokens spent and time elapsed per chat session (via Cursor's stop hook), warns when approaching the budget, and lets the user pause/resume/complete the goal. Lightweight session-scoped tracker — for autonomous overnight execution, use the /ralph skill instead. /goal stays IN Cursor with full access to MCPs, rules, skills, and Cursor's tools.
---

# Goal — In-Cursor Objective Tracker with Token Budgets

`/goal` lets you set an **objective** for the current Cursor chat and a **token budget** so you don't accidentally burn through your subscription on a side quest. The stop hook updates `tokens_used` and `time_used_seconds` after every turn; the agent surfaces budget status whenever you ask.

## When to use this skill vs /ralph

| Use `/goal` when | Use `/ralph` when |
|---|---|
| You're working IN Cursor, in chat | You want fully unattended overnight execution |
| You want MCPs, skills, rules, Cursor's tools | The job is a long task list (PRD-driven) |
| You want to cap spend per session | You don't care about token budgets, just "until done" |
| Short-to-medium tasks (1-3 hours) | Long autonomous runs (4+ hours, overnight) |
| You want to keep typing follow-ups | You want set-and-forget |

Both can coexist. `/goal` tracks the chat you're in; `/ralph` runs externally.

## When the user invokes /goal

The user typically says things like:
- "set goal: build the user auth flow with a budget of 50k tokens"
- "/goal start \"refactor the payments module\" --budget 100000"
- "goal status" / "where am I on tokens"
- "pause goal" / "resume goal" / "complete goal" / "abandon goal"
- "list my goals" / "show recent goals"

Translate that into a CLI call against `~/.cursor/skills/goal/scripts/cursor_goal.py`.

## Commands the agent can run

All commands write to `~/.cursor/goal/goals.sqlite`. They print human-readable status to stdout AND a JSON line on stderr (so other tooling can parse).

```bash
# Start a new goal for the CURRENT chat session
python3 ~/.cursor/skills/goal/scripts/cursor_goal.py start \
  --objective "<what you're trying to accomplish>" \
  --budget 50000 \
  [--time-budget 7200]      # optional, seconds

# Show status of the current chat's goal
python3 ~/.cursor/skills/goal/scripts/cursor_goal.py status

# Pause / resume / complete the current chat's goal
python3 ~/.cursor/skills/goal/scripts/cursor_goal.py pause
python3 ~/.cursor/skills/goal/scripts/cursor_goal.py resume
python3 ~/.cursor/skills/goal/scripts/cursor_goal.py complete

# List recent goals across all chats
python3 ~/.cursor/skills/goal/scripts/cursor_goal.py list --limit 10

# Add a manual token usage record (rare — stop hook does this automatically)
python3 ~/.cursor/skills/goal/scripts/cursor_goal.py log-tokens --tokens 1234

# Append an event note (e.g. "milestone reached: tests passing")
python3 ~/.cursor/skills/goal/scripts/cursor_goal.py event --note "milestone hit"
```

## How session_id is captured

Cursor's `sessionStart` hook calls `cursor_goal.py session-start-hook` which reads the chat's `session_id` from stdin and writes it to `~/.cursor/goal/sessions/<conversation_id>__<session_id>.json`. Subsequent `/goal` commands (run from the same chat) read the most-recent session file to find the matching goal.

Cursor's `stop` hook (fires after every agent turn) calls `cursor_goal.py stop-hook` which reads the turn's `tokens_used_in_turn` and adds it to the goal's running total. If `tokens_used >= token_budget` it returns a `followup_message` warning the agent (which surfaces to you).

## What the agent should do when /goal is invoked

1. **Identify the verb** — start / status / pause / resume / complete / list / log / event.
2. **Run the matching CLI command** via the Shell tool.
3. **Print the human-readable output verbatim** (it's already formatted for the user).
4. **If starting a goal, confirm the budget** — e.g. "Set objective 'X' with budget 50,000 tokens. Currently at 0/50,000."
5. **If status shows >75% budget used** — gently surface that the user is approaching their cap.
6. **If status shows status=budget_limited** — surface clearly that the goal hit its cap and recommend either bumping the budget (start a new goal with higher cap) or completing/abandoning it.

## What the agent should NOT do

- Don't manually edit `~/.cursor/goal/goals.sqlite` — always go through the CLI.
- Don't run `/goal` commands without being asked (it's user-driven, not proactive).
- Don't conflate `/goal` with `/ralph` — they're different tools.

## Database

- Location: `~/.cursor/goal/goals.sqlite`
- Schema: tables `goals` (one per chat session, unique by `session_id`) and `events` (audit log).
- Existing data is preserved.

## Hooks

- `~/.cursor/hooks/goal-session-start.sh` — captures `session_id` on chat start
- `~/.cursor/hooks/goal-stop.sh` — updates `tokens_used` / `time_used_seconds` after every turn

Both are registered in `~/.cursor/hooks.json`.
