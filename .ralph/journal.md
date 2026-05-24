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

### iter-001 @ 2026-05-24 20:38
- Task picked: T-FCM-S1 — Create the `.pockethands-patches/v0/openhands/server/push/` directory with empty `__init__.py` + a 5-line `README.md` placeholder.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=rav847xw7te75w942a9xb7r8)
- Files changed: .pockethands-patches/v0/openhands/server/push/__init__.py, .pockethands-patches/v0/openhands/server/push/README.md
- Commit: (see ralph(iter-001) commit)
- Notes: scaffold-only first task; only untracked file at iter start was `.ralph/loop.lock` (loop's own lock, not stashable by git stash)

### iter-002 @ 2026-05-24 20:39
- Task picked: T-FCM-S2 — Write `models.py`: SQLAlchemy `DeviceToken` model.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=f4be2xmr1gvapmfkjbec0uck)
- Files changed: .pockethands-patches/v0/openhands/server/push/models.py
- Commit: (see ralph(iter-002) commit)
- Notes: no alembic in the overlay → used `create_all` per tracker's "else create_all"; restricted to `DeviceToken.__table__` so the private Base doesn't leak into unrelated schemas. Only untracked file at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-003 @ 2026-05-24 20:43
- Task picked: T-FCM-S3 — Write `schemas.py`: RegisterTokenRequest / RegisterTokenResponse (Pydantic v2).
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=wfhjxyv6oefxjqcqf7ded496)
- Files changed: .pockethands-patches/v0/openhands/server/push/schemas.py
- Commit: (see ralph(iter-003) commit)
- Notes: used Literal["android","ios","web"] for `platform` (PRD §1 mandates exactly these); `extra="forbid"` on both models so a client can't smuggle a body `user_id` field (PRD §2.3 isolation defense-in-depth); token min_length=1 / max_length=4096 to match models.py column width. Only untracked at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-004 @ 2026-05-25 09:32
- Task picked: T-FCM-S4 — Write `config.py`: reads `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` + `POCKETHANDS_FCM_DB_PATH`, validates the service-account JSON.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=s0gxiejsh5erqm4zz7twlt7f)
- Files changed: .pockethands-patches/v0/openhands/server/push/config.py
- Commit: (see ralph(iter-004) commit)
- Notes: Per PRD §2.4 a *missing* env var is NOT an error → `get_push_config()` returns `service_account=None` so the dispatcher (T-FCM-S5/S6) can no-op gracefully; a *present-but-broken* file raises `ServiceAccountConfigError` (ValueError subclass) so operators hear about misconfiguration loudly — the warn-once degradation belongs to the dispatcher per T-FCM-S14. Reused `models.DEFAULT_DB_PATH` so the default lives in exactly one place. Validated required keys (`project_id`/`private_key`/`client_email`) with non-empty check (covers presence + empty-string). Only untracked at iter start was `.ralph/loop.lock`.
