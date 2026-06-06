---
tags: [project-doc, openhandapp, gocode, install-apk, runtime-crash, self-heal, android, prd]
date: 2026-06-06
status: planned
issue: "GoCode — after a server-built APK installs, detect a runtime crash on launch, tell the user, and offer 'Send to AI to fix' (the post-install half the Build & Install APK PRD did not cover)."
origin: "Operator follow-up to the Build & Install APK PRD: 'the OS installs the release version of the app (or if it crashes it lets the user know and offers AI to fix?)'. The build-failure self-heal (T-IA7) only covers BUILD-time errors; this PRD adds RUNTIME-crash detection + the same Send-to-AI loop."
runner_note: "QUEUE INTO THE REAL QUEUE: pockethands/.ralph/queue.json (NOT the idle repo-root .ralph/). The live loop runs from cwd OpenHandApp/pockethands. This PRD BUILDS ON the Build & Install APK PRD (T-IA1..T-IA8) — that feature must be present in the tree (it is, on dev as of 2026-06-06)."
---

# GoCode — Post-Install Runtime-Crash Detection + Send-to-AI Self-Heal Sub-PRD

> **Author convention.** Written for execution as an Autopilot (Ralph) loop OR a
> human one-task-at-a-time. Each task (T-RC1 … T-RCn) is independently shippable,
> has a concrete verification step (unit/widget smoke first, then a full
> emulator/adb test via logcat), and is ordered so the app is never left broken.
> Write long docs in ≤150-line batches. **Commit overlay edits BEFORE any Ralph
> op** (AGENTS.md rules 1+5).

---

## 0. The pitch (verbatim intent, distilled)

The **Build & Install APK PRD** (T-IA1…T-IA8) gave GoCode a Replit-style **Install**
button: the server build-farm clones a repo, builds a **release APK**, ships it to
the phone, and the phone installs it on-device. Its self-heal loop (**T-IA7**)
catches **BUILD-time** failures (Gradle/Flutter errors during the server build) →
shows a dialog → **"Send to AI"** seeds a GoCode chat to fix the repo.

**What it does NOT cover — and what the operator explicitly asked about:** the app
**installs fine but then CRASHES at runtime** (on launch, or shortly after). Today
GoCode flips the button to **Open**, the user taps Open, the app dies, and **GoCode
has no idea.** There is no crash capture, no "it crashed" surface, and no Send-to-AI
for a runtime failure.

This PRD closes that gap. After a GoCode-built app is installed and the user opens
it (or GoCode auto-launches it post-install), GoCode:

1. **Watches for a runtime crash** of the just-installed package (launch crash,
   ANR, or an early fatal) using Android `logcat` (the only crash signal available
   to a non-owner app) — captured natively, scoped to the target package.
2. If a crash is detected, **tells the user plainly** ("`<app>` crashed on launch")
   with the **stack trace / fatal log tail** in a dialog — the runtime analog of the
   T-IA7 build-error dialog.
3. Offers **"Send to AI"** → seeds a GoCode chat with the repo + ref + the **runtime
   crash signature** (exception class, top frames, offending file:line when
   resolvable) + the logcat tail, so the agent reads the code, fixes the runtime
   bug if it can, pushes, and tells the user to **rebuild + reinstall**.
4. If no crash is seen within a short watch window, GoCode does nothing (the app is
   fine) — **no false "it crashed" alarms** (the SOLID requirement, mirroring the
   build gate).

Android-only for v1 (same scope as the parent PRD; iOS deferred).

### Is this actually possible? (yes — with two honest caveats)
- **Crash detection from a non-owner app:** Android does NOT push another app's
  crash to us. But we CAN read **`logcat`** (the app already has no special perms
  needed for its OWN process; for ANOTHER package we read the **system log buffer**,
  which on a **debuggable/emulator** build and via the **`READ_LOGS`-free `logcat`
  over adb test path** is fully available, and on-device is available for crashes
  that surface in the main log buffer for apps installed from our session). The
  RELIABLE, always-available path is the **emulator/adb `logcat` capture** (our test
  harness) PLUS an **on-device best-effort** native `logcat -b crash` reader started
  right before we launch the target. **Honest caveat:** on a locked-down physical
  device, reading another package's crash log is restricted; we degrade gracefully
  to "we couldn't confirm a crash — open it and tell us if it failed" rather than
  silently failing. This is a UX line, not a blocker.
