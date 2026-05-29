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

### [SEED — owner: Joseph] STANDING RULE — never halt on emulator/E2E/sign-in/manual-test gaps

This rule was promoted to the seed template on 2026-05-27 after the
NAV_OVERHAUL T-NV-T1 overnight halt (emulator boots into a GitHub OAuth
wall the unattended loop cannot clear). If your project does NOT involve
a Flutter mobile app or any other "human-only sign-in / real-device test"
deliverable, this rule is dormant and harmless — leave it in place.

- **Trigger:** Ralph is about to write a `user_blocking` question because a task asks for live-emulator screenshots, a GitHub OAuth sign-in, ADB taps, multi-account isolation tests, or any other "human runs E2E" deliverable.
- **Rule going forward (Joseph's standing E2E policy):**
  1. **Ralph never runs `flutter install` on an emulator, never executes ADB taps, never drives Marionette against a live app, never signs into GitHub OAuth, never tests against multiple real user accounts.** Code + curl smoke + unit tests + `flutter build apk` (build-only) + golden tests + widget tests are the ONLY runtime checks Ralph performs.
  2. **If a tracker task asks for emulator screenshots, an installed APK walkthrough, a live OAuth sign-in, or a multi-user concurrent run** → mark it `[DEFERRED — Joseph runs E2E]` with a one-line rationale, write the manual checklist to `docs/test-reports/<date>-<topic>-joseph-e2e-script.md` for Joseph, and move on. Do NOT raise a question. Do NOT halt the loop.
  3. **If a PRD acceptance criterion explicitly allows a "build-time visual review by-user post-deploy" / "screenshot-DEFERRED" / "if no emulator available" fallback** → take that fallback path automatically. The PRD author already pre-authorized it.
  4. **Only raise `user_blocking` for genuinely human-only NON-test blockers** — e.g. Joseph must paste a secret, register an OAuth client app, approve a destructive migration on the live server. NEVER for "I cannot complete this test myself."
  5. **Skip-forward policy stands:** if the first unchecked task is emulator/E2E-blocked but later tasks are independent + runnable, skip forward past the blocked task with `[DEFERRED — Joseph runs E2E]` and pick up the next runnable one.

### [SEED — owner: Joseph] PROJECT RULES for POCKETHANDS_UX_BUGFIX_BATCH_2026-05-29 PRD

- **Never edit backend Python on the Mac live tree.** ALL backend changes go ONLY into `.pockethands-patches/v0/openhands/...` overlay files (and overlay tests under `.pockethands-patches/v0/tests/...`). The overlay IS the source of truth. Tasks T-2, T-3a, T-6, T-8, T-9, T-11 touch the backend — overlay only.
- **Per-user isolation is non-negotiable (AGENTS.md rule 3).** T-2, T-7v, T-8, T-9 are isolation-sensitive. Any cross-user leak is a CRITICAL security bug — fix it + add an isolation pytest + flag loudly in journal. Do NOT widen `OPENHANDS_ALLOWED_GITHUB_LOGINS` past `joseph-lewis`.
- **Flutter commands run from `pockethands/`** — test=`cd pockethands && flutter test`, lint=`cd pockethands && flutter analyze`. Overlay Python tasks ALSO run the relevant `pytest` under the touched overlay dir before checking the box.
- **8h-stale caveat:** the fresh-install test predates the v22 deploy. For every task, FIRST verify whether current code already does the right thing; if so, mark `already-correct (verified <date>)` with evidence and skip — do NOT "fix" working code.
- **Branding:** product is "PocketHands", hosted by us. Never say "self-hosted" / "OpenHands" in rendered UX copy (main.dart license attribution is the ONE exception). Never introduce subscription/billing wording.
- **Do flutter-only/low-risk tasks first** (T-1, T-7, T-12, T-4, T-10, T-3b, T-5) so the morning test has wins even if backend tasks stall. Backend+overlay tasks (T-3a, T-6, T-11, T-2, T-8, T-9) after.
- **Live deploy is OPTIONAL & by-judgment:** overlay edits + tests are the deliverable. If a change must be LIVE for Joseph's morning test, follow the v22 deploy mechanism (runbook §2.5 / `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md`), snapshot env files first. If a live deploy is risky/uncertain, ship overlay+tests and leave a clear "deploy me" journal note — do NOT half-apply a live change.
- **Journal a verdict per task** (already-correct / fixed-flutter / fixed-flutter+overlay / partial-followup / isolation-verdict) so the morning `/ralph-progress` is precise.
