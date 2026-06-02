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

### iter-001 @ 2026-06-03 09:37
- Task picked: Add `project_settings_schema.py` (§3 schema; `notify` delegated; validator + `effective_project_settings` deep-merge; pytest defaults/deep-merge/unknown-key+bad-enum)
- Result: success
- Tests: pass (scoped: `pytest tests/push/test_project_settings_schema.py` → 52 passed in 0.03s; configured no-op gate also exit 0)
- Lint: skipped (no lint cmd configured — echo no-op exit 0)
- Sentinel: skipped (infra: reviewer model `cx/gpt-5.5-review` returned 401 token_invalidated, 14/14 analyzers failed — not a code finding; skip_if_unreachable=true → gate passed)
- Files changed: .pockethands-patches/v0/openhands/server/push/project_settings_schema.py, .pockethands-patches/v0/tests/push/test_project_settings_schema.py
- Commit: (see below)
- Notes: Stdlib-only module mirroring notify_settings_schema.py; `notify` sub-object delegated to Notify validator/default (no fork). Default posture per §3.1: create_pr OFF, auto_on_finish OFF, allow_protected_branch OFF (guard ON), llm.* null. Additive overlay; no live server files touched.

### iter-002 @ 2026-06-03 09:42
- Task picked: Add the per-project settings store (global blob + per-repo overrides keyed by normalised `repo_key`, reusing the Notify `repo_key` normalisation); pytest upsert/read/delete, ssh/https repo_key equivalence, per-user isolation
- Result: success
- Tests: pass (scoped: `uv run pytest tests/push/test_project_settings_store.py tests/push/test_models_notify_settings.py` → 26 passed; schema test 52 passed; configured no-op gate exit 0)
- Lint: skipped (no lint cmd configured — echo no-op exit 0; ran ruff on changed files → All checks passed)
- Sentinel: skipped (infra: reviewer model `cx/gpt-5.5-review` returned 401 token_invalidated, 8/8 analyzers failed — not a code finding; skip_if_unreachable=true → gate passed; runId cyq7lkoajggb5epnt7uc2umm)
- Files changed: .pockethands-patches/v0/openhands/server/push/models.py, .pockethands-patches/v0/openhands/server/push/project_settings_store.py, .pockethands-patches/v0/tests/push/test_project_settings_store.py
- Commit: (see below)
- Notes: Two new SQLite tables in push.db (ProjectSettings global per-user; ProjectSettingsOverride per (user_id,repo_key)) + DB-helper module mirroring notify_routes. DECISION: task line says both "FileSettingsStore root" AND "mirror Notify storage" — chose the SQLite-table mirror (additive, consistent with Notify, reversible). Ported repo_key normalisation (normalizeRemoteUrl + sha256[:16]) from TS repo_key.ts to Python so ssh/https forms derive identical keys. Store stores precomputed key as-is, like Notify.
