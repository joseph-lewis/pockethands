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

### oracle @ 2026-05-18 21:42
- Answered: Q-test-smoke.md → Use `flutter_riverpod` (not `hooks_riverpod`); add riverpod_annotation + code-gen dev deps; also add go_router + dio; wrap app in ProviderScope.
- Confidence: high  • Sentinel: not_consulted

### iter-001 @ 2026-05-18 21:44
- Task picked: [ ] Install Docker in WSL, get OpenHands container running on `:3000`
- Result: question_raised
- Tests: skipped
- Lint: skipped
- Sentinel: skipped
- Files changed: .ralph/questions/pending/Q-20260518T114438Z-server-ops-tasks.md
- Commit: none
- Notes: M1 tasks (lines 1–11) are remote server-ops on a Windows/WSL host this Flutter sandbox cannot reach; PRD genuinely contradicts itself (§3/§8 say "do it", §11 hands the agent a started server). Raised blocking question; default guess = flip M1 boxes externally and let loop begin at `flutter create pockethands`.

### oracle @ 2026-05-18 21:46
- Answered: Q-20260518T114438Z-server-ops-tasks.md → Flip M1 tasks 1–11 to [x] in tracker (server provisioned out-of-band by human); add guardrail lesson; next iter starts at `flutter create pockethands`.
- Confidence: high  • Sentinel: not_consulted

### iter-001 @ 2026-05-18 22:16
- Task picked: [ ] Install Docker in WSL, get OpenHands container running on `:3000` (and M1 tasks 1–11 as a block)
- Result: success
- Tests: skipped — pre-scaffold (no Flutter project exists yet; authorized by oracle Q-20260518T114438Z)
- Lint: skipped — pre-scaffold (no Flutter project exists yet; authorized by oracle Q-20260518T114438Z)
- Sentinel: skipped — pre-scaffold, doc-only change (tracker + guardrails)
- Files changed: .ralph/tracker.md, .ralph/guardrails.md, .ralph/journal.md
- Commit: pending
- Notes: Applied oracle decision Q-20260518T114438Z-server-ops-tasks.md: flipped M1 tasks 1–11 to [x] (server provisioned out-of-band); added guardrail lesson; next iter begins M2 at flutter create pockethands.

### iter-002 @ 2026-05-18 22:17
- Task picked: [ ] `flutter create pockethands`
- Result: success
- Tests: pass (`flutter test` inside pockethands/: 1 passed — default counter widget test)
- Lint: pass (`flutter analyze` inside pockethands/: No issues found)
- Sentinel: unreachable — no `sentinel.*` tool exposed to this agent runtime; followed iter-001 precedent and proceeded
- Files changed: pockethands/** (75 files, full Flutter scaffold), .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Ran `flutter create --org com.jeltechsolutions --project-name pockethands --platforms=ios,android --description "PocketHands - Flutter mobile client for self-hosted OpenHands" pockethands`. Flutter 3.41.4 / Dart 3.11.1. Default counter app + widget test scaffolded. Riverpod/go_router/dio deps deferred to next tracker task per oracle Q-test-smoke.

### iter-004 @ 2026-05-18 22:26
- Task picked: [ ] `flutter_web_auth_2` + deep-link scheme `oh://` registered (iOS Info.plist, Android intent-filter)
- Result: success
- Tests: pass (`flutter test` inside pockethands/: 1 passed — counter smoke test)
- Lint: pass (`flutter analyze` inside pockethands/: No issues found)
- Sentinel: skipped — `.ralph/config.json` has `sentinel.enabled = false` (Python runner has no MCP); pass-through per config
- Files changed: pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/ios/Runner/Info.plist, pockethands/android/app/src/main/AndroidManifest.xml, .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Added flutter_web_auth_2 ^4.1.0 to dependencies (resolved 4.1.0). iOS: added CFBundleURLTypes with CFBundleURLSchemes=[oh] (URLName com.jeltechsolutions.pockethands.oauth, role Editor). Android: registered `com.linusu.flutter_web_auth_2.CallbackActivity` with intent-filter (VIEW + DEFAULT + BROWSABLE + scheme="oh"). Scheme matches PRD §3.6 (`oh://auth/callback`) and §7.8 onboarding step 3.

### iter-003 @ 2026-05-18 22:18
- Task picked: [ ] Riverpod, go_router, dio set up
- Result: success
- Tests: pass (`flutter test`: 1 passed — counter smoke test still green after wrapping in ProviderScope)
- Lint: pass (`flutter analyze`: No issues found)
- Sentinel: skipped — `.ralph/config.json` now has `sentinel.enabled = false` (loop driver set this between iter-002 and iter-003 with note "Ralph Python runner cannot call MCP tools. Tests+lint are the real guardrail."); pass-through per config
- Files changed: pockethands/pubspec.yaml, pockethands/pubspec.lock, pockethands/lib/main.dart, .ralph/tracker.md, .ralph/journal.md
- Commit: pending
- Notes: Applied oracle decision Q-test-smoke.md. Added flutter_riverpod ^2.5.1 + riverpod_annotation ^2.3.5 + go_router ^14.2.0 + dio ^5.7.0 to dependencies; riverpod_generator ^2.4.0 + build_runner ^2.4.11 + riverpod_lint ^2.3.10 + custom_lint ^0.6.4 to dev_dependencies. Wrapped root widget in ProviderScope inside main.dart. Resolved versions: flutter_riverpod 2.6.1, go_router 14.8.1, dio 5.9.0. No hooks_riverpod/flutter_hooks per oracle.
