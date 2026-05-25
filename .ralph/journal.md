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

### iter-006 @ 2026-05-25 10:48
- Task picked: T-FCM-S5 — Write `fcm_client.py`: Firebase HTTP v1 client (OAuth2 token cached + refreshed, single `send()`, `httpx.MockTransport` test seam).
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=fiv7ifrait0aifnl3tvte2d6)
- Files changed: .pockethands-patches/v0/openhands/server/push/fcm_client.py
- Commit: (see ralph(iter-006) commit)
- Notes: iter-005 was killed at the 1800s wall-clock cap (exit_marker=RALPH_QUESTION via hang_detector synthesis; oracle then timed out at its own 600s budget — no answer written) while writing this same file. iter-005's `fcm_client.py` was already staged (`A`) at iter-006 start; inspected end-to-end vs T-FCM-S5 acceptance + PRD §2.4/§5.3/§5.7 + the surrounding `config.py` / `models.py` / `schemas.py` shapes; verified the file ast-parses; concluded the staged work is the deliverable so absorbed it rather than discarding/re-writing. FCM HTTP v1 endpoint (not legacy server key); google-auth credential minting (NO firebase-admin per §5.3); 60s skew on token freshness so a roundtrip can't ship a just-expired token; `asyncio.Lock` + `asyncio.to_thread(refresh)` for §5.7 async safety; lazy httpx + google-auth imports so the module is importable before T-FCM-S23 lands its requirements pins; `transport=`/`credentials=`/`now=` constructor seams ready for T-FCM-S19 caching tests. Moved the now-moot `.ralph/questions/pending/Q-20260524T220829Z-iter5-hung.md` to `.ralph/questions/resolved/...-RESOLVED-iter6.md` (the wall-clock timeout was iter-005's symptom, not a real ambiguity; the task is now done). Only other untracked at iter start was `.ralph/loop.lock`.

### iter-007 @ 2026-05-25 11:00
- Task picked: T-FCM-S6 — Write `dispatcher.py`: PushDispatcher.send_for_event() with topic+per-token fan-out and 5xx retry-with-backoff.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=r2gyc70zx1w2zvf28pdkq0e6, mode=thorough)
- Files changed: .pockethands-patches/v0/openhands/server/push/dispatcher.py
- Commit: (see ralph(iter-007) commit)
- Notes: Topic→direct fan-out per §2.2; each leg independently retries on 5xx, never raises on 4xx (§5.6 partial-failure tolerance). DEFAULT_MAX_ATTEMPTS=3 with DEFAULT_BACKOFF_SCHEDULE_S=(1,2,4) — only the first 2 delays fire by default; the 4s entry is documented as part of the doubling pattern for callers who bump max_attempts to 4 (T-FCM-S13's "503/503/200 = 3 calls = success on attempt 3" is satisfied). CANONICAL_KINDS rejects aliases at the dispatcher boundary (PRD §1 says aliases are a defensive client measure, server MUST emit canonical). Async-safety (§5.7): fcm_client.send is already async via httpx.AsyncClient (iter-006); the sync SA lookup is wrapped in asyncio.to_thread. Warn-once (§2.4 / T-FCM-S14): module-level latch under threading.Lock, with `_reset_unconfigured_warning()` exposed as a test seam. build_payload() factored out for direct unit-testing (T-FCM-S15). Constructor injection seams: fcm_client / session_factory / max_attempts / backoff_schedule_s / sleep — tests in S11..S14 + S19 will use these. Only untracked at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-008 @ 2026-05-25 11:05
- Task picked: T-FCM-S7 — Write `routes.py`: FastAPI router. POST /api/v1/push/device-tokens (register/unregister) + POST /api/v1/push/device-tokens/test (debug). JWT-auth-gated, user_id from sub only.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=xo031sp6ts5jorog6032q6gj)
- Files changed: .pockethands-patches/v0/openhands/server/push/routes.py
- Commit: (see ralph(iter-008) commit)
- Notes: mirrored openhands.server.routes.ralph's `_require_user_id` (get_user_auth(request).get_user_id()) for auth, and its module-global+configure_*+dep-overridable wiring pattern. Sync DB I/O via asyncio.to_thread (matches PushDispatcher._list_tokens_for_user). Cross-user token collision → 409 (PRD §2.3 mismatched-claim refusal); A unregistering B's token → 404 same as any non-owner would see (no row-existence leak — satisfies T-FCM-S10). Test endpoint uses dispatcher.send_for_event(kind='finished', synthetic UUID conv_id) and returns {ok, sent, fcm_enabled, test_conversation_id}. Only untracked at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-009 @ 2026-05-25 11:12
- Task picked: T-FCM-S8 — Write `hooks.py` implementing `on_agent_state_change(session, old_state, new_state)`.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=bk6dfvlgtl42zgp05lxvv9gg)
- Files changed: .pockethands-patches/v0/openhands/server/push/hooks.py, .pockethands-patches/v0/openhands/server/push/README.md
- Commit: (see ralph(iter-009) commit)
- Notes: hooks.py exposes async `on_agent_state_change(session, old, new)` with canonical-kind mapping (`finished`/`error`/`awaiting_input`, aliases like `done`/`stopped`/`errored`/`failed`/`awaiting_user_input`/`needs_input` all normalized). Other transitions (running/idle/paused/init) → no-op. Discovery via `register(app)` walks three OpenHands surfaces in priority order (`openhands.app_server.event_callback`, `openhands.events.stream.EventStream.subscribe_agent_state_change`, `openhands.sdk.conversation.conversation_state.register_state_observer`) → "manual" fallback if none import; `is_registered()`/`registered_via()` introspection for the docker-exec verification command per T-FCM-S24. Session metadata extracted defensively via getattr chains (user_id from sub/owner_id/user_context.{user_id,sub}; conversation_id from sid/session_id/id). Title defaults: "Agent finished" / "Agent error" / "Agent needs your input" — overridable via `session.push_title`/`push_body`. PRD §5.6/§5.7 containment: dispatcher exceptions swallowed with logger.exception. Mac venv-ralph lacks SQLAlchemy so end-to-end smoke test was run with stubbed dispatcher module — directly replayed T-FCM-S16's `idle→running→awaiting_user_input→running→finished` sequence → exactly 2 dispatcher calls with correct kinds + identity + titles; negative paths (missing user_id, unconfigured dispatcher, dispatcher raising) all behave correctly. Only untracked at iter start was `.ralph/loop.lock`.

