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

### iter-027 @ 2026-06-06 02:40
- Task picked: User can **download a chosen repo for offline EDIT** (real checkout) and remove it. (T-H1)
- Result: success
- Tests: pass (8/8 — test/features/local_edit/edit_repo_service_test.dart)
- Lint: pass (touched files clean; full-repo exit 1 is 10 PRE-EXISTING info lints in unrelated files, verified unchanged via stash-compare)
- Sentinel: skipped (ANALYZER_NO_REPO_ACCESS infra failure — Core can't read repo from disk; skip_if_unreachable=true)
- Files changed: lib/core/cache/app_database.dart, lib/core/cache/app_database.g.dart, lib/features/local_edit/edit_repo_service.dart, lib/features/local_edit/edit_repo_providers.dart, test/features/local_edit/edit_repo_service_test.dart
- Commit: (this commit)
- Notes: Added drift `offline_edit_repos` registry (schema v5→v6) + EditRepoService (account+project-namespaced `offline-repos/` working-copy root, checkout via injectable EditRepoCheckout, size accounting, idempotent remove, failure cleanup) + Riverpod seam with null SHIM (real git backend deferred to T-H4, mirroring Offline-Ask T-L7b/c). Per-user/per-project isolation enforced; read-only Ask registry & server Docker lane untouched.
