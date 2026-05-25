# PocketHands — FCM Server-Side Plan

> **Status:** Draft for Ralph (queued 2026-05-24, second attempt — first PRD on 2026-05-22 was lost when ralph re-scaffolded the branch).
> **Scope:** Server-side OpenHands work to make Firebase Cloud Messaging push notifications actually fire on `finished` / `error` / `awaiting_input` agent state transitions.
> **Out of scope:** All client-side / Flutter work. That's done — see `pockethands/docs/FCM_FIREBASE_SETUP.md`.
> **Working directory for all patches:** `.pockethands-patches/v0/` on the Mac repo (per AGENTS.md rule 1 — NEVER edit live `/openhands/...` Python on Mac. New endpoints and services land as overlay patches that the WSL rebuild flow applies.)
> **Test directory:** `.pockethands-patches/v0/tests/push/` (new) — pytest unit tests live next to the patches, get copied into the OpenHands container during the rebuild flow, and run as part of CI there.

---

## §0 — What "done" looks like

When this PRD is fully merged + the WSL rebuild has been run + the Firebase service-account JSON has been dropped on the server, **any iteration of any agent on `oh.jeltechsolutions.com` that reaches a `finished` / `error` / `awaiting_user_input` state must cause Joseph's phone (and any other registered device) to receive an FCM push within 5 seconds**, with a payload that the existing Flutter `FirebasePushNotificationService.decodeRemoteMessage()` decoder accepts unchanged.

This PRD does NOT require the server-side Firebase service-account JSON to actually be on the server. It produces all the code that USES the JSON; the JSON itself is a one-line scp the human will do after Ralph finishes.

---

## §1 — Payload contract (set in stone, do not deviate)

Client decoder (already shipped): `pockethands/lib/services/firebase_push_notification_service.dart` lines 220-260 (function `decodeRemoteMessage`).

**Required fields in `data` block:**

| Field | Type | Required | Notes |
|---|---|---|---|
| `conversation_id` | string (UUID) | yes | If null/empty client drops the message |
| `kind` | string enum | yes | One of `finished` / `error` / `awaiting_input`. Aliases accepted client-side: `done`/`stopped` → `finished`, `errored`/`failed` → `error`, `needs_input`/`awaitinginput` → `awaiting_input`. SERVER MUST USE THE CANONICAL FORMS — aliases are a defensive measure, not a contract. |
| `title` | string | optional | Falls back to FCM `notification.title` if absent |
| `body` | string | optional | Falls back to FCM `notification.body` if absent |

**Optional `notification` block** (OS renders this automatically — required only if you want the system tray notification when app is killed):

```json
{
  "notification": { "title": "Agent finished", "body": "5 files changed" },
  "data": {
    "conversation_id": "550e8400-e29b-41d4-a716-446655440000",
    "kind": "finished",
    "title": "Agent finished",
    "body": "5 files changed"
  }
}
```

**Topic vs device-token send strategy:**
- **Primary:** topic-based send to `conversations.<conversation_id>`. The client subscribes itself to per-conversation topics in `FirebasePushNotificationService.subscribeToConversation`. This is fan-out-on-FCM — server doesn't need to know which devices.
- **Secondary fallback:** direct device-token send. Required for the cold-start case (a conversation the device has never subscribed to — e.g. a server-initiated agent run with no prior phone interaction). The server keeps a `{user_id → [fcm_tokens]}` map for this.

---

## §2 — Architecture (must read before implementing)

### 2.1 Two new endpoints

1. `POST /api/v1/push/device-tokens` — client registers/updates its FCM token. Auth-gated (Bearer JWT). Stores `{user_id (from JWT sub), fcm_token, platform, last_seen}` in a small SQLite table on the OpenHands server.
2. `POST /api/v1/push/device-tokens/test` — server-side debug endpoint that sends a test push to all of the calling user's registered tokens. Used by §6.

### 2.2 One new session hook

Plug into OpenHands' existing **`Stop` / agent-state-change hook surface** (live code in `openhands/runtime/...`; the exact hook entry point is for Ralph to discover during impl — Ralph MUST NOT edit live `openhands/` files on Mac, only write its discovery findings into a patch). When an agent's state transitions to one of the three "should-notify" states, the hook calls `PushDispatcher.send_for_event(user_id, conversation_id, kind, title, body)`.

