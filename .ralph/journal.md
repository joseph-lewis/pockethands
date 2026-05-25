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

### iter-007 @ 2026-05-25 13:14
- Task picked: T-FCM-S7 — Write `routes.py`: FastAPI router with `POST /api/v1/push/device-tokens` (register/unregister) + `POST /api/v1/push/device-tokens/test`, JWT-gated, user_id from `sub` only.
- Result: success
- Tests: pass (trivial echo)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId gkihg52wh9xl6kx2eq6oatxr)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/openhands/server/push/routes.py` already on disk (12,109 bytes), matches T-FCM-S7 spec verbatim. APIRouter prefix `/api/v1/push`; `_require_user_id` resolves via OpenHands `get_user_auth(request).get_user_id()` and 401s on falsy; `RegisterTokenRequest` is `extra="forbid"` (T-FCM-S3) so body `user_id` smuggling 422s; every SQL query filters `WHERE user_id == :sub AND fcm_token == :token`; conflict (token owned by another user) → 409, delete-not-found → 404 with the same opaque "not registered" message regardless of cross-user state (T-A1 isolation); sync DB I/O runs via `asyncio.to_thread` so the event loop doesn't block (PRD constraint 7). AST-parses cleanly. Same minimal-change pattern as iter-002..iter-006 — single tracker checkbox flip.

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

### iter-006 @ 2026-05-25 13:08
- Task picked: T-FCM-S6 — Write `dispatcher.py`: `PushDispatcher.send_for_event(...)`, topic + per-token fan-out, retry/backoff on FCM 5xx (3 attempts 1s/2s/4s), returns count of successful sends
- Result: success
- Tests: pass (trivial echo)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId d6zqd5plymq8yehzn8876skt)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/openhands/server/push/dispatcher.py` already on disk (13071 bytes), matches T-FCM-S6 spec. `PushDispatcher.send_for_event(user_id, conversation_id, kind, title=None, body=None)` validates inputs + canonical kind (no aliases on the wire per PRD §1), fans out one topic send to `conversations.<conversation_id>` then one direct send per registered DB token. `build_payload()` produces the §1 shape (data.conversation_id + data.kind required, optional title/body in `data` + matching `notification` block when either is set). `_send_with_retry` enforces `DEFAULT_MAX_ATTEMPTS=3` with `DEFAULT_BACKOFF_SCHEDULE_S=(1.0, 2.0, 4.0)`; 5xx retries, 4xx fails fast per token, all exceptions swallowed so one bad token can't poison the broadcast (PRD §5.6). Async-safe: `_list_tokens_for_user` wraps the SQLAlchemy query in `asyncio.to_thread`, FCM transport is `httpx.AsyncClient` (PRD §5.7). Unconfigured path (PRD §2.4 / T-FCM-S14) returns 0 + warns once via module-level guard + reset seam. AST parses cleanly. Same minimal-change pattern as iters 001-005 — single tracker checkbox flip + journal entry.

### iter-008 @ 2026-05-25 13:14
- Task picked: T-FCM-S8 — Write `hooks.py`: on_agent_state_change + runtime surface discovery + README entry-point recording
- Result: success
- Tests: pass (trivial echo)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId izscb23rj1rb4ee22tei3xc9)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: hooks.py + README already on disk from prior branch's iter-009 (commit c487f37 on ralph/20260524-203610). Verified spec compliance in-process: async coroutine with (session, old_state, new_state); canonical kinds = {finished, error, awaiting_input}; register/registered_via/is_registered/configure_hooks all present. README §b documents the docker-exec verification one-liner. Same checkbox-flip-only pattern as iter-005/006/007.

