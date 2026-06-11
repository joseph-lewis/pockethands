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

### iter-002 @ 2026-06-12 00:45
- Task picked: A1 (dart): drift `installed_targets` table (account-scoped) + additive migration; upsert/read/expire; unit tests incl. isolation + legacy-DB migrate + expired-not-live. (PRD §2.A1)
- Result: success
- Tests: pass (23/23)
- Lint: pass
- Sentinel: skipped
- Files changed: lib/core/cache/app_database.dart, lib/core/cache/app_database.g.dart, test/install_deploy_appbar/installed_targets_dao_test.dart
- Commit: c5900ed5
- Notes: Oracle Prime unblocked after spirals; drift codegen requires `--build-filter` due to pre-existing unrelated syntax errors.

## iter-008 — 2026-06-12
**Task:** A3 (dart): drift row => repo treated installable immediately
**Result:** completed
**Summary:** Created detect_deploy_target_service.dart (DetectResult + DetectDeployTargetService with drift pre-check via installedTargetsDaoProvider + cacheScopeProvider); install_deploy_widget.dart (ConsumerWidget on liveInstalledTargetProvider). 5 tests: known-repo short-circuits, unknown-repo falls-through, expired-row falls-through, widget Open, widget Install. flutter analyze: No issues. flutter test: 5/5 passed.