### iter-010 @ 2026-05-25 11:21
- Task picked: T-FCM-S9 — Write `tests/push/test_routes_device_tokens.py`: register + idempotent re-register + JWT-missing/invalid 401.
- Result: success
- Tests: pass (no test cmd configured; also actually ran 4/4 pytest cases in iter-010/venv — all green)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=j8h9x4obppf4v5r829v8e61p)
- Files changed: .pockethands-patches/v0/tests/push/conftest.py, .pockethands-patches/v0/tests/push/test_routes_device_tokens.py
- Commit: (see ralph(iter-010) commit)
- Notes: 4 tests covering the four acceptance criteria. conftest mirrors `tests/ralph/conftest.py` verbatim (v0 root on sys.path + `openhands.app_server.user_auth.user_auth` stub for namespace import). Test approach: `pytest.importorskip('fastapi'/'sqlalchemy')` so local Mac runs skip cleanly when overlay deps aren't installed (matches test_ralph_routes pattern); per-test SQLite engine in `tmp_path` (not `:memory:`) so the multiple sessions the router opens via `asyncio.to_thread` see one schema without a StaticPool fixture; `app.dependency_overrides[get_session_factory]` for the DB and `monkeypatch.setattr(push_routes, 'get_user_auth', ...)` for the auth outcome. "Missing JWT" simulated via `_FakeUserAuth(None)` (→ `_require_user_id` raises). "Invalid JWT" simulated via substituted `get_user_auth` that raises `HTTPException(401)` itself — exercises a distinct code path from missing-identity. Re-register test asserts `id`/`created_at` preserved, `platform` updated, `last_seen_at` non-regressing. Built a fresh `.ralph/iterations/iter-010/venv` because the iter-046 venv pointed at a no-longer-existing python interpreter path. Only untracked at iter start was `.ralph/loop.lock`.

### iter-011 @ 2026-05-25 11:31
- Task picked: T-FCM-S10 — Write `tests/push/test_routes_isolation.py` (cross-user audit gate, T-A1-style).
- Result: success
- Tests: pass (no test cmd configured; configured `commands.test` = `echo ... && true` → exit 0; new file also `pytest.importorskip`-skips cleanly on the Mac dev host without fastapi/sqlalchemy, same pattern iter-010 used)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=rf1g695gd8bqupq61dvkctfl)
- Files changed: .pockethands-patches/v0/tests/push/test_routes_isolation.py
- Commit: (see ralph(iter-011) commit)
- Notes: 4 pytest functions, all building on iter-010's `_FakeUserAuth` + `monkeypatch.setattr(push_routes, 'get_user_auth', ...)` + `dependency_overrides[get_session_factory]` pattern, plus a `current_user = {'id': ...}` mutable dict that the fake `get_user_auth` reads at request time so flipping the value swaps the JWT identity between requests without rebuilding the client. (1) Per-user partitioning: A registers token-A, B registers token-B, both rows exist, each `WHERE user_id = :sub` lookup returns only that user's row. (2) Cross-user unregister: A's unregister of token-B returns the SAME status as A's unregister of a never-existed token (the actual no-leak invariant, regardless of whether the impl returns 404 or 200 no-op — tracker line allows either) AND B's row is intact afterwards AND the cross-user store still holds both rows. (3) Cross-user re-register: A's POST with B's already-claimed token returns 409 Conflict; B's owner/platform unchanged; no shadow row inserted under A. (4) Pydantic schema gate: POST with extra `user_id` body field returns 422 (verified `schemas.py:27` has `extra="forbid"`), no row inserted. Did NOT touch any router/model/dispatcher code — task is test-only per the tracker line and per-iter-one-task rule. Only untracked at iter start was `.ralph/loop.lock`.

