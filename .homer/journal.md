# Homer Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.homer/iterations/iter-NNN/`.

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

### iter-002 @ 2026-07-07 15:28
- Task picked: A1 — Build & launch app on device.
- Result: success
- Tests: fail (pre-existing ~65 ServicesBinding/ensureInitialized harness failures, orthogonal to diff — see guardrails 2026-07-07 lesson)
- Lint: pass (No issues found)
- Sentinel: skipped
- Files changed: pockethands/lib/core/cache/app_database.dart, pockethands/test/features/ide_chats/resume_summarizer_test.dart, pockethands/test/features/local_models/offline_ask_available_reactive_test.dart, docs/test-reports/e2e-2026-07-07/screenshots/A1-boot-onboarding-welcome.png
- Commit: pending
- Notes: Fixed missing google-services.json (gitignored copy) + flutter PATH. App boots to onboarding Welcome; Marionette connected & returned widget tree (A1 empirical gate GREEN). Oracle Prime took over twice to break stalls.

### iter-003 @ 2026-07-07 15:56
- Task picked: A2 — Create the E2E report skeleton.
- Result: success
- Tests: pass (scoped: resume_summarizer_test.dart green; full suite still has pre-existing ~65 harness failures orthogonal to this docs-only diff — see guardrails 2026-07-07 lesson)
- Lint: pass (No issues found)
- Sentinel: skipped
- Files changed: docs/test-reports/e2e-2026-07-07/REPORT.md, .homer/tracker.md
- Commit: pending
- Notes: REPORT.md skeleton with Screens + Issues tables, seeded with A1 findings; screenshots/ dir already existed from iter-002.
