# T-E5 — Error→Send-to-AI + runtime-crash against REAL builds

> **PRD:** GoCode — Real APK Detect→Build→Install E2E Verification, task T-E5.
> **Date:** 2026-06-07 (Ralph iter-056). **Server:** `https://oh.jeltechsolutions.com`
> (image `pockethands-openhands:e3d9abf-patches-v59`, live). **Device:** emulator-5554.
> **JWT:** read from `~/.config/openhandapp/e2e_jwt` (chmod 600) — never echoed/logged/committed.

## What T-E5 asserts

1. **Build-error path:** a repo/ref that genuinely fails to build → `/result`
   returns `status:error` with a `classified.kind` that `isApkErrorAiFixable`
   accepts → the in-app dialog would offer **Send to AI**.
2. **Runtime-crash path:** a REAL `adb logcat -b crash` dump from an on-device
   fatal is parsed by `parseFatalBlock` into the same shape native `getLastCrash`
   returns (exception class + pid) — proving the parser matches real device
   output, not just synthetic fixtures.
3. **Fix** any classifier miss (real error not classified → no Send-to-AI) or
   parser drift vs. real logcat.

---

## 1. Build-error path — REAL failing cloud build (LIVE)

Harness: `scripts/apk_e2e/build_check.sh flutter/samples github main animations --no-install`
→ `POST /api/v1/apk/build` (HTTP 200) → SSE stages `cloning`→`building`→`error`.
Raw terminal result saved at `.ralph/iterations/iter-056/build-error/result.json`.

A genuinely-failing real build (the `flutter/samples` monorepo subdir
`animations`, whose Flutter-master source does not compile against the builder's
pinned Flutter 3.44 — see the iter-055 T-E4 follow-up) reached the `building`
stage and failed cleanly in ~10s:

```json
{
  "buildId": "ac4b7e5df41e4939aff10a89",
  "status": "error",
  "repo": "flutter/samples",
  "gitProvider": "github",
  "ref": "main",
  "timingsMs": { "cloning": 4012, "detecting": 0 },
  "stage": "building",
  "reason": "build_failed",
  "logTail": "the release build failed",
  "classified": { "kind": "unknown", "hint": "The build failed; see the log for details." }
}
```

### Assertion — `isApkErrorAiFixable` accepts it ✅

`isApkErrorAiFixable` (`lib/features/apk_install/apk_error_dialog.dart:46`) returns
`true` iff the server **classified** the failure AND the kind is **not** an
infra/operator concern (`kApkInfraErrorKinds`):

```dart
final kind = result.classified?['kind']?.trim().toLowerCase(); // "unknown"
if (kind == null || kind.isEmpty) return false;                // non-empty → ok
return !kApkInfraErrorKinds.contains(kind);                     // "unknown" ∉ infra → TRUE
```

`kind == "unknown"` is **non-empty** and is **not** in `kApkInfraErrorKinds`
(`infra`, `server_error`, `build_service`, `disk_full`, `low_disk`, `no_disk`,
`image_missing`, `sdk_missing`, `builder_unavailable`, `timeout`) → **returns
`true`**. So the in-app **Build failed** dialog (`ValueKey('apk-error-dialog')`)
would render the **Send to AI** button (`ValueKey('apk-send-to-ai-button')`), and
`buildApkErrorSeed` would carry repo + ref + module + `Failed stage: building` +
`Error kind: unknown` + hint + log tail into a fresh GoCode chat.

**No classifier miss:** the real error was classified (`kind` present, accepted),
so the Send-to-AI gate fires. The result is a real `status:error` from the
deployed build-farm against a real repo — not a mock.

> **Note (out of scope):** `kind:"unknown"` with the generic
> `"the release build failed"` logTail is a server-side log-detail limitation
> (the build API redacts the per-line Gradle/Flutter error), already tracked by
> the iter-055 T-E4 follow-up. It is **not** a classifier miss — `unknown` still
> routes to Send-to-AI exactly as the gate requires; a richer `kind` (e.g.
> `gradle`/`pub`/`compile`) would only improve the seed, not change the gate
> outcome. T-E5's acceptance ("a `classified.kind` that `isApkErrorAiFixable`
> accepts") is satisfied.