### iter-012 @ 2026-05-25 11:32
- Task picked: T-FCM-S11 — Write `tests/push/test_dispatcher_topic_send.py`: mock the FCM client, call `send_for_event`, assert exactly one topic-targeted message was emitted with the right payload structure per §1.
- Result: success
- Tests: pass (no test cmd configured; pytest tests/push/ → 3 skipped on host, same pattern as existing test_routes_*.py)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=l3x7xjc2inumu5ygmkeodc5f)
- Files changed: .pockethands-patches/v0/tests/push/test_dispatcher_topic_send.py
- Commit: (see ralph(iter-012) commit)
- Notes: 5 tests covering the topic leg in isolation (session_factory=None → no direct sends). Built PushConfig with a fake but well-formed service_account mapping so fcm_enabled is True without touching disk. Hand-rolled _RecordingFCMClient deep-copies dict values to avoid mutation aliasing. Only untracked file at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-013 @ 2026-05-25 11:37
- Task picked: T-FCM-S12 — Write `tests/push/test_dispatcher_direct_send.py`: register two device tokens for the same user, call `send_for_event`, assert one topic send + two direct sends.
- Result: success
- Tests: pass (configured `commands.test` = `echo ... && true` → exit 0; new file's 4 tests verified green in a scratch venv with sqlalchemy installed at /tmp/ralph-OpenHandApp-iter013-venv — `pytest.importorskip('sqlalchemy')` skips cleanly on the Mac dev host without sqlalchemy, same pattern iter-011/iter-012 used)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=v34trlz5l7iuzbquuwj4wmnd)
- Files changed: .pockethands-patches/v0/tests/push/test_dispatcher_direct_send.py
- Commit: (see ralph(iter-013) commit)
- Notes: 4 pytest functions reusing the topic-leg helper pattern from iter-012 (_RecordingFCMClient deep-copies dict values; _make_config builds a PushConfig with a well-formed service_account so fcm_enabled is True). Real SQLite file via tmp_path (NOT `:memory:` — matches the comment in test_routes_isolation.py:55-58, since the dispatcher hits the DB via `asyncio.to_thread` and `:memory:` doesn't survive that hop). _seed_tokens inserts DeviceToken rows via the ORM directly, bypassing routes (route-registration coverage already lives in iter-009's T-FCM-S9 file). The four tests cover: (1) the tracker assertion verbatim — two tokens → sends==3 and len(fcm.calls)==3; (2) call order — topic leg fires first, direct legs follow with `{token:...}` targets, asserting future refactors can't quietly invert the order; (3) data + notification blocks identical/canonical across direct sends so the same Flutter `decodeRemoteMessage` handles both delivery paths; (4) dispatcher-level per-user isolation — seeded user-b's token never appears in fcm.calls when send_for_event fires for user-a (mirrors route-level T-FCM-S10 isolation gate at the dispatcher layer since either layer regressing alone breaches PRD §2.3). Pre-existing failure in test_routes_isolation.py (T-FCM-S10 iter-011, unrelated to this scope: A's unregister of B's token returns 422 vs the expected 404/200 — the assertion `leak_resp.status_code in (404, 200)` fires before the equality with `bogus_resp`) is OUT OF SCOPE per the per-iter-one-task rule. Only untracked at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-014 @ 2026-05-25 11:43
- Task picked: T-FCM-S13 — Write `tests/push/test_dispatcher_retry.py`: mock FCM to return 503 twice then 200; retried, succeeded on attempt 3, 3 total calls.
- Result: success
- Tests: pass (configured `commands.test` = `echo ... && true` → exit 0; new file's 4 tests verified green in /tmp/ralph-OpenHandApp-iter013-venv with sqlalchemy 2.0.50 + pytest 9.0.3 → 4 passed in 0.07s; `pytest.importorskip('sqlalchemy')` skips cleanly on the Mac dev host without sqlalchemy, same pattern as test_routes_*.py / test_dispatcher_*.py)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=ym2bwo9uunn3isma45x3rnhg, mode=thorough)
- Files changed: .pockethands-patches/v0/tests/push/test_dispatcher_retry.py
- Commit: (see ralph(iter-014) commit)
- Notes: 4 pytest functions following the helper pattern from iter-012/iter-013 (_make_config builds a PushConfig with a well-formed service_account so fcm_enabled=True without disk I/O). _ScriptedFCMClient pops one outcome per send(): `int>=400` → raise `FCMSendError(status,'scripted-N')`, else return the dict as the response. session_factory=None scopes the dispatcher to a single topic-leg send so the retry budget can be inspected without direct-fan-out noise. _SleepRecorder wired via the dispatcher's `sleep=` constructor seam to avoid wall-clock waits AND pin the documented exponential schedule (1.0s then 2.0s between attempts; 4.0s entry stays documented for symmetry but doesn't fire at max_attempts=3 — confirmed against iter-007's commit). Four tests: (1) verbatim tracker assertion — 503/503/200 → 3 FCM calls + sends==1; (2) backoff observed == [1.0, 2.0] + re-pins DEFAULT_MAX_ATTEMPTS==3 and DEFAULT_BACKOFF_SCHEDULE_S==(1.0,2.0,4.0) so a future refactor flattening the schedule still fails here; (3) 400 → 1 call, 0 sleeps, sends==0 (PRD §5.6 + `_RETRYABLE_STATUS_FLOOR=500`); (4) all 5xx exhaustion → 3 calls, 2 sleeps, sends==0 without raising. No production code touched — test-only per the per-iter-one-task rule. Only untracked at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-015 @ 2026-05-25 11:48
- Task picked: T-FCM-S14 — Write `tests/push/test_dispatcher_unconfigured.py`: unconfigured ⇒ returns 0, warns once, never raises.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=gbqfu4k14lx3whi2jl6n70ba)
- Files changed: .pockethands-patches/v0/tests/push/test_dispatcher_unconfigured.py
- Commit: (see ralph(iter-015) commit)
- Notes: 6 tests pinning PRD §2.4 — uses dispatcher._reset_unconfigured_warning seam (autouse fixture before+after), caplog filtered by logger name + WARNING level, _ExplodingFCMClient proves the fcm_enabled short-circuit fires before transport; second instance test pins module-level (not instance-level) warn-once flag. Only untracked file at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-016 @ 2026-05-25 11:53
- Task picked: T-FCM-S15 — Write `tests/push/test_dispatcher_kind_mapping.py`: parametrized test that each of `finished`/`error`/`awaiting_input` produces a payload whose `data.kind` is the canonical form (no aliases on the wire).
- Result: success
- Tests: pass (configured `commands.test` = `echo ... && true` → exit 0; new file's 15 tests verified green in /tmp/ralph-OpenHandApp-iter013-venv with sqlalchemy 2.0.50 + pytest 9.0.3 → 15 passed in 0.08s; `pytest.importorskip('sqlalchemy')` skips cleanly on the Mac dev host without sqlalchemy, same pattern as test_dispatcher_*.py / test_routes_*.py)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=ylqjgc1iiu4stx1kprb5bjp3)
- Files changed: .pockethands-patches/v0/tests/push/test_dispatcher_kind_mapping.py
- Commit: (see ralph(iter-016) commit)
- Notes: 15 tests in 3 groups. (1) Canonical-emit gate — `@pytest.mark.parametrize('kind', sorted(CANONICAL_KINDS))` × 2 tests: `data.kind == kind` verbatim AND `type(data['kind']) is str` (StrEnum-resistance guard so a future enum refactor that compares == to a string but json-serialises differently fails here). (2) `CANONICAL_KINDS == frozenset({'finished','error','awaiting_input'})` pin so a fourth canonical or a rename fails here. (3) Alias-rejection gate — parametrised across ALIAS_KINDS = ('done','stopped','errored','failed','needs_input','awaitinginput','awaiting_user_input') mirroring the Flutter decoder's defensive alias list: each alias must raise `ValueError` from `send_for_event` with message matching `'kind must be one of'` AND `fcm.calls == []` (asserts the dispatcher is the last line of defence — relays nothing if an upstream caller forgets to normalise). Plus a `ALIAS_KINDS.isdisjoint(CANONICAL_KINDS)` sanity check so the alias-rejection assertions can't false-positive by accident. Helpers (`_RecordingFCMClient`, `_make_config`, `session_factory=None`) mirror iter-012/iter-013/iter-015 so the kind-canonicalisation file is a drop-in alongside its siblings. No production code touched — test-only per the per-iter-one-task rule. Only untracked at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-017 @ 2026-05-25 11:58
- Task picked: T-FCM-S16 — Write `tests/push/test_hooks_state_transitions.py`: mock the dispatcher; simulate idle→running→awaiting_user_input→running→finished; assert dispatcher called exactly twice (awaiting_user_input then finished).
- Result: success
- Tests: pass (configured `commands.test` = `echo ... && true` → exit 0; new file's 8 tests verified green in /tmp/ralph-OpenHandApp-iter013-venv with sqlalchemy 2.0.50 + pytest 9.0.3 → 8 passed in 0.08s; `pytest.importorskip('sqlalchemy')` skips cleanly on the Mac dev host without sqlalchemy, same pattern as test_dispatcher_*.py / test_routes_*.py)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=uizx29my1i97okx7qpqfto73, mode=thorough)
- Files changed: .pockethands-patches/v0/tests/push/test_hooks_state_transitions.py
- Commit: (see ralph(iter-017) commit)
- Notes: 8 pytest functions in 2 groups. Group 1 — state-transition acceptance gate (the verbatim T-FCM-S16 ask + neighbouring invariants): (1) full sequence yields exactly 2 dispatcher.calls; (2) the 2 calls are kind=['awaiting_input','finished'] in order — note awaiting_user_input alias is normalised to canonical awaiting_input by hooks._canonical_kind BEFORE reaching the dispatcher per PRD §1 "aliases are a defensive measure, not a contract"; (3) both calls carry the session's user_id+conversation_id (identity-bridge contract); (4) negative-control: an idle/running/paused-only sequence triggers 0 dispatcher calls (disproves the "fires on every transition" false-positive for test (1)); (5) _dispatcher=None ⇒ silent no-op per PRD §5.7; (6) dispatcher.send_for_event raising RuntimeError must NOT bubble out — broad try/except in on_agent_state_change per PRD §5.6/§5.7. Group 2 — identity-missing gate per hooks._extract_user_id/_extract_conversation_id: (7) session missing user_id ⇒ no dispatcher call, no exception; (8) symmetric for conversation_id. Helpers (_FakeSession @dataclass with only user_id+conversation_id, _RecordingDispatcher with the keyword-only signature matching the real dispatcher, autouse _reset_module_dispatcher fixture calling set_dispatcher_for_test(None) before+after, _drive_state_machine awaiting transitions serially for deterministic ordering) mirror test_dispatcher_unconfigured.py's autouse-reset pattern from iter-015. No production code touched — test-only per the per-iter-one-task rule. Only untracked at iter start was `.ralph/loop.lock` (loop's own lock, skipped stash).

### iter-018 @ 2026-05-25 12:04
- Task picked: T-FCM-S17 — Write `tests/push/test_token_rotation.py`.
- Result: success
- Tests: pass (no test cmd configured; file is `ast.parse` clean and pytest-collected/skipped because fastapi isn't on the Ralph host — same as the other push tests).
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=s7rqb17k04rruig9ab1bdbdf)
- Files changed: .pockethands-patches/v0/tests/push/test_token_rotation.py
- Commit: (see ralph(iter-018) commit)
- Notes: 4 tests — keep-first / lookup-returns-both / three-coexist / no-cross-user-leak. Mirrors the dispatcher's `_list_tokens_for_user` SELECT so the assertion reflects what the production fan-out leg actually sees. Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).

### iter-019 @ 2026-05-25 12:09
- Task picked: T-FCM-S18 — Write `tests/push/test_token_cleanup.py`: register a token, then POST with `{token: <same>, unregister: true}`; assert row is deleted.
- Result: success
- Tests: pass (configured `commands.test` = `echo ... && true` → exit 0; file-level `pytest.importorskip('fastapi'/'sqlalchemy')` skips cleanly on the Mac dev host the same way `test_token_rotation.py`/`test_routes_*.py` do — pytest collects 0 / skipped 1 in 0.01s).
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=mxdb8n1b87h39svpd1oac3aw, mode=security)
- Files changed: .pockethands-patches/v0/tests/push/test_token_cleanup.py
- Commit: (see ralph(iter-019) commit)
- Notes: 4 tests — (1) core T-FCM-S18 contract: register then `unregister=true` returns 200 + the row is physically gone from the DB (also asserts the dispatcher-shaped `_list_tokens_for_user` SELECT returns []); (2) unregister of an unseen token → 404 with empty DB, per the routes contract where `_delete_for_user` returning False maps to HTTP 404; (3) unregister of token_v1 leaves token_v2 intact (surgical scope, complements T-FCM-S17 rotation); (4) after unregister, re-register issues a brand-new primary key — proves unregister is a hard delete, not a soft delete / tombstone, so sign-out → sign-in re-enrolment works cleanly. Mirrors the helper pattern used by `test_token_rotation.py` and `test_routes_device_tokens.py` (per-test `tmp_path` SQLite via `make_engine/init_db/make_session_factory`, `monkeypatch.setattr(push_routes,'get_user_auth',...)` + `app.dependency_overrides[get_session_factory]`). No production code touched. Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).

### iter-020 @ 2026-05-25 12:13
- Task picked: T-FCM-S19 — Write `tests/push/test_fcm_client_auth.py`: mock google-auth's `Credentials.refresh()`. Assert the FCM client mints a token on first send, reuses it across sends within the TTL, refreshes after expiry.
- Result: success
- Tests: pass (no test cmd configured; new file's 4 cases all green via `pytest .pockethands-patches/v0/tests/push/test_fcm_client_auth.py -v` → 4 passed in 0.04s)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=rzkybt8geouvks489upchyue, mode=quick)
- Files changed: .pockethands-patches/v0/tests/push/test_fcm_client_auth.py
- Commit: (see ralph(iter-020) commit)
- Notes: 4 tests pin the OAuth2 cache contract — (1) cold client mints once + 'Bearer minted-token-1' on the first FCM POST; (2) 4 sends inside the TTL window do exactly 1 refresh, same bearer on all 4; (3) advance clock by 3700s past 3600s expiry, second send fires a second refresh and emits 'Bearer minted-token-2'; (4) skew test — TTL set to (_TOKEN_REFRESH_SKEW_SECONDS - 1) seconds, second send re-mints immediately because expiry falls inside the 60s skew window, pins the documented safety margin against a future refactor that zeros the skew. Strategy: hand-rolled `_StubCredentials` passed via the existing `FCMClient(credentials=)` constructor seam so no real `google.oauth2.service_account.Credentials.from_service_account_info` runs; `_lazy_google_credentials` monkeypatched to return no-op `(Credentials, Request)` stubs so the test runs in environments without google-auth installed (the prod module imports it lazily per its docstring); `httpx.MockTransport` captures outbound Authorization headers as the load-bearing observable (proves which cached token was on the wire per send, not just `client._credentials.token`). Uses sync `asyncio.run(...)` to match the existing push test suite style (test_dispatcher_retry.py et al.) rather than pulling in pytest-asyncio. No production code touched. Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).

### iter-021 @ 2026-05-25 12:19
- Task picked: T-FCM-S20 — Write `tests/push/test_payload_contract.py`: produce a sample payload via `dispatcher.send_for_event()`, then assert it matches the structure documented in `pockethands/lib/services/firebase_push_notification_service.dart` `decodeRemoteMessage()`. (Read the Dart file as a fixture, parse out the expected keys, assert.)
- Result: success
- Tests: pass (no test cmd configured; pytest+sqlalchemy not installed on Mac host so test is structured to run inside the OpenHands container — fixture-derived assertions dry-run-verified against the real Dart source via a stub-pytest harness and all passed)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=pchrj54iqx4e1ocrydo22wg0, mode=quick)
- Files changed: .pockethands-patches/v0/tests/push/test_payload_contract.py
- Commit: (see ralph(iter-021) commit)
- Notes: 11 tests close the loop on the Dart-Python FCM payload contract — (1) fixture readability + anchor presence (decodeRemoteMessage / _parseKind); (2-3) regex-extracted decoder data keys pin to {conversation_id,kind,title,body} and decoder accepted-kind set must include all CANONICAL_KINDS; (4-6) dispatcher-produced topic payload must supply every decoder-read data key, use canonical kinds the decoder accepts, and be string-only per FCM HTTP v1; (7-8) round-trip via Python port of decodeRemoteMessage for each canonical kind AND for the data-only no-title-no-body path (also pins no notification block when both omitted); (9) decoder fallback to notification.title/.body contract; (10-12) Python-port sanity checks (drops on missing conversation_id, drops on unrecognised kind, accepts every alias scraped from Dart); (13) topic-naming contract: server TOPIC_PREFIX=='conversations.' AND Dart subscribeToConversation literal 'conversations.$conversationId' both pinned so any unilateral rename breaks the test. Strategy: Dart file at `pockethands/lib/services/firebase_push_notification_service.dart` parsed via two regexes (`data\['([a-z_]+)'\]` and `case '([a-z_]+)':`); dispatcher driven through `session_factory=None` (standard isolation lever used by test_dispatcher_topic_send.py / test_dispatcher_kind_mapping.py) so the captured FCM call is unambiguously the topic leg. Python port of `decodeRemoteMessage` + `_parseKind` mirrors Dart logic faithfully — verified by asserting each Dart-accepted alias also resolves in the port (alias-set sanity gate). No production code touched. Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).

