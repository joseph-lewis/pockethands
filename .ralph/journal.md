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
