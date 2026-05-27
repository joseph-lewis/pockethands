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

### [2026-05-27 21:50] STANDING RULE — never halt on emulator/E2E/sign-in/manual-test gaps

- **Trigger:** Ralph is about to write a `user_blocking` question because a task asks for live-emulator screenshots, a GitHub OAuth sign-in, ADB taps, multi-account isolation tests, or any other "human runs E2E" deliverable.
- **Failure mode this prevents:** the 2026-05-27 NAV_OVERHAUL T-NV-T1 halt — the loop stopped overnight on a Phase 7 "(deferrable)" task because the emulator boots into a GitHub OAuth wall the loop can't clear. Resolved by marking the task `[SATISFIED-BY-FALLBACK]` per AC-17. We do NOT want any future PRD to halt for the same reason.
- **Rule going forward (Joseph's standing E2E policy, 2026-05-27):**
  1. **Ralph never runs `flutter install` on an emulator, never executes ADB taps, never drives Marionette against a live app, never signs into GitHub OAuth, never tests against multiple real user accounts.** Code + curl smoke + unit tests + `flutter build apk` (build-only) + golden tests + widget tests are the ONLY runtime checks Ralph performs.
  2. **If a tracker task asks for emulator screenshots, an installed APK walkthrough, a live OAuth sign-in, or a multi-user concurrent run** → mark it `[DEFERRED — Joseph runs E2E]` with a one-line rationale, write the manual checklist to `docs/test-reports/<date>-<topic>-joseph-e2e-script.md` for Joseph, and move on. Do NOT raise a question. Do NOT halt the loop.
  3. **If a PRD acceptance criterion (AC-*) explicitly allows a "build-time visual review by-user post-deploy" / "screenshot-DEFERRED" / "if no emulator available" fallback** → take that fallback path automatically. The PRD author already pre-authorized it. Do NOT ask the oracle to confirm — the PRD IS the confirmation.
  4. **Only raise `user_blocking` for genuinely human-only NON-test blockers** — e.g. Joseph must paste a secret (T-C0 pattern), Joseph must register an OAuth client app (the LLM_PROFILES Anthropic Console flow is already flag-gated so Ralph ships code without it), Joseph must approve a destructive migration on the live server, etc. NEVER for "I cannot complete this test myself."
  5. **Skip-forward policy stands:** if the first unchecked task is emulator/E2E-blocked but later tasks are independent + runnable, skip forward past the blocked task with `[DEFERRED — Joseph runs E2E]` and pick up the next runnable one. The 2026-05-27 NAV_OVERHAUL T-NV-T3 iter-021/022/023 cycle is the canonical example of how to do this cleanly.
- **Why this is safe:** every queued PRD (MCP_PRIVACY_AND_ISOLATION, FIRST_RUN_AND_DISCOVERY, REMOVE_COMMUNITY_AND_RECOMMENDED, LLM_PROFILES_OVERHAUL, RALPH_MULTI_MODEL_RUNNER, SENTINEL_MULTI_TENANT) already has an explicit "Ralph: NO emulator install + walkthrough" + "write the script for Joseph" + "mark `[DEFERRED — Joseph runs E2E]`" clause. The PRD authors agree with this rule; this guardrail just ensures the loop doesn't second-guess them at 3am.