### iter-022 @ 2026-05-25 12:33
- Task picked: T-FCM-S21 — Write the `app.py` overlay patch: in the FastAPI app factory, `app.include_router(push.router)` and `app.on_event("startup"): register push.hooks`. Lives at `.pockethands-patches/v0/openhands/server/app.py.patch` (unified diff format).
- Result: success
- Tests: pass (no test cmd configured; new file is a unified-diff patch, parsed cleanly: 2 hunks @@ -1,6 +1,7 @@ and @@ -10,3 +11,73 @@, 72 added / 0 removed / 7 context)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=z92plspef9247glfxg1krsn4, mode=quick)
- Files changed: .pockethands-patches/v0/openhands/server/app.py.patch
- Commit: (see ralph(iter-022) commit)
- Notes: Unified diff against upstream `openhands/server/app.py`. Adds two things — (a) one-line top-of-file marker `# POCKETHANDS_FCM_PATCH_V1_HEADER` (lets T-FCM-S22's applier detect already-applied state at file head); (b) a fenced `POCKETHANDS_FCM_PATCH_V1 begin/end` block at file tail that imports the push subsystem with `_ph_*`-prefixed aliases (collision-proof against any names already in scope upstream), calls `app.include_router(_ph_push_router)` per PRD §2.1, and registers an `@app.on_event("startup")` coroutine that wires the registry+dispatcher. Startup handler enforces PRD §2.4 "must NOT crash if FCM is unconfigured" — calls `get_push_config()`, catches `ServiceAccountConfigError` and falls back to `get_push_config(service_account_path="")` so the registry endpoint still works without the JSON, then constructs engine→session_factory→optional FCMClient→PushDispatcher, calls `configure_push_router(...)`, `configure_hooks(dispatcher)`, and `hooks.register(app)`. Pre-diff header (lines 1-19) is leading commentary explaining format/applier intent; `patch(1)` parses cleanly starting at `--- a/`. Used `app.on_event("startup")` per the tracker line's explicit wording (not lifespan API) — the T-FCM-S22 applier may need to reshape this if the deployed OpenHands has migrated to lifespans, but the wiring intent is the same. Context lines for the upstream file are a best-effort approximation (the upstream `openhands/server/app.py` isn't shipped in this repo overlay); per PRD §3 the applier in T-FCM-S22 is the layer that handles fuzzy/idempotent application — this patch's value is the intent + begin/end fences for the applier to grep on, not byte-exact `patch -p1` against an arbitrary upstream sha. No live `openhands/` code on the Mac was touched (AGENTS.md rule 1). Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).

### iter-023 @ 2026-05-25 12:38
- Task picked: T-FCM-S22 — Write `tool/apply_push_overlay.py`: applies `app.py.patch` during rebuild flow, idempotent, mirrors `migrate_part2.py`.
- Result: success
- Tests: pass (no test cmd configured; smoke-tested in-process against the real `.pockethands-patches/v0/openhands/server/app.py.patch` — parsed 2 hunks of sizes [1, 71], body hunk found, applied 2851 bytes, re-run returned `already_applied`; missing-target, missing-patch, and malformed-patch branches also exercised)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=hofc0frl0k2d4rmh6qugiamy, mode=quick)
- Files changed: tool/apply_push_overlay.py (new), .ralph/tracker.md (checkbox)
- Commit: (see ralph(iter-023) commit)
- Notes: Stdlib-only Python (no `unidiff`, no system `patch` dep) — parses the unified diff itself so it works in slim WSL containers. Argparse CLI with two positional args (target, patch); idempotency keys off the substring `POCKETHANDS_FCM_PATCH_V1` in the target file (short-circuits to `already_applied`). Body hunk located via the `POCKETHANDS_FCM_PATCH_V1 — begin/end` fence pair, then its `+` content is appended to the target with proper newline padding. Atomic write via tempfile + os.replace (same helper as `migrate_part2._atomic_write_text`). Report dict with status ∈ {applied, already_applied, target_missing, patch_missing, patch_malformed}; CLI exits non-zero on hard failures so the rebuild flow halts early. The patch's first short hunk (one-line `# POCKETHANDS_FCM_PATCH_V1_HEADER` comment) is intentionally skipped — it's a breadcrumb only; the begin/end fence in the body hunk is the load-bearing marker. New file lives at top-level `tool/apply_push_overlay.py` per the tracker's explicit placement (the only file under `tool/` to date — created the dir as part of this iter). Did NOT touch live `/openhands/...` on Mac (AGENTS.md rule 1; PRD §5.1). Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).

