# Ralph Guardrails — Hard-Won Lessons

> This file is the loop's long-term memory. Every iteration reads it BEFORE picking a task.
> When a guardrail check fails or a bug is introduced, the loop appends a SHORT lesson here.
> Future iterations see these lessons in their fresh context and avoid repeating mistakes.

## Format for new entries

```
### [YYYY-MM-DD HH:MM] <one-line title>
- **Trigger:** what the agent was trying to do
- **Failure:** what broke (1-2 lines, paste the error if short)
- **Root cause:** the actual reason
- **Rule going forward:** the imperative to follow next time
```

## Universal rules (always-on)

- Never commit secrets, API keys, .env files, or credentials.
- Never delete a tracker checkbox to "skip" a task. If a task is wrong, escalate it in `journal.md` and stop the loop.
- Never edit `.ralph/prd.md` (it's the spec — read-only to the loop).
- Never run on a branch that isn't `ralph/*`. Check `git branch --show-current` first.
- Always run the configured test command before checking a box. No exceptions.
- Always run the configured lint command before checking a box. No exceptions.
- If a guardrail fails twice in a row on the same task, append a lesson AND stop the loop (the loop driver enforces this via `max_consecutive_failures`).
- Prefer reverting failing changes over committing partial work. Clean working tree at iter end.

## Project-specific rules

### [2026-05-18 21:46] M1 server-ops tasks are out-of-band
- **Trigger:** Loop picking `Install Docker in WSL…` or any other M1 (tasks 1–11) item.
- **Failure:** None — the Flutter sandbox cannot SSH to the WSL host, configure systemd/nginx, create a GitHub OAuth App, or manually verify two-browser isolation. PRD §11 hands the agent a started server.
- **Root cause:** PRD §3/§8 are written as human-operator instructions; only M2+ (Flutter scaffold onward) is in-scope for the loop.
- **Rule going forward:** Treat any M1-style server-ops checkbox as already done. The Flutter loop's tracker scope starts at `flutter create pockethands` (M2) and ends at the M8 TestFlight build. If a server-side patch is needed (e.g. PRD §5.1 / §5.2 / §5.3), raise a question — do NOT attempt it from this repo.
