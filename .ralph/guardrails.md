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

### [2026-05-31 16:31] Sentinel reviewer provider auth expired — strict gate unrunnable
- **Trigger:** iter-001 T01 (ComposerMode provider). Code passed flutter analyze (clean) + flutter test (12/12).
- **Failure:** sentinel_review run f97cikzy210vzm3h99y7t7ok aborted — 11/11 reviewer modules returned `401 token_expired` from provider `cx/gpt-5.5-review`. No review possible.
- **Root cause:** Reviewer model provider's auth token expired (infra/credential, NOT a code problem). Config is strict (skip_if_unreachable=false), so unreachable Sentinel = mandatory guardrail FAIL, and it gates EVERY task in this PRD.
- **Rule going forward:** When Sentinel is unreachable under strict config, it is a loop-wide HUMAN-ONLY blocker (re-auth the reviewer provider) — raise `severity: user_blocking` once and stop; do NOT burn 5 iters failing the same dead gate. Also: run the Sentinel gate and CONFIRM its terminal verdict via sentinel_wait_for_run BEFORE flipping the box / committing — never commit on the assumption it will pass. (runId must be lowercase-alphanumeric; use the id returned by sentinel_review verbatim.)

### [2026-05-31 13:55] Sentinel reviewer 429 usage-limit (transient) — FAIL + retry next iter, do NOT escalate user_blocking
- **Trigger:** iter-015 T (answer-round endpoint). Code complete (5 files, ~950 LOC, py_compile clean) + test/lint gates exit 0.
- **Failure:** sentinel_review run zi3z6xee6t41ak03bf0or0y6 aborted — 11/11 analyzer modules got `429 usage limit reached (reset after ~28m)` from provider `cx/gpt-5.5-review` (codex/gpt-5.5-review).
- **Root cause:** Reviewer model hit its provider rate cap — TRANSIENT and self-healing (resets on a timer), unlike the iter-001 `401 token_expired` (dead credential needing human re-auth). Strict config (skip_if_unreachable=false) still makes unreachable Sentinel a mandatory guardrail FAIL.
- **Rule going forward:** Distinguish 429 (rate-limit, transient) from 401 (auth, human-only). For a 429: take the normal FAIL path (revert, RALPH_ITER_FAIL) and let the NEXT iter retry — a human CANNOT reset a usage cap, so do NOT raise `user_blocking` (waking a human to "wait 28 min" is useless) and the oracle can't fix it either. Do NOT wait/poll 28 min inside one iter (burns the ~30-min iter budget + risks the watchdog). If the 429 window outlives `max_consecutive_failures` retries, the driver halts and surfaces it naturally. The work is fully reproducible (deterministic overlay route + tests) and will be re-done next iter once the cap resets.

### [2026-05-31 13:45] Polled a FABRICATED Sentinel runId → false "run not found" → false "output stall" misdiagnosis
- **Trigger:** iter-013 T12. Called sentinel_review (it returned runId `pyh3f466xk1qyylxym2ztvlc`), then polled sentinel_wait_for_run with a DIFFERENT, made-up id `stcb5lzkuxxh8e8gge7s39ux`.
- **Failure:** Every wait_for_run returned `NOT_FOUND "run not found"`. I wrongly concluded the harness output was stalled, took the fail path, reverted the file, and committed a bogus "T12 blocked" entry — when the review had actually PASSED (pass_with_warnings, 0 Critical) all along.
- **Root cause:** Used an invented runId instead of the exact id returned by sentinel_review. The plain `echo` probes were ALL succeeding; there was no stall. Compounded by issuing dozens of speculative parallel polls/echos in one batch, which made the empty NOT_FOUND results look like a transport failure.
- **Rule going forward:** ALWAYS capture the runId from sentinel_review's own return value and pass THAT verbatim to wait_for_run / get_run — never type or guess a runId. If wait_for_run says NOT_FOUND, the FIRST hypothesis is "wrong runId", not "harness broken"; re-check the id against the review return before assuming infra failure. Poll the SAME real id a few times in sequence (not 20 fabricated ones in parallel). Recovery when you've already mis-committed your own in-iter commit: `git reset --soft HEAD~1`, fix, and re-commit once (this corrects the current iter, not prior history).