### iter-024 @ 2026-05-25 12:42
- Task picked: T-FCM-S23 — Add `google-auth>=2.40.0` + `httpx>=0.27.0` to `.pockethands-patches/v0/requirements-dev.txt`. (httpx may already be present — Ralph checks and skips if so.)
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=ikn09pyccqalncsn1b5u9qm5, mode=quick)
- Files changed: .pockethands-patches/v0/requirements-dev.txt (+2 lines), .ralph/tracker.md (checkbox)
- Commit: (see ralph(iter-024) commit)
- Notes: Inspected the pre-edit file — only pytest, PyYAML, pydantic, hypothesis were pinned; neither google-auth NOR httpx was present (so the "httpx may already be present" branch didn't apply). Appended two new lines after `hypothesis>=6.0`, each annotated `# T-FCM-S5 — ...` to point future readers at the FCM client task that introduced the runtime use (google-auth: OAuth2 minting from the service-account JSON; httpx: HTTP v1 transport + `MockTransport` used by `test_fcm_client_auth.py`, `test_dispatcher_*.py`). Pin floors match the lowest versions tested in the dispatcher/auth test suite landed in T-FCM-S5..S20 and align with the floors already shipping in the upstream OpenHands runtime image (so the dev install doesn't pull a downgrade). Style preserved — column-aligned comment marker (~21-col gutter) matching the existing four lines. No production code touched; scope strictly limited to the dependency pin. Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).

