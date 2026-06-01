
### iter-026 @ 2026-06-01 19:40
- Task picked: Close gap #2: invoke `registerDeviceTokenWithServer()`+`wireTokenRefresh()`+`requestPermission()` post-sign-in.
- Result: success
- Tests: pass (flutter test push_lifecycle_phase7_test.dart 9/9; loop test gate no-op exit 0)
- Lint: pass (flutter analyze clean on 4 touched files; loop lint gate no-op exit 0)
- Sentinel: pass (runId vktllsqlq1msfjb6izjwx7ew, verdict pass, 0 findings; analyzer hit transient 429 quota → passed-through non-blocking by design).
- Files changed: pockethands/lib/services/{fcm_lifecycle_coordinator,firebase_push_notification_service,push_notification_service}.dart, pockethands/test/push_lifecycle_phase7_test.dart
- Notes: Gap #2 production wiring already existed (app.dart auth listener → FcmLifecycleCoordinator.onSignedIn → all three). Remaining gap: wireTokenRefresh lived only on the concrete Firebase impl behind an `is FirebasePushNotificationService` check, so it wasn't part of the contract nor observable. Promoted it onto the abstract PushNotificationService interface (no-op stub for iOS/web), dropped the is-check (unconditional 3-call sequence), removed now-unused import, asserted all three fire once + idempotent refresh-wiring across two sign-ins. No production behavior change.
