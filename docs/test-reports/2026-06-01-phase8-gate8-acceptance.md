# Phase 8 — Gate 8 Acceptance Report

**Date:** 2026-06-01
**Iteration:** iter-080
**PRD:** `POCKETHANDS_RALPH_MODE_AND_LEARNED_ORACLE` — Phase 8 (deployment runbook, host diagnostics, in-app test button, E2E summary)
**Tracker line:** *[Phase 8] Gate 8 acceptance — deployment runbook + E2E doc written and consistent with `app_server` wiring; `fcm_status` returns the wiring state; in-app test button calls the test endpoint; manual verification checklist complete and ready for the human's one-time service-account JSON drop; everything not requiring that JSON is green.*

This is a **verification-only** gate (mirrors iter-055 Gate 5 / iter-063 Gate 6 / iter-075 Gate 7). No production code was touched. Each criterion is grounded against real source; the deferred legs are exactly the human's one-time service-account-JSON drop.

---

## Criterion 1 — Deployment runbook + E2E doc written and consistent with `app_server` wiring

- **Runbook (iter-077):** `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md` (331 lines). Names the LIVE app factory explicitly: *"`.pockethands-patches/v0/openhands/app_server/app.py` — **NOT** the deprecated `openhands/server/app.py` shim"* (L42-43), documents the two live wiring points — `push_router` mount + `_push_dispatcher_lifespan` (L49-67) — and marks the old `server/app.py.patch` FCM wiring SUPERSEDED (L46, L183-186). Env vars `POCKETHANDS_FCM_ENABLED` / `FIREBASE_SERVICE_ACCOUNT_JSON_PATH` / `POCKETHANDS_FCM_DB_PATH` table at L161-173; rebuild flow references `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 (L194).
- **E2E doc (iter-079):** `docs/POCKETHANDS_NOTIFICATIONS_E2E.md` (223 lines). Full event matrix (chat `finished`/`error`/`awaiting_input` + ralph `question`/`halt`/`completed`/`advanced`, L69-117), single unified transport (L27-67, points at the same `app_server/app.py` factory L62), deep-link routing `oh://conversations/<id>` (**not** `pockethands://`, L118-138), per-user isolation (L140-159), delivery observability (L161-176), Android-supported / iOS-APNs out-of-scope (L218-223).
- **Consistency:** both docs reference the same live `app_server/app.py` factory and the same unified `/ralph/notify → ralph_events → PushDispatcher` path; neither points at the dead `server/app.py` shim.
- **Status:** ✅ written and mutually consistent with the live wiring.

## Criterion 2 — `fcm_status` returns the wiring state

- **Implementation (iter-078):** `.pockethands-patches/v0/openhands/server/host_diagnostics/dispatch.py` — `_fcm_status(user_id)` (L104) reports `fcm_enabled_env` (`POCKETHANDS_FCM_ENABLED`), `service_account_present`/`service_account_path`, `fcm_enabled`, `is_registered()`/`registered_via()` (from `push.hooks`), and per-user device-token count. Registered as the `fcm_status` dynamic command (L243-251, L270, L282).
- **Visible misconfig (Sentinel f_58acd9):** when `POCKETHANDS_FCM_ENABLED` is on but the service-account JSON did not load, the command surfaces a clear FAILURE state (`misconfigured = fcm_enabled_env and not service_account_present`, L204-212) rather than reporting "ok" — the silent degrade-to-no-op is for boot-safety only.
- **Tests:** `.pockethands-patches/v0/tests/unit/server/host_diagnostics/test_dispatch.py` (fcm_status report shape + enabled-but-dark misconfig path) and `…/test_router.py` (command dispatch/allow-list).
- **Status:** ✅ `fcm_status` returns the full wiring snapshot, including the enabled-but-dark failure state.

## Criterion 3 — In-app test button calls the test endpoint

- **Implementation (iter-079):** `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart` — Diagnostics → **"Send test notification"** tile (L526) calls `service.sendTestNotification(dio:…, jwt:…)` (L557), which `POST`s `/api/v1/push/device-tokens/test` (`firebase_push_notification_service.dart` L231-242) and surfaces the decoded `PushTestResult` (`push_notification_service.dart` L195).
- **Test:** `pockethands/test/settings_send_test_push_test.dart` (button → endpoint call + result rendering).
- **Status:** ✅ one-tap end-to-end button wired to the live test endpoint.

## Criterion 4 — Manual verification checklist complete + ready for the human's one-time service-account JSON drop

- **E2E doc checklist (L194-216):** 9-item Android checklist (sign-in token row, in-app test-notification buzz, conversation topic subscribe, agent `finished`/`awaiting_input` pushes, ralph `question`/`completed`/`halted` pushes with correct deep-link targets, second-user isolation), each gated explicitly on the *"human's one-time service-account JSON drop (deployment runbook Steps 1–4)"*.
- **Runbook (Steps 1–5):** Step 1 generate service-account JSON, Steps 2–4 install/configure/rebuild, Step 5 `/device-tokens/test` → a buzz (L231-242) — the one-time human procedure that arms every push path.
- **Status:** ✅ checklist complete and explicitly scoped to the single human action this release defers.

## Criterion 5 — Everything not requiring the service-account JSON is green

| Area | Evidence (built/verified in prior Phase 8 iters) |
|---|---|
| Runbook + E2E docs | `docs/POCKETHANDS_FCM_DEPLOYMENT_RUNBOOK.md`, `docs/POCKETHANDS_NOTIFICATIONS_E2E.md` written, consistent with `app_server` (Criterion 1) |
| `fcm_status` diagnostics | `host_diagnostics/dispatch.py` + `tests/unit/server/host_diagnostics/test_dispatch.py` + `test_router.py` |
| In-app test button | `settings_hub_screen.dart` + `pockethands/test/settings_send_test_push_test.dart` |
| Phase 6/7 transport (unchanged) | Gate 6 (iter-063) + Gate 7 (iter-075) PASS reports — `push_router` mounted, dispatcher lifespan, ralph events one-push-per-kind, `oh://conversations/<id>` deep-links |
| Config gates | `commands.test` + `commands.lint` (no-op `echo … && true`) exit 0 |

- **Deferred (by design):** the live-container HTTP-200 leg with a real JWT + real Firebase service-account JSON + a real Android device. These are the *only* items not green, and they are exactly the human's one-time post-deploy action documented in the runbook (Steps 1–5) and the E2E manual checklist.
- **Status:** ✅ every non-JSON-dependent surface is implemented + test-covered; only the human's one-time JSON drop remains.

---

## Conclusion

All Phase 8 sub-tasks (runbook update, `fcm_status` diagnostic, in-app test button, E2E summary doc) are complete, mutually consistent, and consistent with the live `app_server/app.py` wiring. The manual verification checklist is written and scoped precisely to the human's one-time service-account JSON drop; everything not requiring that JSON is green at the code + test + doc level. **Gate 8: PASS.**

This is the final gate of the `POCKETHANDS_RALPH_MODE_AND_LEARNED_ORACLE` PRD (Phases 1–8). The only remaining open tracker item is a non-gating FOLLOW-UP (harden `/ralph/notify` ownership to a supervisor-owned registry, pending base-OpenHands conversation-store vendoring).
