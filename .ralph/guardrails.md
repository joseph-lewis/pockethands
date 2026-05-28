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

### [2026-05-28 11:52] Pre-existing gitlab_oauth isolation test fails under .venv-ralph (py3.14)
- **Trigger:** Running `pytest tests/gitlab_oauth/` in `.venv-ralph` (which HAS fastapi, unlike the bare Mac python prior iters used) to sanity-check a new file.
- **Failure:** `test_linked_providers_isolation.py::test_full_audit_link_a_link_b_get_each_delete_a_get_b` → FileNotFoundError on `users/github:222/provider_tokens.json`. 1 failed, 322 passed.
- **Root cause:** PRE-EXISTING — reproduces identically with the new file removed; a T-GL (already-shipped PRD) router test, un-skipped because fastapi is present. NOT caused by login-with-either work.
- **Rule going forward:** Do NOT treat as a regression of YOUR change — verify by re-running with your file moved aside. Out-of-scope for this PRD; closing T-LE-X2 DoD pass flags it as a separate follow-up, never block on it.

### [2026-05-28 21:16] OAuth LOGIN callbacks return a 200 interstitial, NOT a 302 (commit 6f7a275)
- **Trigger:** T-LE-X2 DoD verification ran `pytest tests/auth_aliases/` and found 6 failed (89 passed) on `assert resp.status_code == 302`.
- **Failure:** github_callback / gitlab_login_callback now return `HTMLResponse(200)` (the `_render_oauth_success` interstitial), not `RedirectResponse(302)`. The deeplink that used to be the `Location` header is now in the page body's `<meta http-equiv="refresh" content="0;url=…">` (HTML-attr-escaped, so `&`→`&amp;`).
- **Root cause:** out-of-band fix `6f7a275` (Joseph's Android-Chrome orphaned-tab fix) changed the contract; it added `oauth_hardening/test_success_interstitial.py` but did not update the older sibling tests that still asserted 302.
- **Rule going forward:** For LOGIN-callback tests, assert `200` and extract the token via `re.search(r'<meta\s+http-equiv="refresh"\s+content="0;url=([^"]+)"', body)` → `html.unescape(...)` → `parse_qs`. LINK callbacks deliberately stay `302` (interstitial fix excluded them) — keep asserting 302 there. `oauth_hardening` (T-OH) has the same staleness in 2 tests + a missing `python-multipart` dep; both filed in `docs/follow_ups.md`, out of this PRD's scope.
