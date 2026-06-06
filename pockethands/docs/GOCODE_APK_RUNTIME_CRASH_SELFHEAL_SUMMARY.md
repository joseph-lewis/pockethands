# GoCode — Post-Install Runtime-Crash Self-Heal (Implementation Summary)

> Ledger for the **GoCode Post-Install Runtime-Crash Detection + Send-to-AI
> Self-Heal Sub-PRD** (`.ralph/prd.md`, POCKETHANDS_APK_RUNTIME_CRASH_SELFHEAL).
> Builds on the **Build & Install APK** PRD (T-IA1…T-IA8). Android-only for v1.
> Date: 2026-06-06.

## The gap this closes

The Build & Install APK feature catches **BUILD-time** failures (Gradle/Flutter
errors during the server build) and offers "Send to AI" to fix the repo. It did
**not** cover the app that **installs fine but CRASHES at runtime** on launch.
This feature adds that missing post-install half: watch for a launch-window crash,
tell the user, and offer the same Send-to-AI self-heal seeded with the runtime
crash signature.

## End-to-end flow

```
APK install completes → button is "Open" → user taps Open
  → ApkCrashWatcher.armAndLaunch(packageId): startCrashWatch() FIRST, then openApp()
     ├─ no crash in window  → getLastCrash() → none → watcher disposes silently
     └─ crash in window     → getLastCrash() → ApkCrashReport(detected)
          → classifyApkCrash() gates aiFixable
          → ApkCrashDialog: "<app> crashed" + exception class + stack/log tail
          → "Send to AI": buildApkCrashSeed() → pendingIdeSeedProvider → NewChatScreen
             → agent fixes the runtime bug, pushes, says REBUILD + reinstall
```

The arm-before-launch contract + "first fatal wins" + the window timer all live in
native, so a crash in the first ~200 ms (before Dart could poll) is still caught.

## Task ledger (T-RC1 … T-RC6)

| Task | What shipped | Verification |
|---|---|---|
| **T-RC1** ✅ | Pure-Dart `apk_crash.dart`: `ApkCrashReport` value type (`availability` ∈ detected/none/unavailable, `crashKind`, `exceptionClass`, bounded `topFrames`/`logTail`, `fileLine?`, `pid?`), `classifyApkCrash` (SOLID no-false-alarm gate), `buildApkCrashSeed` (REBUILD + reinstall copy), and `parseFatalBlock` (FATAL EXCEPTION / native signal / ANR, package-attributed, first-fatal-wins). | `flutter test test/features/apk_install/apk_crash_test.dart` (Flutter crash / native signal / ANR / clean→none / foreign→not-attributable / denied→unavailable; seed snapshot; classifier gating) |
| **T-RC2** ✅ | Native crash-watch on the existing `gocode/apk_install` channel (`MainActivity.kt`): `startCrashWatch(packageId, windowMs)` / `stopCrashWatch()` / `getLastCrash()` — scoped `logcat -b main -b crash` reader, `logcat -c` before arm, first-fatal-wins, self-stops at window end, returns a map matching `ApkCrashReport`; graceful `unavailable` (never a false "no crash") when log access denied. | `flutter analyze` (Kotlin compiles via gradle); live emulator/adb cross-check deferred (see E2E script + T-RC6 caveat) |
| **T-RC3** ✅ | `apk_crash_watcher.dart`: `ApkCrashWatcher.armAndLaunch(packageId, window)` (arms then launches), `poll()`, `dispose()` (always `stopCrashWatch`, self-disposes at window end + one last edge poll); `apkLastCrashProvider` keyed by repo/package holding the latest report; re-poll on resume. | `flutter test test/features/apk_install/apk_crash_watcher_test.dart` (fake channel: arm-then-launch order; fatal surfaces via provider; window-expiry disposes + calls stopCrashWatch; resume re-polls) |
| **T-RC4** ✅ | `apk_crash_dialog.dart`: `ApkCrashDialog` (`ValueKey('apk-crash-dialog')`, `apk-crash-send-to-ai-button`, `apk-crash-close-button`) rendering exception class + scrollable stack/log tail, plus SOFT `unavailable`/unknown copy; `sendApkCrashToAi` reuses `pendingIdeSeedProvider` + `NewChatScreen`. "crashed — fix?" chip (`apk-crash-chip`) wired into `install_app_bar_action.dart` from `apkLastCrashProvider`; Open path hooked to `armAndLaunch`; chip clears on a fresh install/rebuild. | `flutter test test/features/apk_install/apk_crash_dialog_test.dart` + `test/features/apk_install/install_app_bar_action_test.dart` |
| **T-RC5** ⏸️* | OPTIONAL stretch — thin per-user server overlay `POST /api/v1/apk/crash` (JWT-scoped, `extra="forbid"`) to persist a crash under `github:<id>` + best-effort native-frame symbolication. **NOT shipped in v1.** v1's seed inlines the crash text directly, so no server is required; this is skip-forward-on-deploy/creds work. | (deferred) `curl` POST with real JWT → `{crashId}`; second user 404; route reachable on prod |
| **T-RC6** ✅ | This summary + the `GOCODE_FEATURE_CATALOG.md` entries (new feature row + runtime-crash note on the parent Build & Install APK row) + the deferred on-device E2E acceptance script. | catalog + summary + E2E script present; `flutter analyze` clean |

