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

### [2026-05-26 08:30] Marionette/flutter harness reset on every E2E iter
- **Trigger:** an iter is about to call `marionette.connect` or any marionette tool.
- **Failure mode prevented:** stale VM URI in `/tmp/marionette_vm_uri.txt` from a prior iter, hot-reload churn, or a hung debug session causing `marionette.connect` to block indefinitely (observed iters 5-7 on 2026-05-26 — three consecutive 30-min hangs on the SAME harness-only re-verify task).
- **Rule going forward:** At the TOP of every E2E iter that will use Marionette (T2.* through T12 in the E2E QA Sweep PRD):
  1. `pkill -9 -f 'flutter run' || true` — cold-stop any prior debug session
  2. `rm -f /tmp/marionette_vm_uri.txt` — clear any stale URI
  3. `nohup bash pockethands/scripts/run_flutter_debug.sh > .ralph/iterations/iter-NNN/flutter-debug.log 2>&1 &`
  4. Poll `/tmp/marionette_vm_uri.txt` every 5s for up to 120s — if still empty, raise `oracle_can_answer` with the flutter-debug.log tail
  5. Wrap `marionette.connect(<uri>)` with a hard 30s self-imposed timeout (use `timeout 30 ...` or self-check elapsed). On timeout, log + restart from step 1 ONCE; on second timeout raise `oracle_can_answer` with `pane.log` + flutter-debug.log
- Do all 5 steps BEFORE any tap/nav/screenshot work.
- The runner now produces `.ralph/iterations/iter-NNN/pane.log` (side-channel pane dump every 30s) so you can forensically inspect what Claude was doing during any hang. Reference it instead of guessing.

### [2026-05-26 08:30] Runner pane.log is the source of truth on hangs
- **Trigger:** investigating any iter that hung, timed out, or produced sparse `agent.log`.
- **Failure mode prevented:** wasting iters guessing at root cause from runner-only diagnostics.
- **Rule going forward:** before raising an `oracle_can_answer` question about a hang, read the last 200 lines of `.ralph/iterations/iter-NNN/pane.log` — it captures the actual Claude TUI contents every 30s. The `agent.log` only contains runner-script diagnostics and the final pane snapshot; `pane.log` is the time-series view. Both files are in the same iter directory.