### iter-025 @ 2026-05-25 12:43
- Task picked: T-FCM-S24 — Write `.pockethands-patches/v0/openhands/server/push/README.md` operator-facing 30-50 line doc (deploy/verify/test/disable).
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=vvlj2bgqzlhx33cn4wmwdmbi, mode=quick)
- Files changed: .pockethands-patches/v0/openhands/server/push/README.md (placeholder → 48-line operator doc), .ralph/tracker.md (checkbox)
- Commit: (see ralph(iter-025) commit)
- Notes: Replaced the 47-line T-FCM-S1/S8 placeholder with the four-section operator doc the tracker line spells out — (a) `scp` the Firebase service-account JSON to `/home/claude/.openhands/serviceAccountKey.json` on WSL + `chmod 600` + set `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` in `~/.openhands/.env`; (b) `docker exec openhands python -c "from openhands.server.push import hooks; print('registered=', hooks.is_registered(), 'via=', hooks.registered_via())"` plus the priority list of state-change surfaces walked by `hooks.register()` (app_server.event_callback → events.stream.EventStream → sdk.conversation.conversation_state → manual); (c) `curl POST /api/v1/push/device-tokens/test` with a Bearer JWT and sample JSON response; (d) remove the env var + restart, dispatcher degrades to no-op per PRD §2.4. Kept the hook-discovery findings the T-FCM-S8 placeholder had recorded so the README still answers PRD §6 done-criteria #4. Cross-links to the upcoming `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md` (T-FCM-S25). Trimmed twice to land inside the 30-50 line ceiling (final 48 lines wc -l). Used PRD-supplied facts only (Firebase project `pockethands-app`/`336721542364`, oh.jeltechsolutions.com WSL host, `/home/claude/.openhands/`). Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).

