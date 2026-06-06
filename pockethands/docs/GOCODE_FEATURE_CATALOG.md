# GoCode Feature Catalog

> A running ledger of shipped GoCode features, their source-of-truth files, and
> their verification status. One row per feature. Status legend:
> ✅ shipped & tested · 🔵 in progress · ⏸️ deferred/optional · `*` = server piece
> whose live verification awaits a deploy + real JWT (contract locked by unit tests).
>
> This catalog is appended to by feature PRDs (Ralph loop or human). Keep entries
> terse — the deep detail lives in each feature's `docs/*_SUMMARY.md`.

---

## Build & Install APK (Replit-style on-device install)

- **Status:** ✅ shipped (client) · ✅* server (overlay `v52`, `apk-builder` image)
- **What:** GoCode "Install" button — the server build-farm clones a repo, builds a
  **release APK**, streams stage progress, and the phone installs it on-device. The
  **build-failure** self-heal (T-IA7) catches Gradle/Flutter **BUILD-time** errors →
  dialog → "Send to AI" seeds a GoCode chat to fix the repo.
- **Runtime-crash coverage:** ✅ — after install, GoCode now also detects a
  **launch-window runtime crash** and offers the same Send-to-AI self-heal. See the
  *Post-Install Runtime-Crash Self-Heal* entry below.
- **Source of truth:**
  - Phone: `lib/features/apk_install/apk_build_service.dart`,
    `apk_build_sheet.dart`, `apk_detect_service.dart`, `apk_installer.dart`,
    `apk_error_dialog.dart`, `install_app_bar_action.dart`;
    native channel `gocode/apk_install` in
    `android/app/src/main/kotlin/com/jeltechsolutions/pockethands/MainActivity.kt`.
  - Server: per-user overlay `apk_build.py` / `apk_build_flow.py` routes
    (`/api/v1/apk/build`, `.../stream`, `.../result`, `.../apk`).
- **Docs:** `docs/POCKETHANDS_DEPLOY_RUNBOOK.md` (§ "GoCode Install — APK build
  farm"); deferred E2E: `docs/test-reports/2026-06-06-apk-build-farm-joseph-e2e-script.md`.

## Post-Install Runtime-Crash Self-Heal

- **Status:** ✅ shipped (client, Android, v1) · ⏸️* optional server persist/symbolicate (T-RC5)
- **What:** the post-install half of the install story. After a GoCode-built APK
  installs and the user opens it, GoCode **watches for a launch-window crash** via a
  scoped native `logcat` reader (armed BEFORE launch so a <200 ms launch crash isn't
  missed), tells the user plainly when the app dies (exception class + stack/log
  tail), and offers **"Send to AI"** seeded with the runtime crash signature —
  telling the agent to fix the bug, push, and **rebuild + reinstall**. A SOLID
  classifier means no false "it crashed" alarms; on locked-down devices it degrades
  to a soft "couldn't auto-detect — did it crash? tap Fix" path. Android-only for v1.
- **Source of truth:**
  - Pure model/classifier/seed/parser: `lib/features/apk_install/apk_crash.dart`
  - Dart watcher + provider: `lib/features/apk_install/apk_crash_watcher.dart`
    (`ApkCrashWatcher.armAndLaunch`, `apkLastCrashProvider`)
  - UI: `lib/features/apk_install/apk_crash_dialog.dart` (`ApkCrashDialog`,
    `sendApkCrashToAi`) + the "crashed — fix?" chip in `install_app_bar_action.dart`
  - Native crash-watch: `startCrashWatch` / `stopCrashWatch` / `getLastCrash` on the
    existing `gocode/apk_install` channel in `MainActivity.kt`
- **Docs:** `docs/GOCODE_APK_RUNTIME_CRASH_SELFHEAL_SUMMARY.md`; deferred on-device
  E2E: `docs/test-reports/2026-06-06-apk-runtime-crash-selfheal-e2e-script.md`.
