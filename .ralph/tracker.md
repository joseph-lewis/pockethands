# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **T-FCM-S1** — Create the `.pockethands-patches/v0/openhands/server/push/` directory with empty `__init__.py` + a 5-line `README.md` placeholder. (Confirms patch overlay path is right; no logic.)
- [x] **T-FCM-S2** — Write `models.py`: SQLAlchemy `DeviceToken` model with columns `id PK`, `user_id (str, indexed)`, `fcm_token (str, unique)`, `platform (str: android/ios/web)`, `created_at`, `last_seen_at`. UNIQUE constraint on `fcm_token`. Migration glue compatible with existing OpenHands DB stack (alembic if used, else create_all).
- [x] **T-FCM-S3** — Write `schemas.py`: `RegisterTokenRequest { token: str, platform: str, unregister: bool = False }`, `RegisterTokenResponse { ok: bool }`. Pydantic v2.
- [x] **T-FCM-S4** — Write `config.py`: reads `FIREBASE_SERVICE_ACCOUNT_JSON_PATH`, `POCKETHANDS_FCM_DB_PATH` (default `~/.openhands/push.db`). Validates the JSON parses + has the required keys (`project_id`, `private_key`, `client_email`).
- [x] **T-FCM-S5** — Write `fcm_client.py`: Firebase HTTP v1 client. Mints OAuth2 tokens from the service account JSON (cached, refreshed before expiry). One method: `send(message: dict) -> dict`. Mocks the network layer for tests via `httpx.MockTransport`.
- [x] **T-FCM-S6** — Write `dispatcher.py`: `PushDispatcher.send_for_event(user_id, conversation_id, kind, title=None, body=None)`. Looks up tokens, builds the payload per §1, calls `fcm_client.send()` once for the topic + once per direct token. Retry-with-backoff on FCM 5xx (3 attempts, exponential 1s/2s/4s). Returns a count of successful sends.
- [x] **T-FCM-S7** — Write `routes.py`: FastAPI router. Two endpoints: `POST /api/v1/push/device-tokens` (register/unregister), `POST /api/v1/push/device-tokens/test` (debug). Both auth-gated via existing OpenHands JWT dep. User-id from `sub` claim ONLY (per §2.3 — must NOT accept a body `user_id` field).
- [x] **T-FCM-S8** — Write `hooks.py`: implements `on_agent_state_change(session, old_state, new_state)` that calls `dispatcher.send_for_event()` for the three watched states. Uses the existing OpenHands hook registration surface — discover from the live code at runtime; record the discovered hook entry point in `README.md`.
- [x] **T-FCM-S9** — Write `tests/push/test_routes_device_tokens.py`: register a token via POST → 200 ok + row in DB. Re-register same token → 200 ok + same row updated (no dup). JWT missing → 401. JWT invalid → 401.
- [x] **T-FCM-S10** — Write `tests/push/test_routes_isolation.py`: two JWTs A + B. A registers token_A. B registers token_B. Asserts: A's lookup never sees token_B and vice versa. A's unregister with `{token: token_B}` 404s or no-ops (doesn't leak whether the row exists). (T-A1-style audit gate.)
- [x] **T-FCM-S11** — Write `tests/push/test_dispatcher_topic_send.py`: mock the FCM client, call `send_for_event`, assert exactly one topic-targeted message was emitted with the right payload structure per §1.
- [x] **T-FCM-S12** — Write `tests/push/test_dispatcher_direct_send.py`: register two device tokens for the same user, call `send_for_event`, assert one topic send + two direct sends.
- [x] **T-FCM-S13** — Write `tests/push/test_dispatcher_retry.py`: mock FCM to return 503 twice then 200. Assert the dispatcher retried, succeeded on attempt 3, total 3 calls.
- [x] **T-FCM-S14** — Write `tests/push/test_dispatcher_unconfigured.py`: unset `FIREBASE_SERVICE_ACCOUNT_JSON_PATH`. Call `send_for_event`. Assert: returns 0, logs a warning ONCE per process, does NOT raise.
- [x] **T-FCM-S15** — Write `tests/push/test_dispatcher_kind_mapping.py`: parametrized test that each of `finished` / `error` / `awaiting_input` produces a payload whose `data.kind` is the canonical form (no aliases on the wire).
- [x] **T-FCM-S16** — Write `tests/push/test_hooks_state_transitions.py`: mock the dispatcher. Simulate the agent state machine going through `idle` → `running` → `awaiting_user_input` → `running` → `finished`. Assert the dispatcher was called exactly twice (once for `awaiting_user_input`, once for `finished`).
- [x] **T-FCM-S17** — Write `tests/push/test_token_rotation.py`: register token_v1 for user A, then register token_v2 for the same user. Assert: user A's lookup returns both tokens (FCM rotates the token periodically — multiple devices per user is supported). Old `token_v1` is NOT deleted just because a new one was registered.
- [x] **T-FCM-S18** — Write `tests/push/test_token_cleanup.py`: register a token, then POST with `{token: <same>, unregister: true}`. Assert row is deleted.
- [x] **T-FCM-S19** — Write `tests/push/test_fcm_client_auth.py`: mock google-auth's `Credentials.refresh()`. Assert the FCM client mints a token on first send, reuses it across sends within the TTL, refreshes after expiry.
- [x] **T-FCM-S20** — Write `tests/push/test_payload_contract.py`: produce a sample payload via `dispatcher.send_for_event()`, then assert it matches the structure documented in `pockethands/lib/services/firebase_push_notification_service.dart` `decodeRemoteMessage()`. (Read the Dart file as a fixture, parse out the expected keys, assert.)
- [x] **T-FCM-S21** — Write the `app.py` overlay patch: in the FastAPI app factory, `app.include_router(push.router)` and `app.on_event("startup"): register push.hooks`. Lives at `.pockethands-patches/v0/openhands/server/app.py.patch` (unified diff format).
- [ ] **T-FCM-S22** — Write `tool/apply_push_overlay.py`: a small Python script that applies the `app.py.patch` during the rebuild flow. Idempotent (check for marker comment before re-applying). Mirrors the pattern in `.pockethands-patches/v0/openhands/agent_provisioning/migrate_part2.py`.
- [ ] **T-FCM-S23** — Add `google-auth>=2.40.0` + `httpx>=0.27.0` to `.pockethands-patches/v0/requirements-dev.txt`. (httpx may already be present — Ralph checks and skips if so.)
- [ ] **T-FCM-S24** — Write `.pockethands-patches/v0/openhands/server/push/README.md`: operator-facing 30-50 line doc covering: (a) how to drop the Firebase service-account JSON onto the WSL host (`scp` from Mac, chmod 600, env var path), (b) how to verify the hook is registered (`docker exec ... python -c "from openhands.server.push import hooks; print(hooks.is_registered())"`), (c) how to fire a test push (`curl POST /api/v1/push/device-tokens/test` with a real JWT), (d) how to disable (`unset FIREBASE_SERVICE_ACCOUNT_JSON_PATH` + restart).
- [ ] **T-FCM-S25** — Write `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md` (top-level repo, NOT under .pockethands-patches): the deployment checklist for Joseph. Includes: (1) generate Firebase service-account JSON in console, (2) scp it to WSL with `chmod 600`, (3) set the env var in `~/.openhands/.env` on WSL, (4) run the rebuild flow per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5, (5) verify with the `/test` endpoint.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
