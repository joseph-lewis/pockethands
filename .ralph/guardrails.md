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

(Loop appends here. Initially empty.)

### G-008: Fix #4 smoke-test race condition discovered + patched on WSL (2026-05-23)
- **Trigger:** T-RP-J6.5 negative test (revert fix #5 → expect `failed_to_start` within 30s).
- **Failure:** The pre-patch smoke-test in `ralph_archive_and_advance.sh` did an early `break` on first sight of a live loop.lock PID. With fix #5 reverted on WSL, `_loop_inner.sh` survived setup ~6-8s before dying on the line-599 grep pipefail → the smoke-test's `kill -0` at i=4 declared SPAWN_OK=1, broke, never re-checked → state stayed `running` with a dead PID → fix #4's `failed_to_start` writer never fired → silent death undetected.
- **Root cause:** Platform-sensitive race. Mac Bash 3.2 starts subshells fast enough that the driver dies <2s and the smoke-test correctly catches it; WSL Bash 5 starts slower and the driver lives long enough to be sighted briefly. The early-break design assumed near-instant death of a doomed driver.
- **Fix:** Hardened smoke-test in `ralph_archive_and_advance.sh` — runner.log-content keeps the early-break (strong signal), but live-PID-only is provisional (`SAW_LIVE_PID` flag) with an end-of-window re-validation requiring PID-still-alive at the end of 30s. Applied to BOTH upstream Mac (`~/.cursor/skills/ralph/scripts/ralph_archive_and_advance.sh`) and the WSL deploy (`/home/claude/openhands-ralph/bin/ralph_archive_and_advance.sh`).
- **Rule going forward:** When a smoke-test "polls until success then breaks", treat early-break as racy on slower-startup platforms. Prefer end-of-window confirmation OR require N consecutive successful checks. V-12 install-script grep-checks must add a marker for `PID was alive briefly but died` to lock in this hardening (follow-up task; not in J6.5 scope). Audit: `docs/audits/T-RP-J6.5-2026-05-23.md`.