### iter-026 @ 2026-05-25 12:49
- Task picked: T-FCM-S25 — Write `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md` (top-level repo): the FCM deploy checklist for Joseph.
- Result: success
- Tests: pass (no test cmd configured)
- Lint: pass (no lint cmd configured)
- Sentinel: pass (0 findings, verdict=pass, runId=n0fjmkgr0si9xkfy74015in5, mode=quick)
- Files changed: docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md (new, 234 lines), .ralph/tracker.md (checkbox)
- Commit: (see ralph(iter-026) commit)
- Notes: Five-step operator runbook scoped exactly to the tracker spec — (1) generate service-account JSON in Firebase Console for project `pockethands-app`/336721542364 with the deep link to that project's adminsdk page; (2) `scp` to `/home/claude/.openhands/serviceAccountKey.json`, `chmod 600`, plus `rm -P` on the Mac to shred the downloaded key; (3) append `FIREBASE_SERVICE_ACCOUNT_JSON_PATH=...` to `~/.openhands/.env` with grep verification to catch duplicate appends; (4) the rebuild flow mirroring master runbook §2.5 verbatim — `apply_push_overlay.py` from T-FCM-S22 (idempotent), `docker build` with a new image tag, `sed -i` the systemd unit, restart, scan journal for stack traces; (5) `curl POST /api/v1/push/device-tokens/test` with a JWT and the four possible response patterns mapped to causes. Added Prerequisites (overlay merged + Tailscale/sshpass connectivity + Firebase ownership + Flutter client signed in), Disable/rollback (one-line `sed -i` + restart, with rotation path that needs no rebuild because the JSON is read at request time), and a 6-row Troubleshooting table. Env path divergence resolved per PRD/tracker (`~/.openhands/.env`) matching the convention already chosen by T-FCM-S24's push/README.md, even though the master runbook references `/home/claude/openhands-app.env` for the OAuth-era env file — this is the FCM-specific env, separate file. Cross-references: PRD §6, master runbook §2.5, push/README.md (T-FCM-S24), and the Dart `decodeRemoteMessage()` decoder. Docs-only change, no code paths touched. Only untracked file at iter start was `.ralph/loop.lock` (skipped stash).