The dispatcher:
1. Looks up the user's registered FCM tokens from the SQLite table (`device_tokens.db`).
2. Sends a topic-based message to `conversations.<id>` (covers the user's currently-subscribed devices).
3. ALSO sends one direct send per token in the user's list (covers cold-start / unsubscribed devices). Idempotent at FCM — duplicate sends to the same device collapse client-side via the FCM dedup window.

### 2.3 Per-user isolation (per AGENTS.md rule 3 — non-negotiable)

The endpoints must:
- Read `user_id` from the JWT `sub` claim ONLY. Never trust a `user_id` body field.
- Refuse any operation that would let user A see / modify user B's tokens. The SQLite query for "my tokens" must `WHERE user_id = :sub`.
- Refuse to register a token with mismatched user_id (e.g. a `Bearer` token for user A trying to claim user B's device).

A T-A1-style audit test must exist that asserts: with two test JWTs A and B, A cannot read / overwrite / delete B's token row.

### 2.4 FCM credentials

The server uses Firebase's HTTP v1 API (NOT the deprecated legacy server key). This requires a **Firebase service account JSON** loaded via the env var `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` pointing at a file path on the WSL host. The file is mounted into the OpenHands container via the existing `docker-compose.yml` overlay — Ralph must add the volume mount + env var line.

**Ralph MUST NOT fail the loop if the env var is unset or the file is missing** — instead, the dispatcher should log a single warning per service start ("FCM not configured — pushes disabled") and degrade to no-op. This keeps the server bootable on dev hosts without Firebase, and keeps the existing chat flow unaffected by FCM outages.

The Firebase project to target: **`pockethands-app`** (project number `336721542364`). The service account JSON can be generated by Joseph in the Firebase Console → Project Settings → Service Accounts → "Generate new private key".

---

## §3 — File layout (final state Ralph must produce)

```
.pockethands-patches/v0/
  openhands/server/push/
    __init__.py
    routes.py                 # FastAPI router: POST /push/device-tokens, POST /push/device-tokens/test
    models.py                 # SQLAlchemy models for the device_tokens table
    schemas.py                # Pydantic request/response shapes
    dispatcher.py             # PushDispatcher: send_for_event(), topic + direct fan-out, retry-with-backoff
    fcm_client.py             # Firebase HTTP v1 API client (auth via google-auth, no firebase-admin SDK)
    hooks.py                  # Session-lifecycle hook glue — registers itself with OpenHands' Stop/state-change hooks
    config.py                 # Reads FIREBASE_SERVICE_ACCOUNT_JSON_PATH + DB path env vars
    README.md                 # 30-line operator-facing summary: how to deploy, how to test, how to disable

  openhands/server/app.py
    # PATCH (small): include_router(push.router) + register_lifespan_hook(push.hooks.on_agent_state_change)
    # The patch is an overlay over the upstream OpenHands app.py — Ralph writes the diff as a .patch file
    # and a small Python applier script in tool/apply_push_overlay.py (mirrors the pattern in agent_provisioning/migrate_part2.py).

tests/push/
  test_routes_device_tokens.py       # POST register + idempotent re-register + JWT auth required
  test_routes_isolation.py           # User A cannot see / modify user B's tokens (per-user isolation gate, T-A1 style)
  test_routes_test_endpoint.py       # /push/device-tokens/test sends a fake push (FCM client mocked)
  test_dispatcher_topic_send.py      # send_for_event uses topic-based send by default
  test_dispatcher_direct_send.py     # send_for_event falls back to direct device-token send for cold-start
  test_dispatcher_retry.py           # Retry-with-backoff on FCM 503 (3 retries, exponential backoff, gives up)
  test_dispatcher_unconfigured.py    # No FIREBASE_SERVICE_ACCOUNT_JSON_PATH → dispatcher is a no-op, no crash
  test_dispatcher_kind_mapping.py    # finished/error/awaiting_input map to the right payload exactly (canonical, no aliases)
  test_hooks_state_transitions.py    # Hook fires on the three states + suppresses for the other states (running/idle/paused/done)
  test_token_rotation.py             # Same user registering a new token updates the row, doesn't insert a duplicate
  test_token_cleanup.py              # POST /push/device-tokens with body {"unregister": true} removes the row (used on sign-out)
  test_fcm_client_auth.py            # OAuth2 token minting from service-account JSON, with mocked google-auth
  test_payload_contract.py           # Round-trip: dispatcher → FCM payload → client decoder accepts it (uses the SAME decoder code as the Flutter side via a Dart-string-to-Python-dict fixture)

requirements-dev.txt patches:
  + google-auth>=2.40.0
  + httpx>=0.27.0  # if not already present
```

---

## §4 — Tracker (buildable tasks, in order)

These tasks are buildable from scratch — each one creates files OR modifies a clearly-named existing file. They are independently testable. Ralph picks them top-to-bottom.

- [ ] **T-FCM-S1** — Create the `.pockethands-patches/v0/openhands/server/push/` directory with empty `__init__.py` + a 5-line `README.md` placeholder. (Confirms patch overlay path is right; no logic.)
- [ ] **T-FCM-S2** — Write `models.py`: SQLAlchemy `DeviceToken` model with columns `id PK`, `user_id (str, indexed)`, `fcm_token (str, unique)`, `platform (str: android/ios/web)`, `created_at`, `last_seen_at`. UNIQUE constraint on `fcm_token`. Migration glue compatible with existing OpenHands DB stack (alembic if used, else create_all).
- [ ] **T-FCM-S3** — Write `schemas.py`: `RegisterTokenRequest { token: str, platform: str, unregister: bool = False }`, `RegisterTokenResponse { ok: bool }`. Pydantic v2.
- [ ] **T-FCM-S4** — Write `config.py`: reads `FIREBASE_SERVICE_ACCOUNT_JSON_PATH`, `POCKETHANDS_FCM_DB_PATH` (default `~/.openhands/push.db`). Validates the JSON parses + has the required keys (`project_id`, `private_key`, `client_email`).
- [ ] **T-FCM-S5** — Write `fcm_client.py`: Firebase HTTP v1 client. Mints OAuth2 tokens from the service account JSON (cached, refreshed before expiry). One method: `send(message: dict) -> dict`. Mocks the network layer for tests via `httpx.MockTransport`.
- [ ] **T-FCM-S6** — Write `dispatcher.py`: `PushDispatcher.send_for_event(user_id, conversation_id, kind, title=None, body=None)`. Looks up tokens, builds the payload per §1, calls `fcm_client.send()` once for the topic + once per direct token. Retry-with-backoff on FCM 5xx (3 attempts, exponential 1s/2s/4s). Returns a count of successful sends.
- [ ] **T-FCM-S7** — Write `routes.py`: FastAPI router. Two endpoints: `POST /api/v1/push/device-tokens` (register/unregister), `POST /api/v1/push/device-tokens/test` (debug). Both auth-gated via existing OpenHands JWT dep. User-id from `sub` claim ONLY (per §2.3 — must NOT accept a body `user_id` field).
- [ ] **T-FCM-S8** — Write `hooks.py`: implements `on_agent_state_change(session, old_state, new_state)` that calls `dispatcher.send_for_event()` for the three watched states. Uses the existing OpenHands hook registration surface — discover from the live code at runtime; record the discovered hook entry point in `README.md`.
- [ ] **T-FCM-S9** — Write `tests/push/test_routes_device_tokens.py`: register a token via POST → 200 ok + row in DB. Re-register same token → 200 ok + same row updated (no dup). JWT missing → 401. JWT invalid → 401.
- [ ] **T-FCM-S10** — Write `tests/push/test_routes_isolation.py`: two JWTs A + B. A registers token_A. B registers token_B. Asserts: A's lookup never sees token_B and vice versa. A's unregister with `{token: token_B}` 404s or no-ops (doesn't leak whether the row exists). (T-A1-style audit gate.)
- [ ] **T-FCM-S11** — Write `tests/push/test_dispatcher_topic_send.py`: mock the FCM client, call `send_for_event`, assert exactly one topic-targeted message was emitted with the right payload structure per §1.
- [ ] **T-FCM-S12** — Write `tests/push/test_dispatcher_direct_send.py`: register two device tokens for the same user, call `send_for_event`, assert one topic send + two direct sends.
- [ ] **T-FCM-S13** — Write `tests/push/test_dispatcher_retry.py`: mock FCM to return 503 twice then 200. Assert the dispatcher retried, succeeded on attempt 3, total 3 calls.
- [ ] **T-FCM-S14** — Write `tests/push/test_dispatcher_unconfigured.py`: unset `FIREBASE_SERVICE_ACCOUNT_JSON_PATH`. Call `send_for_event`. Assert: returns 0, logs a warning ONCE per process, does NOT raise.
- [ ] **T-FCM-S15** — Write `tests/push/test_dispatcher_kind_mapping.py`: parametrized test that each of `finished` / `error` / `awaiting_input` produces a payload whose `data.kind` is the canonical form (no aliases on the wire).
- [ ] **T-FCM-S16** — Write `tests/push/test_hooks_state_transitions.py`: mock the dispatcher. Simulate the agent state machine going through `idle` → `running` → `awaiting_user_input` → `running` → `finished`. Assert the dispatcher was called exactly twice (once for `awaiting_user_input`, once for `finished`).
- [ ] **T-FCM-S17** — Write `tests/push/test_token_rotation.py`: register token_v1 for user A, then register token_v2 for the same user. Assert: user A's lookup returns both tokens (FCM rotates the token periodically — multiple devices per user is supported). Old `token_v1` is NOT deleted just because a new one was registered.
- [ ] **T-FCM-S18** — Write `tests/push/test_token_cleanup.py`: register a token, then POST with `{token: <same>, unregister: true}`. Assert row is deleted.
- [ ] **T-FCM-S19** — Write `tests/push/test_fcm_client_auth.py`: mock google-auth's `Credentials.refresh()`. Assert the FCM client mints a token on first send, reuses it across sends within the TTL, refreshes after expiry.
- [ ] **T-FCM-S20** — Write `tests/push/test_payload_contract.py`: produce a sample payload via `dispatcher.send_for_event()`, then assert it matches the structure documented in `pockethands/lib/services/firebase_push_notification_service.dart` `decodeRemoteMessage()`. (Read the Dart file as a fixture, parse out the expected keys, assert.)
- [ ] **T-FCM-S21** — Write the `app.py` overlay patch: in the FastAPI app factory, `app.include_router(push.router)` and `app.on_event("startup"): register push.hooks`. Lives at `.pockethands-patches/v0/openhands/server/app.py.patch` (unified diff format).
- [ ] **T-FCM-S22** — Write `tool/apply_push_overlay.py`: a small Python script that applies the `app.py.patch` during the rebuild flow. Idempotent (check for marker comment before re-applying). Mirrors the pattern in `.pockethands-patches/v0/openhands/agent_provisioning/migrate_part2.py`.
- [ ] **T-FCM-S23** — Add `google-auth>=2.40.0` + `httpx>=0.27.0` to `.pockethands-patches/v0/requirements-dev.txt`. (httpx may already be present — Ralph checks and skips if so.)
- [ ] **T-FCM-S24** — Write `.pockethands-patches/v0/openhands/server/push/README.md`: operator-facing 30-50 line doc covering: (a) how to drop the Firebase service-account JSON onto the WSL host (`scp` from Mac, chmod 600, env var path), (b) how to verify the hook is registered (`docker exec ... python -c "from openhands.server.push import hooks; print(hooks.is_registered())"`), (c) how to fire a test push (`curl POST /api/v1/push/device-tokens/test` with a real JWT), (d) how to disable (`unset FIREBASE_SERVICE_ACCOUNT_JSON_PATH` + restart).
- [ ] **T-FCM-S25** — Write `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md` (top-level repo, NOT under .pockethands-patches): the deployment checklist for Joseph. Includes: (1) generate Firebase service-account JSON in console, (2) scp it to WSL with `chmod 600`, (3) set the env var in `~/.openhands/.env` on WSL, (4) run the rebuild flow per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5, (5) verify with the `/test` endpoint.

---

## §5 — Constraints / "don't"s for Ralph

1. **Do NOT** edit any file under `/openhands/...` on the Mac. All patches go to `.pockethands-patches/v0/openhands/...`. The rebuild flow applies them WSL-side. This is AGENTS.md hard rule 1.
2. **Do NOT** require the Firebase service-account JSON to be on Ralph's machine. The dispatcher must be unit-testable with a mocked FCM client; the JSON only matters at runtime on WSL.
3. **Do NOT** install `firebase-admin` Python package. It pulls in heavy GCP deps and we only need the messaging surface — use raw HTTP + google-auth for OAuth2 token minting.
4. **Do NOT** commit any real `serviceAccountKey.json`. .gitignore already covers it; the deploy runbook tells the human where to put it.
5. **Do** treat per-user isolation as the highest-priority correctness invariant. If you're unsure whether a query / route / hook leaks across users, write the isolation test FIRST and let it shape the impl.
6. **Do** keep the dispatcher tolerant of partial failures: a single FCM 4xx for one stale device token must not abort the broadcast to other tokens / topics. Log the failure, continue.
7. **Do** keep the hook async-safe. OpenHands' session loop is async; blocking on a synchronous HTTP call to FCM will stall every agent. Use `httpx.AsyncClient`.

---

## §6 — Done criteria

This PRD is "done" when:

1. All 25 trackable tasks above are checked off.
2. The pytest suite under `tests/push/` is green (run via the OpenHands container's test stage).
3. The deployment runbook at `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md` is written and the human has done a single dry-run pass to confirm the steps work.
4. The README at `.pockethands-patches/v0/openhands/server/push/README.md` lists the verified hook entry point Ralph discovered.

After Ralph signals done, Joseph will:
1. Generate the Firebase service-account JSON in the console.
2. `scp` it to WSL (`/home/claude/.openhands/serviceAccountKey.json`, `chmod 600`).
3. Set `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` in `~/.openhands/.env`.
4. Run the rebuild flow per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5.
5. Hit `POST /api/v1/push/device-tokens/test` from the phone.
6. Verify a push arrives.

End of PRD.
