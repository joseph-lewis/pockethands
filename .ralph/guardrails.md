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

(Loop appends here. Below is a seed rule that survives queue advances — DO NOT delete.)

### [SEED — owner: Joseph] STANDING RULE — E2E is ALLOWED; only DEFER human-credential steps in UNATTENDED runs

**Revised 2026-05-30 by Joseph.** The original 2026-05-27 version (after the
NAV_OVERHAUL overnight halt) was an absolute ban on emulator/Marionette/ADB.
That was too broad — it blocked legitimate E2E testing. Ralph (and the AI
inside it) is FULLY CAPABLE of booting emulators, running `flutter run`,
driving Marionette, executing ADB taps, and taking screenshots, and is now
EXPLICITLY ALLOWED to do all of that. The ONLY thing that is ever human-only
is entering credentials / pressing "Authorize" on a real OAuth provider page.

#### What Ralph IS allowed to do (always)
- Boot an Android emulator / AVD (`flutter emulators --launch`, `emulator @avd`).
- `flutter run` the app, capture the VM service URI, and `marionette connect`.
- Drive the live app via Marionette: `getScreenDescription`, `tap`, `enterText`,
  `scroll`, `takeScreenshot`, `pressBack`. Execute ADB taps/commands.
- Use Playwright to drive web surfaces (server web client, OAuth authorize pages —
  up to the point of credential entry).
- Take screenshots and write E2E test reports under `docs/test-reports/`.
- `flutter build apk`, unit/widget/golden tests, curl smoke — still valid too.

#### The ONLY human-only step: real OAuth credential entry
- Ralph must NOT type a real GitHub/GitLab username/password and must NOT press
  the provider's "Authorize" button. Everything BEFORE and AFTER that (verifying
  the sign-in screen has both buttons + real logos, navigating to the authorize
  page, verifying the post-redirect result) is Ralph's job.

#### Attended vs unattended (how to handle the OAuth halt)
- **Attended E2E run** (a human is present — e.g. a test-plan PRD with explicit
  HALT points, or the user said "I'm testing with you now"): at the OAuth gate,
  PAUSE and hand control to the human, wait for their "done", then RESUME and
  verify the result. This is normal flow, NOT a halt-with-question. Do the full
  E2E sweep around it.
- **Unattended overnight run** (no human present to clear an OAuth wall): if a task
  genuinely cannot proceed without a real OAuth sign-in, mark THAT step
  `[DEFERRED — needs human OAuth sign-in]`, write the manual checklist to
  `docs/test-reports/<date>-<topic>-joseph-e2e-script.md`, skip-forward to the
  next independent runnable task, and keep going. Do NOT halt the loop. Still do
  every emulator/Marionette/screenshot check that does NOT require the sign-in.

#### How to tell which mode you're in
- If the active PRD is a testing/E2E plan with HALT/handover points (e.g.
  `*_FULL_TEST_PLAN_*.md` / a §0.7-style handover), or it explicitly authorizes the
  agent to launch the emulator (e.g. a §0.2a-style "Bring up the app" section), you
  are in ATTENDED mode — do the full E2E, pausing only at the OAuth handover.
- Otherwise (a normal build PRD running overnight), treat real OAuth sign-in as the
  only deferred step per the unattended rule above.

#### Always
- Only raise `user_blocking` for genuinely human-only NON-test blockers — paste a
  secret, register an OAuth client app, approve a destructive live-server migration.
  NEVER raise it for "I can't run an emulator/Marionette myself" — you CAN, so do it.
- Skip-forward policy stands: if the first unchecked task is blocked ONLY on a real
  OAuth sign-in in an unattended run, skip past it and pick up the next runnable one.

### [2026-06-02 14:06] Runaway multi-spawn — concurrent iters share one git index
- **Trigger:** iter-001 implementing T1 (idle-sandbox reaper helper).
- **Failure:** 3 live tmux iterations (iter-001/002/003) ran at once on the SAME branch + working tree + git index; `.ralph/loop.lock` was DELETED at session start so iterations were not serialized. Two agents built the identical T1 (`ttl_sandbox_reaper.py` vs `sandbox_reaper.py`); both co-staged in the shared index; staged files mutated under me between consecutive git commands.
- **Root cause:** missing/stale loop.lock + watchdog respawn (see `watchdog-revive-*.log`) let the driver spawn overlapping iterations against one shared repo.
- **Rule going forward:** At iter start, verify exactly ONE live ralph iter owns this workspace (`tmux ls`, check `.ralph/loop.lock` PID is alive and matches you). If you detect another concurrent iter on the same branch/tree, do NOT commit (shared index = corruption/race) — revert only your own files, raise a `user_blocking` question, exit RALPH_QUESTION. Never run a broad `git checkout -- .` in a shared tree.
