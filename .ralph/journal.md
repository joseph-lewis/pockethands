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

### iter-001 @ 2026-06-01 03:10
- Task picked: AC-1 — `per_user_desired_state._load_settings_dir` discovers nested `settings_dir/*/settings.json` AND keeps flat `*.json` working
- Result: success
- Tests: pass (configured no-op gate green; real scoped pytest 8 passed via .venv-ralph)
- Lint: pass (no lint cmd configured)
- Sentinel: findings (pass_with_warnings; 3 low, 0 critical — applied resolve() try/except hardening for findings 1+2; symlink-follow note left as-is, not a regression vs prior flat glob)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py, .pockethands-patches/v0/tests/mcp_catalog/test_per_user_desired_state.py
- Commit: (see next)
- Notes: nested-glob added after flat glob, de-duped by resolved path; nested fallback id = dir name, flat = stem; content-id detection (AC-2) untouched this iter.

### iter-002 @ 2026-06-01 03:14
- Task picked: AC-2 — `user_safe_id` for nested files is derived from settings CONTENT, not the colon-form dir name (unit test asserts sanitized id)
- Result: success
- Tests: pass (configured no-op gate green; real scoped pytest 10 passed via .venv-ralph, +2 new)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (runId x3kge0hho7g4xwtzf0bvscxu; verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/mcp_catalog/test_per_user_desired_state.py
- Commit: (see next)
- Notes: test-only iter — AC-1 already wired content-id detection; added 2 tests proving nested colon-form dir `github:42229769` yields sanitized content id (SAFE_ID_RE-valid), never the dir name. No production code changed.

### iter-003 @ 2026-06-01 03:16
- Task picked: AC-3 — Reconciler settings-dir resolver precedence `OH_USER_SETTINGS_DIR` > `OPENHANDS_USERS_DIR` > `FILE_STORE_PATH/users` > `/data/openhands/settings`
- Result: success
- Tests: pass (configured no-op gate green; real scoped pytest 8 passed via .venv-ralph, +1 new precedence test)
- Lint: pass (no lint cmd configured)
- Sentinel: pass_with_warnings (runId jyu6j3vgi2z1srfiex19a2kv; 0 critical, 2 low — applied finding#1 test fix using distinct rung-2/rung-3 paths; finding#2 observability/logging deferred as out-of-scope nicety, not a regression)
- Files changed: .pockethands-patches/v0/openhands/server/mcp_catalog/background_reconciler.py, .pockethands-patches/v0/tests/mcp_catalog/test_background_reconciler.py
- Commit: (see next)
- Notes: T-BE2(b) smart default — `_resolve_settings_dir()` now a 4-rung precedence; empty-string env treated as unset; existing test_resolvers_honour_env hardened to delenv new vars (raising=False).
