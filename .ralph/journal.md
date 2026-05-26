# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-002 @ 2026-05-26 16:50
- Task picked: Preconditions (§2.1) all ✓ at start — emulator booted, flutter debug running, Marionette MCP attached.
- Result: question_raised
- Tests: skipped
- Lint: skipped
- Sentinel: skipped
- Files changed: none (reverted)
- Commit: none
- Notes: 3/4 preconditions ✓ (emulator on Medium_Phone_API_34, flutter debug live, password file present). Marionette MCP `connect` returns structural error "No isolate found with ext.flutter.marionette.getLogs extension" — PocketHands app is not instrumented with `marionette_flutter` (no pubspec dep, no `MarionetteBinding.ensureInitialized()` in main.dart). Raised Q-20260526T045008Z-iter2-T1 (severity=blocking, oracle-answerable) asking whether to add the debug-only init (~5 lines, kDebugMode-gated) vs. fall back to raw adb tap coords vs. halt for human.

### oracle @ 2026-05-26 16:52
- Answered: Q-20260526T045008Z-iter2-T1-marionette-flutter-not-instrumented → Instrument app with `marionette_flutter` in `dev_dependencies` + kDebugMode-gated `MarionetteBinding.ensureInitialized()` swap in main.dart (Option 1, asker's default).
- Confidence: high  • Sentinel: not_consulted

### iter-003 @ 2026-05-26 17:00
- Task picked: Preconditions (§2.1) all ✓ at start — emulator booted, flutter debug running, Marionette MCP attached.
- Result: success
- Tests: pass (configured echo placeholder; `flutter analyze` also clean on touched file)
- Lint: pass (configured echo placeholder)
- Sentinel: pass (verdict=pass, 0 findings, runId gyz2xvuuzx6bge4vtmybufm1)
- Files changed: pockethands/lib/main.dart, pockethands/pubspec.yaml, pockethands/pubspec.lock
- Commit: <pending>
- Notes: Applied oracle answer Q-20260526T045008Z-iter2 verbatim — added `marionette_flutter: ^0.5.0` to dev_dependencies and a `kDebugMode && !FLUTTER_TEST`-gated `MarionetteBinding.ensureInitialized()` in main.dart. Restarted flutter run; new VM URI `ws://127.0.0.1:54336/...`. Marionette MCP `connect` succeeded, `get_interactive_elements` returned 4 widgets on Onboarding/Welcome, `take_screenshots` saved evidence. All 4 preconditions (emulator/flutter/marionette/password file) verified. Evidence: `.ralph/iterations/iter-003/e2e-evidence/preconditions-verified.md`.

### oracle @ 2026-05-26 18:35
- Answered: Q-20260526T062856Z-iter5-hung → CHUNK T2 into four sub-tasks T2.a–T2.d above the existing T2 line; iter-6 implements T2.a only (Welcome + ServerUrlStep screenshots). Do NOT raise iter budgets.
- Confidence: high  • Sentinel: not_consulted

### oracle @ 2026-05-26 19:04
- Answered: Q-20260526T070336Z-iter5-hung → SECOND hang on already-chunked T2.a. Insert T2.a.0 (test-harness re-verify, no tap/no nav, single state-screenshot, 15-min internal timebox) above T2.a; next iter does only T2.a.0. Do NOT raise iter budgets. If T2.a.0 also hangs, next oracle MUST escalate to user_blocking.
- Confidence: medium  • Sentinel: not_consulted

### oracle @ 2026-05-26 19:42
- Answered: Q-20260526T073945Z-iter6-hung → ESCALATE to user_blocking. Third consecutive hang (iter-5 ×2 on T2.a, iter-6 on T2.a.0); T2.a.0 was already the minimum possible iter and still ran 1846s with empty evidence dir. Honoring prior oracle's binding pre-commitment in Q-20260526T070336Z. Next iter must NOT retry T2.a.0 — raise a `severity: user_blocking` question listing the four triage hypotheses (marionette connect blocking, tmux capture loss, hot-reload loop, fallback to adb input tap), then exit.
- Confidence: high  • Sentinel: not_consulted

### iter-006 @ 2026-05-26 19:43
- Task picked: T2.a.0 — escalation per oracle directive Q-20260526T073945Z-iter6-hung (NOT retried)
- Result: question_raised
- Tests: skipped
- Lint: skipped
- Sentinel: skipped
- Files changed: .ralph/questions/pending/Q-20260526T074321Z-iter6-T2a0-user-blocking-3x-hang.md, .ralph/journal.md
- Commit: <pending>
- Notes: Followed oracle binding instructions verbatim — did NOT call Marionette, did NOT touch flutter run, did NOT modify tracker/prd/guardrails/config/source. Wrote `severity: user_blocking` question listing 4 triage hypotheses (A: marionette.connect timeout, B: tmux pane-capture loss, C: hot-reload loop / stale VM URI, D: fall back to adb input tap per PRD §3.2 / §10). Default-guess: hybrid (A)+(C). Loop driver should HALT on this user_blocking question and wait for human triage.

### oracle @ 2026-05-26 19:50
- Answered: Q-20260526T074321Z-iter6-T2a0-user-blocking-3x-hang → HALT for human triage. Recommended: (B)-primary (inspect ralph_runner_claude.sh — iter-006/agent.log shows runner-only output + 3x "prompt still unsubmitted; re-sending Enter", consistent only with runner-side capture/submit issue, not with marionette/flutter); fallback to asker's hybrid (A)+(C) guardrail if (B) is ruled out; (D) only if both fail. Do NOT raise iter budgets, do NOT further chunk T2.a.0, do NOT re-pick T2.a.0 until the systemic harness issue is resolved. Pre-committed scope cap: any FUTURE oracle answer on this same T2.a thread after human-resume MUST emit RALPH_ORACLE_FAIL (the PRD itself becomes suspect at that point).
- Confidence: medium  • Sentinel: not_consulted

### iter-007 @ 2026-05-26 19:55 (RALPH_BLOCKED — runner observability fix triggered)
- Task picked: none — iter exited fast on seeing the unresolved user_blocking question from iter-6.
- Result: blocked (correctly halted)
- Notes: Human applied (B)-primary fix to ralph_runner_claude.sh — added side-channel pane.log dump every 30s + smarter prompt-submit retry that only re-Enters when the pane is unchanged. Triage logged in Q-20260526T074812Z-iter7-blocked-resolved.md.

### iter-008 @ 2026-05-26 20:32 (RALPH_BLOCKED — false positive from prose match)
- Task picked: T2.a.0 (would have been the actual work, but exited prematurely)
- Result: blocked (FALSE POSITIVE — runner regex matched the word "RALPH_BLOCKED" in Claude's planning prose)
- Notes: Second runner bug discovered. Human fixed the exit-marker regex to anchor `^…$` on the last ~40 lines only, strip prompt help text. Triage logged in Q-20260526T083204Z-iter8-blocked-falsepositive.md.

### iter-009 @ 2026-05-26 20:40
- Task picked: T2.a.0 — Test-harness re-verify (no tap, no nav)
- Result: success
- Tests: pass (echo placeholder)
- Lint: pass (echo placeholder)
- Sentinel: pass (verdict=pass, 0 findings, confidence=1.0, runId=bxglcgvkvtx706ti41tgvsk3, 7.8s)
- Files changed: .ralph/tracker.md (T2.a.0 → [x]); folded in uncommitted triage state from iter-7/8 resolution (.ralph/guardrails.md, journal.md, loop.lock, queue.json); evidence saved to .ralph/iterations/iter-009/e2e-evidence/{env-prep.md,env-prep-state.png} (untracked dir).
- Commit: <pending>
- Notes: Cold-restarted flutter run per guardrail (pkill PID 55615, removed stale URI file with backslash-escaped slashes, nohup pockethands/scripts/run_flutter_debug.sh, polled 30s for URI capture). Sanitized `ws:\/\/…` → `ws://…` before marionette.connect (root cause: bash pattern-substitution bug in run_flutter_debug.sh plain-mode branch — out-of-scope follow-up). marionette.connect succeeded; get_interactive_elements returned 4 widgets matching Welcome screen (PRD §4 screen 1). marionette.take_screenshots didn't expose base64 — used adb screencap fallback for the saved PNG (visually identical evidence). T2.a.0 done in ~2m 12s vs 15-min self-imposed budget. Three runner-side bugs (capture-loss, blind-Enter retry, prose-match exit marker) all caught and fixed between iters 6-8; this is the first successful E2E iter post-fix.

### iter-010 @ 2026-05-26 20:49
- Task picked: T2.a — Onboarding steps 1-2 (Welcome + ServerUrlStep): each renders correctly, tap Next on each, screenshot both. Save `01-welcome.png` and `02-serverurl.png` to `.ralph/iterations/iter-NNN/e2e-evidence/screenshots/`.
- Result: success
- Tests: pass (echo placeholder, exit 0)
- Lint: pass (echo placeholder, exit 0)
- Sentinel: pass (verdict=pass, 0 findings, confidence=1.0, runId=h42doi2zzbvvh44m0v0fe1g1, ~1.0s)
- Files changed: .ralph/tracker.md (T2.a → [x]); evidence saved to .ralph/iterations/iter-010/e2e-evidence/{T2a-evidence.md, screenshots/01-welcome.png, screenshots/02-serverurl.png} (untracked dir per PRD §9).
- Commit: <pending>
- Notes: Cold-restarted flutter run per guardrail (pkill PID, rm stale URI, nohup run_flutter_debug.sh, polled 10s for new URI ws://127.0.0.1:63154). Sanitized backslash-escaped URI in-memory before marionette.connect (run_flutter_debug.sh bug is out-of-scope follow-up — same as iter-009). Welcome 4 widgets match welcome_step.dart. ServerUrlStep: Next gated on canAdvanceFromBaseUrl, so tapped "Test connection" first → "Server is reachable." → Next enabled → tap Next advanced to GithubSignInStep ("Sign in with GitHub" headline visible). Both screenshots saved via adb screencap from emulator-5554. App left on step 3 for T2.b. No credentials read or referenced (T2.a is pre-OAuth per PRD §2). No source edits (T2.a is observation-only).

### iter-013 @ 2026-05-26 21:15
- Task picked: T2.b — Onboarding step 3 (GithubSignInStep): tap Sign-in, capture Custom Tab state, decide credential-entry path; write decision to oauth-path-decision.md.
- Result: success
- Tests: pass (echo placeholder, exit 0)
- Lint: pass (echo placeholder, exit 0)
- Sentinel: pass (verdict=pass, 0 findings, confidence=1.0, runId=sennevf3lg7alwnqf2r6x1eb, 7.7s)
- Files changed: .ralph/tracker.md (T2.b → [x]), .ralph/journal.md; evidence under .ralph/iterations/iter-013/e2e-evidence/{oauth-path-decision.md, screenshots/02b-github-signin-step.png, screenshots/03-customtab.png} (untracked dir per PRD §9).
- Commit: <pending>
- Notes: Fresh flutter debug on emulator-5554 (URI ws://127.0.0.1:50800, sanitized escaped-slash bug). Two emulators attached — targeted -s emulator-5554 throughout; never touched emulator-5556 (Pixel_8_Pro_API_35, parallel loop); avoided broad pkill 'flutter run' (none active at start). Walked Welcome→ServerUrl(Test connection→reachable→Next)→GithubSignInStep, tapped "Sign in with GitHub" FilledButton. topResumedActivity=com.android.chrome/...CustomTabActivity; launch intent dat=https://oh.jeltechsolutions.com/auth/github/login?redirect=oh%3A%2F%2Fauth%2Fcallback → 302 → github.com login form rendered (confirms iter-4 OAuth route fix works end-to-end). DECISION: path (iii) adb-coord input — in-emulator native Chrome is invisible to Marionette (Flutter-only) and unreachable by Playwright (Mac-host Chrome only); adb shell input is the only viable driver. Documented T2.c tap coords (username 540,985 auto-focused / password 540,1210 / Sign in 540,1322; screenshot 1080×2400 == device, 1:1 mapping) + keyboard-shift/password-hygiene hazards. §2.4: NO credential read/typed/referenced — T2.b is decision-only. No source edits.

### iter-014 @ 2026-05-26 21:23
- Task picked: T2.c — Enter `joseph.evan.lewis@gmail.com` + password via the T2.b-chosen path; submit; screenshot 04/05/06.
- Result: success
- Tests: pass (echo placeholder, exit 0)
- Lint: pass (echo placeholder, exit 0)
- Sentinel: pass (verdict=pass, 0 findings, confidence=1.0, runId=xjhhq3mcs1k2g6l21witcve5, 7.6s)
- Files changed: .ralph/tracker.md (T2.c → [x]), .ralph/journal.md; evidence under .ralph/iterations/iter-014/e2e-evidence/{tc-credential-entry.md, screenshots/00,04,05,06} (gitignored dir per PRD §9).
- Commit: <pending>
- Notes: Custom Tab from iter-013 still foregrounded on emulator-5554 with the live github.com login form (verified via 00-precheck screenshot). Path (iii) adb-coord per iter-013 decision. Password char-class probed (14 chars, only [A-Za-z0-9._@-], no spaces) → safe for `adb shell input text` without escaping; probe never revealed content. Typed email into username field (540,985); typed password from file via runtime $PW var (never echoed — transcript shows "$PW", unset immediately). Re-captured 05 AFTER Android's last-char reveal timed out → persisted screenshot shows 14 fully-masked dots, zero password chars (§2.4). Tapped Sign in (540,1322) → button → disabled "Signing in..." + page-load progress bar = GitHub accepted creds, no error. Redirect/callback/Home-avatar verification is T2.d (next iter). Two emulators attached — every adb cmd scoped -s emulator-5554; emulator-5556 (parallel loop) untouched; no broad pkill issued. No source edits (interaction-only iter). Evidence dir gitignored, so no password-bearing screenshot is committed.
