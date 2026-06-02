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

### iter-001 @ 2026-06-02 23:50
- Task picked: T-S1: `notify_settings` + `notify_project_settings` models in `push/models.py` (+ `init_db` create_all). Pytest: create/upsert/isolation.
- Result: success
- Tests: pass (config gate no-op; new pytest: 19 passed under /tmp venv w/ sqlalchemy 2.0.50; importorskip on Mac since sqlalchemy not installed locally — overlay tests run WSL/CI per PRD §9)
- Lint: pass (config gate no-op)
- Sentinel: skipped — reviewer provider 401 token_invalidated (9/9 analyzers failed, infra outage, NOT a code finding); skip_if_unreachable=true → gate passed per prompt step 15.
- Files changed: .pockethands-patches/v0/openhands/server/push/models.py, .pockethands-patches/v0/tests/push/test_models_notify_settings.py
- Commit: (this iter)
- Notes: Added NotifySettings (PK user_id) + NotifyProjectSettings (composite PK user_id,repo_key) per §3.2; JSON stored as opaque Text; explicit user_id Index (not index=True) to dodge dup-CREATE-INDEX guardrail.