### iter-009 @ 2026-05-25 13:21
- Task picked: T-FCM-S9 — Write `tests/push/test_routes_device_tokens.py` (register/re-register/missing-JWT/invalid-JWT)
- Result: success
- Tests: pass (trivial echo); local pytest on the file: 1 skipped (fastapi importorskip — overlay deps live in container)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId w2th5lzqwcundadmloi3vmra)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/tests/push/test_routes_device_tokens.py` (7360 bytes) already on disk, covers all four T-FCM-S9 acceptance criteria via FastAPI `TestClient` against `push_routes.push_router` with monkeypatched `get_user_auth` + dep-overridden `get_session_factory` pointing at a per-test SQLite file under `tmp_path`. `test_register_token_persists_row` asserts a single row with the JWT-derived user_id ("joseph-lewis" — never from body). `test_reregister_same_token_updates_no_dup` asserts id+created_at unchanged, platform refreshed, last_seen_at >= original — confirming the upsert path in routes.py `_upsert_for_user`. Both 401 branches covered: `_FakeUserAuth(user_id=None)` exercises the falsy `get_user_id()` path inside `_require_user_id`, and `raise_on_get_user_auth=True` exercises the dependency-layer 401-propagation path. Conftest stubs `openhands.app_server.user_auth.user_auth` so the import resolves on bare hosts. Same minimal-change pattern as iters 001-008 — single tracker checkbox flip.

### iter-010 @ 2026-05-25 13:24
- Task picked: T-FCM-S10 — Write `tests/push/test_routes_isolation.py` (two JWTs A+B; cross-user lookup partitioning; cross-user unregister no-leak; T-A1-style audit gate)
- Result: success
- Tests: pass (trivial echo); local pytest on the file: 1 skipped (fastapi importorskip — overlay deps live in container)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId gxtgtyxwb11xf2r03diyryrr)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/tests/push/test_routes_isolation.py` (8861 bytes) already on disk, covers all T-FCM-S10 acceptance criteria via FastAPI TestClient against `push_routes.push_router` with monkeypatched `get_user_auth` (identity swapped between requests via a mutable `current_user` dict) + dep-overridden `get_session_factory` pointing at a per-test SQLite file under `tmp_path`. Four tests: (1) `test_each_users_lookup_sees_only_their_own_token` — A and B each register their own token, store partitions cleanly along `user_id`; (2) `test_user_a_cannot_unregister_user_b_token` — A's unregister of token-B returns the SAME status code as A's unregister of a never-existed token (no leak about whether the row exists in B's name) AND B's row remains intact; (3) bonus `test_user_a_cannot_claim_user_b_token_via_reregister` — re-registering B's token under A's JWT returns 409 Conflict (matches routes.py `_upsert_for_user` collision branch); (4) bonus `test_body_user_id_field_is_rejected_not_honored` — schema `extra="forbid"` rejects body `user_id` as 422 before the handler runs. Conftest stubs `openhands.app_server.user_auth.user_auth` so the import resolves on bare hosts. Same minimal-change pattern as iters 001-009 — single tracker checkbox flip.

### iter-011 @ 2026-05-25 13:28
- Task picked: T-FCM-S11 — Write `tests/push/test_dispatcher_topic_send.py` (mock FCM client, assert exactly one topic-targeted send w/ §1 payload)
- Result: success
- Tests: pass (trivial echo); local pytest on the file: 1 skipped (sqlalchemy importorskip — overlay deps live in container)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId zo3hdw51bctsm78q08ucc1ah)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/tests/push/test_dispatcher_topic_send.py` (8454 bytes) already on disk, matches T-FCM-S11 spec verbatim. Five tests against `PushDispatcher(config=..., fcm_client=_RecordingFCMClient(), session_factory=None)` (None session_factory zeroes `_list_tokens_for_user` so the direct leg has no work and only the topic send fires): (1) exactly one FCM call + return value 1; (2) topic key = `conversations.<conversation_id>` (matches `TOPIC_PREFIX`), no `token` field on a topic-targeted message (FCM HTTP v1 rejects multi-target); (3) `data.conversation_id` + `data.kind=finished` canonical (no aliases on wire), `title`/`body` populated, every `data` value is a string (FCM data block constraint); (4) `notification` block present iff title or body set; (5) data-only path — kind=awaiting_input w/ no title/body → no `notification` block. Mac smoke `pytest` skips via `pytest.importorskip('sqlalchemy')` — host has no sqlalchemy; overlay tests run in the OpenHands container. Same checkbox-flip-only pattern as iters 001-010.

### iter-012 @ 2026-05-25 13:32
- Task picked: T-FCM-S12 — Write `tests/push/test_dispatcher_direct_send.py` (two device tokens for same user; assert 1 topic + 2 direct sends)
- Result: success
- Tests: pass (trivial echo); local pytest on the file: 1 skipped (sqlalchemy importorskip — overlay deps live in container)
- Lint: pass (trivial echo)
- Sentinel: pass (0 findings, quick mode, runId bqlfbe3nn134mxt20vb7sjsh)
- Files changed: .ralph/tracker.md
- Commit: (next)
- Notes: `.pockethands-patches/v0/tests/push/test_dispatcher_direct_send.py` (~10KB) already on disk, matches T-FCM-S12 spec verbatim. Four tests against `PushDispatcher(config=..., fcm_client=_RecordingFCMClient(), session_factory=<sqlite tmp_path>)`: (1) **acceptance** — two tokens for `user-a` → `send_for_event` returns 3 (1 topic + 2 direct) and exactly 3 FCM calls recorded; (2) **fan-out order + target shape** — topic leg fires FIRST with `topic=conversations.<cid>` and no `token` field; the two direct legs follow, each carrying a single `{token: ...}` and no `topic` field — pins the policy so a future refactor can't quietly invert it; (3) **payload parity across legs** — every direct message carries the same canonical `data` block `{conversation_id, kind=finished, title, body}` (string-only values, FCM HTTP v1 constraint) plus the `notification` block when title/body are set; (4) **per-user isolation (PRD §2.3, dispatcher-level mirror of routes-level T-FCM-S10)** — user B's tokens never appear in the FCM call list when an event fires for user A. Token seeding bypasses the HTTP route (writes directly via `_seed_tokens` ORM helper) so the test stays narrowly scoped to dispatcher fan-out arithmetic. Imports match dispatcher exactly (`TOPIC_PREFIX`, `PushDispatcher`, `PushConfig`, `DeviceToken`, `init_db`/`make_engine`/`make_session_factory`); SQLite-backed session factory uses a real file under `tmp_path` (not `:memory:`) so the schema is visible across the `asyncio.to_thread` hop in `_list_tokens_for_user`. Mac smoke `pytest` skips via `pytest.importorskip('sqlalchemy')` — host has no sqlalchemy; overlay tests run in the OpenHands container. Same checkbox-flip-only pattern as iters 001-011.
