# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Preconditions (§2.1) all ✓ at start — emulator booted, flutter debug running, Marionette MCP attached.
- [x] T2.a.0 — Test-harness re-verify (no tap, no nav): confirm `/tmp/marionette_vm_uri.txt` exists AND `marionette.connect(<uri>)` succeeds AND `get_interactive_elements` returns ≥1 widget. If any check fails: `pkill -9 -f 'flutter run'`, then `nohup bash pockethands/scripts/run_flutter_debug.sh > .ralph/iterations/iter-NNN/flutter-debug.log 2>&1 &`, poll `/tmp/marionette_vm_uri.txt` every 10s for up to 180s, retry `marionette.connect`. Take ONE `take_screenshots` of whatever screen is currently visible — do NOT tap anything — and save to `.ralph/iterations/iter-NNN/e2e-evidence/env-prep-state.png`. Write `.ralph/iterations/iter-NNN/e2e-evidence/env-prep.md` containing: VM URI, `marionette.connect` result, current-screen widget list (top 10), current-screen screenshot ref, whether flutter-debug was restarted, and per-step wall-clock timings. Self-imposed 15-min wall-clock budget — if not done by then, raise `oracle_can_answer` question with the diagnostic logs INSTEAD of continuing.
- [ ] T2.a — Onboarding steps 1-2 (Welcome + ServerUrlStep): each renders correctly, tap Next on each, screenshot both. Save `01-welcome.png` and `02-serverurl.png` to `.ralph/iterations/iter-NNN/e2e-evidence/screenshots/`.
- [ ] T2.b — Onboarding step 3 (GithubSignInStep): tap the Sign-in button; capture the resulting Chrome Custom Tab state with `adb shell dumpsys activity activities | grep -E "mResumedActivity|topResumedActivity"` plus `adb shell screencap -p /sdcard/03-customtab.png && adb pull /sdcard/03-customtab.png`. Decide the credential-entry path: (i) Marionette `enter_text` if the Custom Tab exposes a Flutter-accessible field, (ii) Playwright `--auto-connect` if the Custom Tab opens an external Chrome window, (iii) adb-coord `input text` + `input tap <x> <y>` as last-resort fallback. Write the decision + selectors/coordinates to `.ralph/iterations/iter-NNN/e2e-evidence/oauth-path-decision.md`.
- [ ] T2.c — Enter `joseph.evan.lewis@gmail.com` + the password from `~/.config/openhandapp/github_test_password` via the path chosen in T2.b. Submit. Screenshot intermediate states (`04-oauth-email.png`, `05-oauth-password.png`, `06-oauth-submitted.png`). NEVER echo the password to shell / journal / report / MemPalace / Sentinel context (PRD §2.4).
- [ ] T2.d — Within 30s of T2.c submit, expect redirect to `oh://auth/callback`; complete onboarding step 4 (DefaultModelStep); land on Home; verify Joseph's GitHub avatar / username is visible. Screenshot `07-home-signed-in.png`. When this row is verified, the iter that completes it ALSO checks the original parent T2 row in the same commit.
- [ ] OAuth sign-in with `joseph.evan.lewis@gmail.com` succeeds; the app shows Joseph's GitHub avatar / username on Home.
- [ ] All 18 screens in §4 visited; each has a screenshot saved.
- [ ] Every interactive element on each screen has been tapped (or explicitly skipped with a logged reason).
- [ ] Smoke conversation (§2.3) sends + receives at least one reply.
- [ ] `joseph-lewis/OpenHandApp` appears in the project list.
- [ ] MCP Catalog / Global / Knowledge Health screens render without error.
- [ ] Theme toggle (Light ↔ Dark) exercised on at least 4 screens.
- [ ] All mobile-polish edits (§6) committed individually with the required commit-message prefix.
- [ ] Final report at `docs/test-reports/<DATE>-pockethands-e2e-mac-report.md` with embedded screenshots is committed.
- [ ] One Obsidian AI-Capture written at `Inbox/AI-Captures/openhandapp-e2e-mac-<DATE>.md` summarising the pass (title, total findings, critical bugs, polish fixes applied, follow-ups).
- [ ] Sentinel review of the final diff returns terminal with `silentSuccess: true` OR all findings either dismissed (with a written `reason`) or addressed.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