- **Process-death vs crash:** a user backgrounding the app is NOT a crash. We only
  treat a **fatal signal** (`FATAL EXCEPTION`, `signal 11 (SIGSEGV)`, `ANR in
  <pkg>`, or a non-zero abort in the target pid within the watch window) as a crash.
  Clean exits / backgrounding are ignored. (Classifier in §3.3.)

---

## 1. Ground truth (audited 2026-06-06 — builds on the shipped APK feature)

### 1.1 The phone app — what already exists (reuse, do not rebuild)
- **Native channel** `gocode/apk_install` in `MainActivity.kt`
  (`pockethands/android/app/src/main/kotlin/com/jeltechsolutions/pockethands/MainActivity.kt`)
  already exposes `installApk` / `isInstalled` / `getInstalledVersion` / `openApp`.
  **This PRD adds crash-watch methods to the SAME channel** (`startCrashWatch`,
  `stopCrashWatch`, `getLastCrash`) — no new channel.
- **`openApp(packageId)`** launches the installed app. The crash-watch must arm
  **before** the launch so an immediate launch-crash isn't missed (§3.2).
- **Send-to-AI seed plumbing is already pure + reusable**
  (`pockethands/lib/features/apk_install/apk_error_dialog.dart`):
  - `buildApkErrorSeed(...)` builds a build-error seed message.
  - `sendApkErrorToAi(...)` stages `pendingIdeSeedProvider` + navigates to
    `NewChatScreen` (the "Continue in GoCode" one-shot seed pattern).
  - `kApkInfraErrorKinds` + `isApkErrorAiFixable(...)` gate infra-vs-repo errors.
  **This PRD adds the RUNTIME analogs** (`buildApkCrashSeed`, `sendApkCrashToAi`)
  alongside them, reusing the same `pendingIdeSeedProvider` + `NewChatScreen` path.
- **`ApkBuildResult`** (`apk_build_service.dart`) carries `classified`, `logTail`,
  `errorStage`. The crash flow introduces a parallel **`ApkCrashReport`** value type
  (pure, unit-testable) — exception class, top frames, file:line, logcat tail, pid,
  packageId, capturedAt.
- **Install↔Open state** is `apkInstalledProvider` (per repo/package). A crash does
  NOT change installed-ness (the app is still installed) — so the button stays
  **Open** but the project row also surfaces a **"crashed — fix?"** affordance (§3.4).

### 1.2 The build/test environment
- **Emulators**: `emulator-5554`, `emulator-5556` (`sdk_gphone64_arm64`); adb at
  `/opt/homebrew/bin/adb` (`v34.0.3`). `adb logcat` is the authoritative crash
  capture for the test/verify path.
- **The server build-farm** (v52, deployed) is NOT changed by this PRD — runtime
  crash detection is **entirely client-side** (native logcat + Dart). The ONLY
  server touch is OPTIONAL (§3.5): a thin endpoint to symbolicate/persist a crash
  report for the seeded chat — deferred to a stretch task, not required for v1.

---

## 2. End-to-end flow (the happy path + the crash path)

```
[Phone] APK install completes (parent PRD) → button is "Open"
   │  user taps Open  (or GoCode auto-launches post-install if that setting is on)
   ▼
[Dart] ApkCrashWatcher.arm(packageId, window=8s)
   │  MethodChannel → startCrashWatch(packageId)
   ▼
[Native] clear a marker; spawn a scoped `logcat` reader filtered to the target
   │  pid/package, buffers FATAL/ANR/SIGSEGV lines; remembers the launch instant
   │  → then openApp(packageId) fires the launch intent
   ▼
   ├─ (no crash within window) → getLastCrash() == null → watcher disposes silently
   │                              the app is fine; GoCode does nothing.
   │
   └─ (crash within window) → native captures the fatal block (exception class,
        stack frames, pid) → getLastCrash() returns an ApkCrashReport
        ▼
   [Dart] classify the crash (§3.3): is it a real fatal we can attribute to the
        target package? if yes →
        ▼
   [Phone] show ApkCrashDialog: "<app> crashed on launch" + stack tail +
        "Close" / "Send to AI"
        ▼
   [Send to AI] buildApkCrashSeed(repo, ref, module, crashReport) →
        pendingIdeSeedProvider → NewChatScreen (same one-shot seed path as T-IA7)
        → agent reads code, fixes the runtime bug, pushes, tells user to
          "rebuild + reinstall" (it must REBUILD — a runtime fix changes source,
          so the APK must be rebuilt, not just re-installed).
```

