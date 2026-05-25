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

### iter-001 @ 2026-05-25 12:55
- Task picked: T-FCM-S1 — Create `.pockethands-patches/v0/openhands/server/push/` with empty `__init__.py` + README placeholder
- Result: success
- Tests: pass (trivial echo)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId xkr7mxmf84ej5l2r28f4tpaa)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: artifacts (dir, empty __init__.py, README.md) already existed on disk — survived the .ralph scaffold reset; README is the richer T-FCM-S24 doc (strictly stronger than placeholder). Only on-disk change is the tracker box flip.

### iter-002 @ 2026-05-25 12:58
- Task picked: T-FCM-S2 — Write `models.py`: SQLAlchemy `DeviceToken` model (id PK / user_id indexed / fcm_token unique / platform / created_at / last_seen_at; create_all migration glue)
- Result: success
- Tests: pass (trivial echo)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId ygmhtvzwoumos9nl4socrweh)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/openhands/server/push/models.py` already on disk, matches spec verbatim (UniqueConstraint on fcm_token, indexed user_id, tz-aware timestamps, private `Base` + idempotent `init_db()` create_all). Mac smoke import failed only on missing sqlalchemy (overlay deps live in OpenHands container, not host). Same pattern as iter-001 — single tracker checkbox flip.

### iter-003 @ 2026-05-25 13:02
- Task picked: T-FCM-S3 — Write `schemas.py`: Pydantic v2 RegisterTokenRequest (token/platform/unregister=False) + RegisterTokenResponse (ok)
- Result: success
- Tests: pass (trivial echo)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId xpixfn7t85htuwcvioqndrw8)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/openhands/server/push/schemas.py` already on disk (1971 bytes), matches spec verbatim. Pydantic v2 (`BaseModel` + `ConfigDict`), `extra="forbid"` defensibly blocks body `user_id` smuggling per PRD §2.3, `platform: Literal["android","ios","web"]` matches PRD §2.1 enum. AST-parses cleanly. Same minimal-change pattern as iter-001 / iter-002 — single tracker checkbox flip.

### iter-004 @ 2026-05-25 13:02
- Task picked: T-FCM-S4 — Write `config.py`: reads `FIREBASE_SERVICE_ACCOUNT_JSON_PATH`, `POCKETHANDS_FCM_DB_PATH` (default `~/.openhands/push.db`); validates JSON parses + required keys
- Result: success
- Tests: pass (trivial echo)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId ha9uigex2tye3q2yb0vc6mjn)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/openhands/server/push/config.py` already on disk (5724 bytes), matches spec exactly. Reads both env vars (FIREBASE_SERVICE_ACCOUNT_JSON_PATH / POCKETHANDS_FCM_DB_PATH), defaults DB to `~/.openhands/push.db` via models.DEFAULT_DB_PATH, validates JSON parses (ServiceAccountConfigError on JSONDecodeError or non-object) and validates all three required keys (`project_id`, `private_key`, `client_email`). Unset path returns None → no exception (FCM-disabled path per PRD §2.4 / T-FCM-S14). AST-parses cleanly. Same minimal-change pattern as iters 001/002/003 — single tracker checkbox flip.

### iter-005 @ 2026-05-25 13:05
- Task picked: T-FCM-S5 — Write `fcm_client.py`: Firebase HTTP v1 client (OAuth2 mint + cache, `send(message: dict) -> dict`, `httpx.MockTransport` test surface)
- Result: success
- Tests: pass (trivial echo)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId xszuhu4ut8mi87y1kd3peva0)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/openhands/server/push/fcm_client.py` already on disk (10471 bytes), matches spec. Hits FCM v1 endpoint (`https://fcm.googleapis.com/v1/projects/{project_id}/messages:send`), mints OAuth2 token via google-auth `service_account.Credentials.from_service_account_info`, caches it with a 60-second refresh skew (larger than google-auth default 30s to absorb slow refresh roundtrips), refresh serialized by `asyncio.Lock`. `send()` is the single async method returning the parsed JSON. Constructor accepts `transport=` so tests can inject `httpx.MockTransport`. Lazy imports of `httpx` + `google.auth` keep the module importable when overlay deps aren't installed on the host. Retry/backoff intentionally lives in dispatcher (T-FCM-S6), not here — `FCMSendError` carries status_code/body for the dispatcher to branch on. AST-parses cleanly. Same minimal-change pattern as iters 001-004 — single tracker checkbox flip + journal entry.
