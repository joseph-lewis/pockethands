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

### iter-001 @ 2026-05-28 03:05
- Task picked: FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop.
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId m6kxjtpvgz9b7bmpl84z2t37, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: <this commit>
- Notes: Bootstrap iter. Transcribed PRD §2 tasks T-FR-1..T-FR-5 verbatim into tracker as new unchecked boxes; flipped FIRST_TASK [ ]→[x] (only allowed mutation). Verified PRD-referenced paths exist (pockethands/lib/core/auth/auth_controller.dart, features/home/home_screen.dart). Did NOT stash dirty .ralph/loop.lock+queue.json (live driver control files, not iter edits); scoped commit to tracker.md+journal.md only.

### iter-002 @ 2026-05-28 03:12
- Task picked: T-FR-1 — Bootstrap JWT validation service (≤120 lines, 1 commit). Create pockethands/lib/core/auth/jwt_bootstrap_validator.dart ... (PRD §2 T-FR-1; AC-1, AC-5)
- Result: success
- Tests: pass (scoped `flutter test test/core/auth/jwt_bootstrap_validator_test.dart --timeout=30s` → +6 all passed; configured no-op test cmd exit 0)
- Lint: pass (scoped `flutter analyze` on both files → No issues found; configured no-op lint cmd exit 0)
- Sentinel: pass (runId d3drzk04xuhdrl24jz30jnpn, verdict=pass, 0 findings)
- Files changed: pockethands/lib/core/auth/jwt_bootstrap_validator.dart, pockethands/test/core/auth/jwt_bootstrap_validator_test.dart
- Commit: <this commit>
- Notes: PRD/tracker name the param type "AuthenticatedDio" but no such type exists — the authenticated client is the `Dio` from authenticatedDioProvider, so param typed as concrete `Dio` (reversible default per prompt step 12; noted, did NOT raise a question). AC-5 core invariant: ONLY 401/403→expired; 2xx→valid; everything else (5xx, redirects, DioException, malformed URL, unexpected throw)→networkUnknown. Reused ApiClient.normalizeBaseUrl. 6 tests (200/401/403/503/timeout/malformed-url). Did NOT wire into app.dart (that's T-FR-2).