The watch window, launch instant, and "first fatal wins" rule are all in native so
a crash that happens in the first 200ms (before Dart could poll) is still caught.

---

## 3. Architecture & key decisions

### 3.1 Crash capture = native scoped `logcat` (the only viable signal)

**Decision: capture crashes natively via a scoped `logcat` reader**, started by
`startCrashWatch(packageId)` and stopped by `stopCrashWatch()`, exposing the first
fatal via `getLastCrash()`. Rationale + mechanics:

- A non-owner app cannot register a global `UncaughtExceptionHandler` for ANOTHER
  package. The portable signal is the **system log**. We read it with a child
  `logcat` process (or `android.util.Log` reader) **filtered to the target package's
  pid** (resolved via `ActivityManager.getRunningAppProcesses()` / `pidof` on the
  emulator path) and to **crash-relevant tags/levels** (`AndroidRuntime:E`,
  `*:F` fatal, the `crash` buffer where available: `logcat -b crash`).
- **What counts as the target's crash:** a `FATAL EXCEPTION` block whose process
  line names the target package, OR a `signal 11/6/4` death of the target pid, OR
  an `ANR in <targetPackage>`. The native side parses the **first** such block in
  the window and stops (first-fatal-wins).
- **Emulator/adb path (authoritative for tests):** the verify step uses
  `adb logcat -b crash -d` + `adb logcat *:E` filtered to the package — this is the
  harness that proves the native parser against a real crash (see §6 matrix). The
  native in-app reader uses the same parsing on the device-local log.
- **On-device best-effort + graceful degrade:** if the OS denies reading the target
  package's crash log (locked-down device, no `READ_LOGS`), `getLastCrash()` returns
  a sentinel `unavailable` (NOT a false "no crash") → the UI shows a softer
  "Couldn't auto-detect — did `<app>` open OK? If it crashed, tap Fix" with a manual
  **"It crashed — Send to AI"** path (§3.4). Never silently swallow.

### 3.2 Arm-before-launch (no missed launch-crashes)

`openApp()` must NOT be the trigger point on its own — a launch crash can fire in
<200ms. So:
- The Dart `ApkCrashWatcher.armAndLaunch(packageId)` calls native
  `startCrashWatch(packageId)` **first** (records `launchInstant`, starts the
  reader), **then** `openApp(packageId)`. The watch window (default **8s**,
  tunable) runs from `launchInstant`.
- On app-resume/screen-focus back in GoCode (the user returns after the target
  crashed or was dismissed), Dart calls `getLastCrash()`. If non-null and within
  the window → surface it. The native reader also self-stops at window end to avoid
  a runaway logcat process (always `stopCrashWatch()` in a `finally`/`dispose`).

### 3.3 Crash classifier (SOLID — no false alarms)

A pure Dart `classifyApkCrash(ApkCrashReport)` (mirrors `isApkErrorAiFixable`):
- **Real, AI-fixable crash:** a parsed `FATAL EXCEPTION` / native signal / ANR
  attributable to the target package with a stack → `aiFixable:true`.
- **Not a crash:** empty report, clean process exit, or a fatal NOT attributable to
  the target package (e.g. a system service log that leaked into the buffer) →
  `aiFixable:false` → no dialog.
- **Unattributable / unavailable:** log access denied or ambiguous → `unknown`
  → show the SOFT "couldn't auto-detect, tell us if it crashed" path, never a hard
  "it crashed" claim.
- Exception-class + top-frame extraction yields a **crash signature**
  (`exceptionClass`, `topFrames[]`, `file:line` when a project frame is resolvable)
  used for both the dialog summary and the AI seed. Reused dedupe: the same
  signature within a session won't re-prompt twice.

### 3.4 UI surfacing (mirror the build-error dialog, runtime flavour)

- **`ApkCrashDialog`** (new, mirrors `ApkBuildErrorDialog`): icon + "`<app>` crashed
  on launch" + the **exception class** as the cause line + a scrollable **stack/log
  tail** + "Close" / **"Send to AI"** (`auto_fix_high` icon, `ValueKey`-tagged for
  widget tests). For the `unknown`/`unavailable` case it renders the SOFTER copy
  ("Couldn't auto-detect a crash…") and the same Send-to-AI button (the user
  asserting it crashed is enough to seed a chat — the agent will ask for detail).
