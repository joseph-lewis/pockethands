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

### [2026-05-27 04:15] Never run flutter in the foreground from an iter
- **Trigger:** Launching the Flutter debug session for the §2.1 Preconditions task.
- **Failure:** `bash scripts/run_flutter_debug.sh` in the foreground never returns (the script blocks by design to keep flutter alive) → iter killed at the 1800s total-timeout. (Prior run, iter-1.)
- **Root cause:** Wrong-but-busy path; an attached `flutter run --debug` never exits.
- **Rule going forward:** Launch detached — `nohup bash scripts/run_flutter_debug.sh > .ralph/iterations/<iter>/flutter-debug.log 2>&1 & disown` (macOS has NO `setsid`). Then poll `/tmp/marionette_vm_uri.txt` in bounded chunks; the detached build survives the iter, so a cold build straddling budget is fine — exit clean and let the next iter re-check.

### [2026-05-27 04:15] Never call marionette.connect against an unverified VM service
- **Trigger:** Attaching Marionette for the §2.1 Preconditions task.
- **Failure:** `marionette.connect()` hung 30+ min with NO internal timeout (can't be cancelled from inside) → whole iter lost. (Prior run, iters 1–2, auto-skipped once.)
- **Root cause:** Target was messy — orphaned DDS + port/token mismatch (`:50794` vs file's `:50800`), and the app was backgrounded behind the OAuth Chrome Custom Tab so its isolate didn't answer the handshake.
- **Rule going forward:** BEFORE connect: `pkill -f run_flutter_debug.sh; pkill -f 'flutter run'; pkill -f 'dart development-service'` (NEVER the emulator — §2.4), clear the URI file, relaunch ONE detached flutter, then verify: (a) `/tmp/marionette_vm_uri.txt` holds ONE well-formed `ws://`; (b) `curl --max-time 10` of `.../getVM` shows a live non-paused Flutter isolate; (c) `dumpsys window | grep mCurrentFocus` is the `com.jeltechsolutions.pockethands` app, NOT Chrome. Then connect ONCE; if it doesn't return, STOP per §2.5 — do not retry-loop.
- **Side note:** `run_flutter_debug.sh` writes a MALFORMED URI with literal backslashes (`ws:\/\/...`). Normalize with `tr -d '\\'` before curl/connect. (Optional later fix to the script's substitution; out of scope for QA tasks.)

### [2026-05-27 05:30] Never attempt the whole §4 18-screen walk in one iter
- **Trigger:** Picking up "All 18 screens in §4 visited; each has a screenshot saved."
- **Failure:** Two total_timeouts (iters 3–4 prior run, both 1800s) — the model was actively working the whole time, not frozen; the work simply does not fit one budget.
- **Root cause:** §5 demands a per-screen loop (snapshot → enumerate every interactive widget → tap each → re-snapshot → screenshot routes → dismiss dialogs) × 18 screens. Far too heavy for 1800s.
- **Rule going forward:** Walk ≤4–5 screens per iter (fewer when a screen has a network round-trip, e.g. the chat smoke prompt). Build the report incrementally per §7. The monolithic line is split into 4 BATCH sub-rows (oracle Q-20260526T165239Z) — do ONE batch per iter; if a batch still total-timeouts, split THAT batch further (2–3 screens) rather than re-attempting it whole.
