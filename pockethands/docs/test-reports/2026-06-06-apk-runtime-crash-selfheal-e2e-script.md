# Post-Install Runtime-Crash Self-Heal — on-device E2E acceptance script (deferred)

**Date:** 2026-06-06 · **Iter:** ralph iter-052 · **PRD:** GoCode Post-Install
Runtime-Crash Detection + Send-to-AI Self-Heal (POCKETHANDS_APK_RUNTIME_CRASH_SELFHEAL)

> This is the human/agent acceptance script for the full on-device crash → dialog →
> Send to AI → agent fix → **rebuild + reinstall** → no-crash loop. It is the live
> analog of the unit/widget coverage that already ships green (see below). It is
> **deferred** because the final leg (Send to AI → agent fixes the repo → rebuild)
> needs a **real OAuth JWT / signed-in GoCode session**, which is human-only in an
> unattended run (standing E2E guardrail: everything except real OAuth credential
> entry is the loop's job).

## Already verified (automated, no human needed)

- **T-RC1** `flutter test test/features/apk_install/apk_crash_test.dart` — crash
  model, `classifyApkCrash` gating, `buildApkCrashSeed` snapshot, and `parseFatalBlock`
  across Flutter FATAL EXCEPTION / native `Fatal signal` / `ANR` / clean→none /
  foreign-package→not-attributable / denied→unavailable fixtures.
- **T-RC3** `flutter test test/features/apk_install/apk_crash_watcher_test.dart` —
  arm-then-launch order, fatal surfaces via `apkLastCrashProvider`, window-expiry
  disposes + calls `stopCrashWatch`, resume re-polls (fake MethodChannel).
- **T-RC4** `flutter test test/features/apk_install/apk_crash_dialog_test.dart` +
  `install_app_bar_action_test.dart` — dialog renders class + tail, Send-to-AI pops
  `true` and stages the seed for the right repo, the "crashed — fix?" chip shows only
  when a crash is recorded and clears on a new install.
- **T-RC2** `flutter analyze` clean (Kotlin compiles via gradle).

The deferral is of the **live device run**, not of any implementation — every layer
is covered by the tests above.

## Why the last leg is deferred

The on-device crash *capture* (arm → openApp → `getLastCrash`) can be run by the loop
on `emulator-5554`. The leg that genuinely needs a human is **"Send to AI" → the
agent reads the repo, fixes the bug, pushes, then the user rebuilds + reinstalls** —
that requires a signed-in GoCode session (real OAuth JWT) to seed and run a chat and
to drive the server build-farm. Capture everything up to that point; pause at the
chat-seed and hand off.

## Fixture: a deliberately-crashing demo APK

```sh
flutter create /tmp/ph-crash-demo && cd /tmp/ph-crash-demo
# Make it crash on launch:
cat > lib/main.dart <<'EOF'
void main() {
  throw StateError('ph-e2e: deliberate launch crash');
}
EOF
flutter build apk --release
# → build/app/outputs/flutter-apk/app-release.apk  (package: com.example.ph_crash_demo)
```
A native-signal variant (for the `nativeSignal` path) and a clean build (for the
`none` path) are useful cross-checks but optional.

## Steps (Joseph / agent, ~10 min)

### 0. Boot emulator + install the crashing demo
```sh
flutter emulators --launch <avd>      # or: emulator @<avd>
adb -s emulator-5554 wait-for-device
adb -s emulator-5554 install -r /tmp/ph-crash-demo/build/app/outputs/flutter-apk/app-release.apk
```

### 1. Cross-check the native capture against adb (ground truth)
```sh
adb -s emulator-5554 logcat -c
adb -s emulator-5554 shell monkey -p com.example.ph_crash_demo -c android.intent.category.LAUNCHER 1
sleep 3
adb -s emulator-5554 logcat -b crash -d | sed -n '1,40p'
```
**Expect:** a `FATAL EXCEPTION` block with `Process: com.example.ph_crash_demo` and
`StateError` / `ph-e2e: deliberate launch crash`. This is what `parseFatalBlock` /
`getLastCrash()` must return — same exception class + pid.

### 2. Drive GoCode's own watch path (Marionette)
- `flutter run` GoCode (debug), `marionette connect <vm-uri>`.
- From a project row whose package == the demo, tap **Open** (the post-install path
  calls `ApkCrashWatcher.armAndLaunch` → `startCrashWatch` then `openApp`).
- **Expect:** within the 8 s window the **`ApkCrashDialog`** (`ValueKey('apk-crash-dialog')`)
  appears: title "<app> crashed", the exception class as the cause line, and a
  scrollable stack/log tail. Take a screenshot → `docs/test-reports/screenshots/`.
- **Expect:** back on the project row, the **"crashed — fix?"** chip
  (`ValueKey('apk-crash-chip')`) is visible next to Open.

### 3. Clean-build negative check (no false alarm)
- Repeat with the clean demo build → **Expect:** no dialog, no chip
  (`getLastCrash()` → `none`).

### 4. Send to AI → fix → rebuild + reinstall  ⏸️ needs a real OAuth/JWT session
- Tap **Send to AI** (`apk-crash-send-to-ai-button`).
- **Expect:** a new GoCode chat opens (NewChatScreen) seeded for the demo repo with
  the runtime signature — exception class, top frames, `file:line` when resolvable,
  and the logcat tail — and copy telling the agent to fix + **REBUILD + reinstall**.
- Let the agent fix the bug and push; trigger a server **rebuild** of the APK;
  reinstall the new versionCode.
- **Expect:** the chip clears on the fresh install; opening the rebuilt app launches
  clean → `getLastCrash()` → `none` → no dialog. **Loop closed.**

### 5. Locked-down-device degrade (optional, real device)
- On a stock locked device where another package's crash log is restricted,
  **Expect:** `availability: unavailable` → the SOFT "couldn't auto-detect — did it
  crash? tap Fix" copy (never a false "no crash"), with the same Send-to-AI button.

## Pass criteria

- [ ] Native capture matches `adb logcat -b crash` (same exception class + pid).
- [ ] Crash dialog renders class + stack/log tail; "crashed — fix?" chip appears.
- [ ] Clean build → no dialog, no chip (no false alarm).
- [ ] Send to AI seeds a chat with the runtime signature for the right repo.
- [ ] After agent fix + rebuild + reinstall, the app launches clean and the chip clears.
- [ ] Locked-down device degrades to the soft path (optional).