- **Project-row affordance:** when a crash is recorded for a repo's package, the
  `install_app_bar_action` (and later the row) shows a small **"crashed — fix?"**
  chip/badge next to **Open**, so the user can re-open the fix flow without
  re-launching. Cleared once the user rebuilds+reinstalls a new versionCode, or
  dismisses it.
- **Auto-launch tie-in (optional):** if a post-install "open automatically" setting
  is on, `armAndLaunch` runs straight after install so a launch-crash is caught with
  zero user taps. Off by default (the parent PRD installs then flips to Open).

### 3.5 The Send-to-AI runtime seed (reuse the T-IA7 plumbing verbatim)

- **`buildApkCrashSeed({repo, gitProvider, ref, moduleDir, crash})`** (pure, mirrors
  `buildApkErrorSeed`): frames the task as *"the installed app crashed at runtime —
  read the code, fix the runtime bug, push, then tell me to **rebuild + reinstall**"*
  (note: REBUILD, not just reinstall — a source fix needs a fresh APK). Carries:
  repo/ref/module, the **exception class**, the **top frames**, the resolved
  **file:line** when a project frame exists, and the **logcat tail** (capped like
  `kApkErrorSeedMaxLogChars`). If the fix needs secrets/native config the agent
  can't supply, it must say so.
- **`sendApkCrashToAi(...)`** (mirrors `sendApkErrorToAi`): stages
  `pendingIdeSeedProvider` (the EXISTING one-shot) + `router.pushNamed(NewChatScreen…
  {repo, gitProvider})`. **No new provider, no new chat engine, no new route.**
- **Boundary (mirror §3.6 of the parent):** a crash that is clearly NOT the repo's
  fault — e.g. the GoCode-installer keystore/signature mismatch, "app not installed"
  from a bad transfer, or an emulator/device infra error — is NOT sent to the user's
  AI. Those surface as "install/runtime environment issue" with a retry, not a code
  fix. The classifier's `aiFixable` flag enforces this.

### 3.6 OPTIONAL server touch (stretch — NOT required for v1)

Everything above is client-only. A **stretch** task (T-RC5, optional) MAY add a thin
per-user overlay endpoint `POST /api/v1/apk/crash` to (a) persist a crash report so
the seeded chat can reference a stable id, and (b) best-effort **symbolicate** native
frames against the build's mapping if the build-farm retained it. This is gated
behind "ship if time" — v1's seed inlines the crash text directly, needing no server.

---

## 4. Task breakdown (smoke first, then full emulator/logcat test — each verifiable)

> **Build order rationale:** build the pure crash model + classifier + seed FIRST
> (fully unit-testable, no device), then the native logcat reader, then the UI, then
> the optional server. The app is never left broken; each task ships green tests.

### T-RC1 — Crash model + classifier + seed (pure Dart, zero device)
- New `apk_crash.dart`: `ApkCrashReport` value type (`exceptionClass`, `topFrames`,
  `fileLine?`, `logTail`, `pid?`, `packageId`, `capturedAt`, `availability` ∈
  {detected, none, unavailable}). `classifyApkCrash(...)` → {aiFixable, kind,
  signature}. `buildApkCrashSeed(...)` (mirrors `buildApkErrorSeed`, REBUILD copy).
  A pure **logcat parser** `parseFatalBlock(String logcat, {packageId})` that
  extracts the first attributable `FATAL EXCEPTION` / `signal N` / `ANR` block.
- **Verify (smoke):** unit tests over captured real logcat fixtures — a Flutter
  `NullThrownError`/`Exception` launch crash, a native `signal 11`, an `ANR in`, a
  clean log (→ none), a foreign-package fatal (→ not attributable), an empty/denied
  log (→ unavailable). Seed snapshot includes exception class + file:line + tail and
  says "rebuild + reinstall". `classifyApkCrash` gates infra-vs-repo correctly.