---

## 2. Runtime-crash path — REAL `adb logcat -b crash` (LIVE, no synthetic)

The PRD prefers a real crash over a synthetic fixture. None of the real builds
installed in T-E2/T-E3 (sunflower etc.) crashed on launch (good — they ran
clean), so per PRD §2.5 ("build a one-line crash variant … ONLY as a fallback")
we induced a **genuine on-device fatal** and captured the **real crash buffer**:

```
adb -s emulator-5554 logcat -b crash -c            # clear
adb -s emulator-5554 shell am start -n com.android.settings/.Settings
adb -s emulator-5554 shell am crash com.android.settings   # real FATAL EXCEPTION
adb -s emulator-5554 logcat -b crash -d            # capture real device output
```

The verbatim dump (real Android **threadtime** crash-buffer format, NOT a
hand-authored fixture) is committed at
`test/features/apk_install/fixtures/real_logcat_crash_emulator5554.txt`:

```
--------- beginning of crash
06-07 05:01:10.650  9399  9399 E AndroidRuntime: FATAL EXCEPTION: main
06-07 05:01:10.650  9399  9399 E AndroidRuntime: Process: com.android.settings, PID: 9399
06-07 05:01:10.650  9399  9399 E AndroidRuntime: android.app.RemoteServiceException$CrashedByAdbException: shell-induced crash
06-07 05:01:10.650  9399  9399 E AndroidRuntime: 	at android.app.ActivityThread.throwRemoteServiceException(ActivityThread.java:2090)
… (10 more real frames)
```

### Assertion — `parseFatalBlock` matches real device output ✅

A committed regression group in `test/features/apk_install/apk_crash_test.dart`
(`parseFatalBlock — REAL adb logcat -b crash (T-E5, no parser drift)`) reads the
real fixture and asserts the parser extracts the **same shape** the native
`getLastCrash` channel returns:

| Field | Parsed from real logcat |
|---|---|
| `availability` | `detected` |
| `crashKind` | `fatalException` |
| `exceptionClass` | `android.app.RemoteServiceException$CrashedByAdbException` |
| `pid` | `9399` |
| `topFrames` | non-empty (real `at …` frames) |
| `classifyApkCrash().aiFixable` | `true` |
| `classifyApkCrash().kind` | `fatal_exception` |
| `classifyApkCrash().signature` | non-empty (`exceptionClass\|anchor`) |

It also asserts the **no-false-alarm** rule against the same real dump: asking
`parseFatalBlock` about an unrelated package (`com.example.notus`) → `null` (the
real `Process: com.android.settings` attribution line is honored).

The real threadtime prefix (`06-07 05:01:10.650  9399  9399 E AndroidRuntime:`)
is consumed by `_threadTimePrefix` → pid `9399`; the `Process: …, PID: 9399` line
by `_processLine`; the throwable by `_throwableLine`. **No parser drift** — the
parser already handles the exact real-device format. `flutter test` → all 17
tests pass (the 3 new + the 14 existing).

---

## 3. Result

| Leg | Real assertion | Status |
|---|---|---|
| Build error → Send-to-AI (T-E5 §1) | real `flutter/samples/animations` build → `status:error`, `classified.kind:"unknown"` → `isApkErrorAiFixable` **true** → dialog offers Send to AI | ✅ PROVEN (live build-farm) |
| Runtime crash captured (T-E5 §2) | real `adb logcat -b crash` from on-device `am crash` → `parseFatalBlock` → class + pid attributed, AI-fixable, no false alarm | ✅ PROVEN (real device dump, committed fixture + regression test) |

**No fix required.** The classifier accepted the real failure (no miss) and the
parser matched the real logcat (no drift). T-E5's two real paths both fire:
a real failing build is Send-to-AI-eligible, and a real launch crash is captured
by the watcher's parser.

### Artifacts
- `.ralph/iterations/iter-056/build-error/result.json` — live `/result` for the failing build.
- `test/features/apk_install/fixtures/real_logcat_crash_emulator5554.txt` — real crash-buffer dump.
- `test/features/apk_install/apk_crash_test.dart` — +3 real-logcat regression tests (17 pass).
</content>
</invoke>