## Tunable knobs / environment

- **Watch window** — default **8 s** (long enough for cold-start + a launch crash,
  short enough not to leave a `logcat` reader running). Native default
  `DEFAULT_CRASH_WINDOW_MS = 8000L` (`MainActivity.kt`); Dart mirror
  `kApkCrashWatchWindow = Duration(seconds: 8)` (`apk_crash_watcher.dart`). Tunable
  per call via the `windowMs` MethodChannel arg.
- **Seed log cap** — `kApkCrashSeedMaxLogChars = 6000` (keeps the TAIL where the
  fatal lives; mirrors `kApkErrorSeedMaxLogChars`).
- **Frame / tail caps** — `_kMaxFrames = 14`, `_kMaxTailLines = 80` (Dart parser);
  matched in native (`MAX_FRAMES` / tail line cap) for privacy + context bounds
  (PRD §5: only the attributable fatal block + a bounded tail, never the whole log).
- **Log buffers** — native reads `logcat -v threadtime -b main -b crash`, preceded
  by `logcat -c` so only post-arm lines are considered.

## What counts as a crash (SOLID no-false-alarm)

Only an attributable **`FATAL EXCEPTION`** block (process line names the target
package), a **`Fatal signal N`** death of the target pid, or an **`ANR in <pkg>`**
counts. Clean exits / backgrounding / a fatal belonging to another package → `none`
(no dialog). `classifyApkCrash` sets `aiFixable:true` only for a detected, attributed
fatal with an exception class. An infra-class crash (installer keystore/signature
mismatch, bad transfer) is NOT sent to the user's AI.

## Honest device-vs-emulator caveat

- **Emulator / debuggable contexts** (`emulator-5554`): reading the target package's
  crash log via `logcat -b crash` / `*:E` is reliable — this is the authoritative
  verify path.
- **Locked-down physical devices:** reading **another** package's crash log is
  restricted without `READ_LOGS` / owner status. We degrade gracefully:
  `getLastCrash()` returns `availability: unavailable` (a sentinel, **never** a false
  "no crash"), and the UI shows the SOFT "couldn't auto-detect — did `<app>` open OK?
  If it crashed, tap Fix" path. The user asserting a crash is enough to seed a chat.
- **Window scope:** we catch **launch-window** crashes (default 8 s), not every later
  crash. A crash deep in a flow 10 min later is out of scope for v1; the user can
  still hit the row's "crashed — fix?" chip manually.
- **A runtime fix needs a REBUILD**, not just a reinstall — the seed copy says so.

## Non-goals (v1)

No iOS, no always-on background crash monitoring, no third-party crash SDK injected
into the user's repo, no silent auto-fix-and-reinstall, no symbolication requirement
(raw frames + `file:line` when resolvable is enough), no capture of other apps' crashes.
