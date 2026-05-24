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