### T-RC2 — Native crash-watch on the existing channel (Kotlin)
- Extend `MainActivity.kt`'s `gocode/apk_install` channel with `startCrashWatch(
  packageId)`, `stopCrashWatch()`, `getLastCrash()` → a scoped `logcat` reader
  (filtered to the target pid/package + `*:E`/`-b crash`), first-fatal-wins,
  self-stops at window end, returns a map matching `ApkCrashReport`. Arm-before-
  launch helper so `openApp` can't miss a launch crash. Graceful `unavailable` when
  log access is denied (no crash claimed).
- **Verify (full, emulator):** install a deliberately-crashing demo APK on
  `emulator-5554`; `startCrashWatch` + `openApp` → `getLastCrash()` returns the
  fatal with the right exception class + pid; a clean demo APK → `getLastCrash()`
  null; cross-check against `adb logcat -b crash -d`.

### T-RC3 — Dart `ApkCrashWatcher` + `armAndLaunch` + provider state
- New `apk_crash_watcher.dart`: wraps the channel (`armAndLaunch(packageId,
  window)`, `poll()`, `dispose()` → always `stopCrashWatch`). A
  `apkLastCrashProvider` keyed by repo/package holding the latest `ApkCrashReport`
  for the row affordance. Re-poll on app-resume/screen-focus.
- **Verify (smoke):** unit tests with a fake channel — armAndLaunch arms then
  launches in order; a fatal from the fake surfaces via the provider; window expiry
  disposes the watcher and calls stopCrashWatch; resume re-polls.

### T-RC4 — `ApkCrashDialog` + Send-to-AI + row affordance (UI)
- New `apk_crash_dialog.dart` (mirrors `apk_error_dialog.dart`): the crash dialog
  (`ValueKey('apk-crash-dialog')`, `apk-crash-send-to-ai-button`,
  `apk-crash-close-button`) + `sendApkCrashToAi(...)` (reuses
  `pendingIdeSeedProvider` + `NewChatScreen`). Wire the **"crashed — fix?"** chip
  into `install_app_bar_action` next to Open, driven by `apkLastCrashProvider`.
  Hook the post-install/Open path to `armAndLaunch` so a crash auto-surfaces the
  dialog. The SOFT `unavailable`/`unknown` copy path renders too.
- **Verify (full, emulator + widget):** widget tests — dialog renders class + tail,
  Send-to-AI pops `true`, seed staged for the right repo; the chip shows only when a
  crash is recorded and clears on a new install. Full: install a crashing repo build
  on `emulator-5554`, tap Open → crash dialog appears → Send to AI seeds a chat with
  the runtime signature.

### T-RC5 — (OPTIONAL, ship if time) server crash-persist/symbolicate
- Thin per-user overlay `POST /api/v1/apk/crash` (JWT-scoped, `extra="forbid"`,
  mirrors `apk_build.py`): persists a crash report under `github:<id>` and returns a
  stable `crashId` the seed can reference; best-effort native-frame symbolication if
  the build retained a mapping. New `Dockerfile.v<N>` overlay deploy (runbook §2.5),
  in-container import smoke, route-reachability check. **Skip if the queue is tight;
  v1 inlines the crash text and needs no server.**
- **Verify:** `curl` POST a crash report with a real JWT → `{crashId}`; a second
  user can't read it; route reachable on `https://oh.jeltechsolutions.com`.

### T-RC6 — Catalog + docs + E2E timing note
- Add a GOCODE_FEATURE_CATALOG entry + a `docs/` summary
  (`GOCODE_APK_RUNTIME_CRASH_SELFHEAL_SUMMARY.md`) ledgering T-RC1…T-RC5, the watch
  window/env knobs, and the honest device-vs-emulator caveat. Update the parent
  feature's catalog line to note runtime-crash coverage now exists.
- **Verify:** catalog + summary present; the deferred on-device E2E (crash → dialog
  → Send to AI → agent fix → rebuild+reinstall → no crash) is documented as the
  human/agent acceptance script in `docs/test-reports/`.

---

## 5. Per-user isolation & security (non-negotiable — AGENTS.md rule 3)

- Crash capture is **client-local** (the user's own device log for the app they just
  installed) — no cross-user data path in v1.
- If T-RC5 ships, crash reports are namespaced by `github:<id>` from the JWT `sub`
  (never the body; `extra="forbid"`); a user can only read their own `crashId`.
- The **logcat reader is scoped to the target package/pid** — it must NOT slurp the
  whole system log into the seed (privacy + context bloat). Only the attributable
  fatal block + a bounded tail go into the report.
- The seed carries **only** the crash signature + repo context the agent needs — no
  device identifiers, no other apps' logs.

## 6. Testing matrix (operator emphasised "test as much as you can")

