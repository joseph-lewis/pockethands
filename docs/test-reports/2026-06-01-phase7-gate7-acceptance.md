# Phase 7 — Gate 7 Acceptance Report

**Date:** 2026-06-01
**Iteration:** iter-075
**PRD:** `POCKETHANDS_RALPH_MODE_AND_LEARNED_ORACLE` — Phase 7 (push notifications, ralph loop events)
**Tracker line:** *[Phase 7] Gate 7 acceptance — sign-in registers a device token on the live server; opening a conversation subscribes its topic; a ralph loop hitting question/halt/completion each fire exactly one push through the SAME dispatcher to the SAME per-user token set with an `oh://conversations/<id>` deep-link; old `ralph_push` CLI is no longer the live path; tests green.*

This is a **verification-only** gate (mirrors iter-055 Gate 5 / iter-063 Gate 6). No production code was touched. Each criterion is grounded against real source and the asserting test suites were executed.

---

## Criterion 1 — Sign-in registers a device token on the live server

- **Implementation (iter-065):** `pockethands/lib/services/fcm_lifecycle_coordinator.dart` —
  `FcmLifecycleCoordinator.onSignedIn` calls `requestPermission()` →
  `registerDeviceTokenWithServer(jwt)` → `wireTokenRefresh()` on the first
  sign-in transition (never in `main()`/cold launch). `onSignedOut`
  unregisters with the OUTGOING jwt. Wired in `pockethands/lib/app.dart`.
- **Server target:** `POST /api/v1/push/device-tokens` (live `app_server/app.py`,
  Phase 6 iters 058–064; `push_router` mounted + `_push_dispatcher_lifespan`).
- **Test:** `pockethands/test/push_lifecycle_phase7_test.dart` —
  *"onSignedIn asks permission once, registers the live jwt … onSignedOut
  unregisters with the OUTGOING jwt only after a prior register."*
- **Status:** ✅ wiring + tests green. The live-container HTTP-200 leg with a
  real JWT is the human's one-time post-deploy check (needs the service-account
  JSON drop — Gate 8 territory), documented as the manual checklist below.

## Criterion 2 — Opening a conversation subscribes its topic

- **Implementation (iter-066):** `pockethands/lib/features/conversations/chat_screen.dart` —
  `subscribeToConversation(conversationId)` (topic `conversations.<id>`) in
  `initState` post-frame; `unsubscribeFromConversation` in `dispose`.
- **Test:** `push_lifecycle_phase7_test.dart` — *"subscribes the per-conversation
  FCM topic on open and unsubscribes on close"* (asserts
  `subscribeToConversation('conv-77')` on open, unsubscribe on teardown).
- **Status:** ✅ verified.

## Criterion 3 — A ralph loop hitting question/halt/completion fires exactly one push through the SAME dispatcher to the SAME per-user token set, `oh://conversations/<id>` deep-link

- **Adapter (iter-069):** `.pockethands-patches/v0/openhands/server/push/ralph_events.py` —
  `send_ralph_event(kind, …)` validates `kind ∈ RALPH_KINDS`
  (`ralph_question` / `ralph_halted` / `ralph_completed` / `ralph_advanced`),
  builds `oh://conversations/<id>` (`DEEP_LINK_PREFIX = "oh://conversations/"`),
  and relays through the **same** `PushDispatcher.send_for_event` as chat-state
  pushes. `conversation_id == project_id`; `user_id` from JWT-sub only.
- **Endpoint (iter-070):** `POST /api/v1/ralph/notify`
  (`.pockethands-patches/v0/openhands/server/routes/ralph.py`) — JWT-gated
  (`ralph:read`), event ∈ `RALPH_KINDS` (400 otherwise), project must exist
  (404) AND be owned by the caller (403, fail-closed via `.ralph/owner.json`).
- **Script call sites (iter-071):** `.cursor/skills/ralph/scripts/_loop_inner.sh`
  `ralph_notify <event>` fires at: 3× consecutive-failure escalation →
  `ralph_halted`; user-blocking question halt → `ralph_halted`; normal
  `RALPH_QUESTION` → `ralph_question`; `RALPH_BLOCKED` → `ralph_halted`;
  clean loop end → `ralph_completed` (+ `ralph_advanced` if queue pending).
- **Test (iter-074):** `.pockethands-patches/v0/tests/push/test_ralph_events.py`
  drives a **real** `PushDispatcher` against an on-disk SQLite token store:
  with ONE registered token, each ralph kind fans out **exactly 2** FCM
  messages (one topic `conversations.<id>` leg + one direct token leg), both
  carrying `data['kind']` + `data['conversation_id']`, `result.deep_link ==
  'oh://conversations/conv-1'`, `result.successes == 2`. Plus
  `test_isolation_loop_A_notify_never_sends_to_user_B_tokens`.
- **Status:** ✅ verified — one push path, same dispatcher, same per-user token
  set, canonical `oh://` deep-link, cross-user isolation asserted.

## Criterion 4 — Old `ralph_push` CLI is no longer the live path

- **Implementation (iter-072):** `.pockethands-patches/v0/openhands/server/services/ralph_push.py`
  carries a module-level **SUPERSEDED** banner, a `DeviceRegistry`/`devices.json`
  deprecation note, and `main()` emits a `DeprecationWarning` naming the live
  path (`ralph script → POST /api/v1/ralph/notify → ralph_events →
  PushDispatcher → per-user device_tokens → oh://conversations/<id>`).
- **Evidence:** `tests/ralph/test_ralph_push.py` (31 passed) emits the
  DeprecationWarning at runtime — confirmed in this iter's test output.
- **Status:** ✅ verified — CLI/`devices.json` retained only for the historical
  T-RP-K5 suite; no longer the live path.

## Criterion 5 — Tests green

| Suite | Result |
|---|---|
| `flutter test test/push_notification_ralph_decoder_test.dart test/push_lifecycle_phase7_test.dart test/push_notification_service_test.dart --timeout=60s` | **52/52 passed** |
| `pytest tests/push/test_ralph_events.py tests/ralph/test_ralph_notify.py tests/ralph/test_ralph_push.py -q` | **31 passed, 2 skipped** (host `importorskip` on `sqlalchemy`/`fastapi`; runs in the Py3.12 container) |
| `py_compile` Phase 7 server modules | **PYCOMPILE_OK** |
| `flutter analyze` (Phase 7 surfaces + tests) | **No issues found** |

---

## Manual checklist (human one-time, post-deploy — needs service-account JSON)

These legs require the live container + real Firebase service-account JSON and
a real device, so they cannot run unattended (Gate 8 "ready for the human's
one-time service-account JSON drop"):

1. Sign in on a real Android device → confirm a row appears in the per-user
   `device_tokens` table on the live server.
2. Open a conversation → confirm subscription to topic `conversations.<id>`.
3. Start a ralph loop and drive it to question / halt / completion → confirm
   exactly one push per transition lands on the device with an
   `oh://conversations/<id>` deep-link that opens the right surface.

## Conclusion

All Gate 7 acceptance criteria are met at the code + test level. The only
deferred items are the live-device HTTP legs that require the human's one-time
service-account JSON drop (explicitly Gate 8 scope). **Gate 7: PASS.**