| Layer | Smoke | Full |
|---|---|---|
| Crash model/classifier/seed (T-RC1) | unit: Flutter crash / native signal / ANR / clean / foreign / denied fixtures; seed snapshot; classifier gating | n/a (pure) |
| Native crash-watch (T-RC2) | n/a | install crashing demo APK on `emulator-5554`; `getLastCrash` returns the fatal; clean APK → null; cross-check `adb logcat -b crash -d` |
| Dart watcher (T-RC3) | unit: arm-then-launch order; fatal surfaces; window-expiry disposes; resume re-polls | watcher against a real emulator crash |
| Dialog + Send-to-AI + chip (T-RC4) | widget: dialog renders; Send-to-AI pops true + stages seed; chip visibility | emulator: crashing repo build → Open → crash dialog → Send to AI seeds chat |
| Server persist (T-RC5, optional) | `curl` POST crash → `{crashId}`; cross-user 404 | route reachable on prod URL with real JWT |
| Full E2E (T-RC4/6) | one crashing repo: install → Open → crash dialog | agent fix → **rebuild + reinstall** → app launches clean (no crash) |

**Use `emulator-5554` for adb/logcat verification.** Build a deliberately-crashing
demo (e.g. `throw StateError(...)` in `main()` of a `flutter create` app) as the
fixture so the crash path is reproducible without depending on a real broken repo.

## 7. Honest caveats (state these plainly; do not over-promise)

- **Crash detection is best-effort on locked-down physical devices.** Reading
  another package's crash log is restricted without `READ_LOGS`/owner status. On
  emulators and debuggable contexts it's reliable; on a stock locked device we
  **degrade to a manual "did it crash? tap Fix" prompt** rather than claim "no
  crash" or "it crashed" falsely. This is a UX line, not a blocker.
- **We catch LAUNCH-window crashes, not every later crash.** The watch window
  (default 8s, tunable) covers launch + early-runtime fatals — the common case for a
  freshly-built sideload. A crash 10 minutes later (deep in a flow) is out of scope
  for v1; the user can still hit the row's "crashed — fix?" path manually.
- **A runtime fix needs a REBUILD, not just a reinstall.** Unlike a transient infra
  retry, the agent changes source → the server must rebuild the APK → the user
  reinstalls the new versionCode. The seed copy says this explicitly.
- **Not every crash is AI-fixable** (missing native lib, device-specific, needs
  secrets). The agent says so plainly when it can't — mirrors the build self-heal.
- **iOS is out of scope** (same as the parent PRD).

## 8. Non-goals (do NOT build in v1)

- **No iOS crash detection** (deferred with the rest of iOS).
- **No always-on background crash monitoring** — we watch only the post-install
  launch window, not the app's whole lifetime.
- **No third-party crash SDK** (Crashlytics/Sentry) injected into the user's repo —
  we read the OS log; we do not modify the built app to phone-home.
- **No silent auto-fix-and-reinstall** without the user — the user always sees the
  crash + chooses Send to AI, and always confirms the OS reinstall (parent PRD §7).
- **No symbolication requirement for v1** — raw frames + file:line when resolvable is
  enough to seed a useful fix; full symbolication is the optional T-RC5 stretch.
- **No capture of OTHER apps' crashes** — strictly the just-installed target package.

## 9. Open questions (resolve during build, don't block)

- **Watch window length:** 8s default — long enough for cold-start + a launch crash,
  short enough not to leave a logcat reader running. Make it an env/const knob;
  confirm against real cold-start times on the emulator in T-RC2.
- **`logcat -b crash` availability:** prefer the dedicated crash buffer where
  present; fall back to `*:E` main-buffer parsing. Decide the exact filter in T-RC2
  against both emulator API levels available.
- **Row affordance lifetime:** clear the "crashed — fix?" chip on a new install of a
  higher versionCode (a rebuild happened) vs. an explicit dismiss — pick the less
  noisy default in T-RC4.
- **Auto-launch-after-install:** wire `armAndLaunch` into the install-complete path
  behind a setting (default off) so a launch crash can be caught with zero taps —
  confirm it doesn't fight the parent PRD's Install→Open flip.
- **Server persist (T-RC5):** ship only if the queue has room; v1 is fully
  functional client-only.

> **Net:** GoCode gains the missing **post-install half** of the install story — after
> a server-built release APK installs, GoCode watches for a launch-window crash via a
> scoped native `logcat` reader, tells the user plainly when the app dies, and offers
> the SAME **Send to AI** self-heal (seeded with the runtime crash signature) that the
> build-failure flow uses — closing the operator's loop: *"the OS installs the release
> app, or if it crashes it lets the user know and offers AI to fix."* Client-only for
> v1 (optional server persist/symbolicate as a stretch), Android-only, with a SOLID
> no-false-alarm classifier and graceful degrade on locked-down devices.
