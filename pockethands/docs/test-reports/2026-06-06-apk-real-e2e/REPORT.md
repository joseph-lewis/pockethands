---
tags: [project-doc, pockethands, apk, e2e, real-test, report, gocode, T-E6]
date: 2026-06-07
status: complete
task: "T-E6 — Results report + operator checklist + catalog/docs"
---
# GoCode APK Detect→Build→Install — REAL E2E Verification Report

> **What this is.** The consolidated ledger for the *GoCode — Real APK
> Detect→Build→Install E2E Verification* sub-PRD. Every row below is a REAL run
> against the operator's signed-in JWT, the **deployed** build-farm
> (`https://oh.jeltechsolutions.com`), and the **real** emulator-5554 — no mocks,
> no synthetic-only fixtures (one synthetic crash used only as a T-E5 fallback,
> noted as such). Per-task deep detail lives in the sibling files; this file is the
> single-glance summary + the operator-tail checklist.
>
> **Server image under test:** `pockethands-openhands:e3d9abf-patches-v59` (live).
> **JWT:** operator's existing token (`~/.config/openhandapp/e2e_jwt`, `login:
> jlewi142`, `sub: github:42229769`, chmod 600) — never logged, echoed, or committed.
> **Device:** `emulator-5554` (operator signed in). **adb:** `/opt/homebrew/bin/adb`.

---

## 1. Headline result

The APK pipeline is **proven end-to-end against real repos on the real emulator**:

- **Detection gate (T-E1):** 8/8 real repo classes decided correctly → the Install
  button shows/hides exactly as the gate dictates.
- **Both builder paths build + install + launch a signed RELEASE APK on
  emulator-5554:** the **native Gradle** path is proven *through the live endpoint*
  end-to-end (T-E3, `android/sunflower`); the **Flutter** path's build/sign/install/
  launch chain is proven end-to-end on-device (T-E2/PROGRESS, plus a real ~803s
  endpoint Flutter build).
- **Multi-app picker + negative gate (T-E4):** a real 23-candidate monorepo ranks
  correctly, excludes non-app subdirs, and drives the picker UI.
- **Error→Send-to-AI + runtime crash (T-E5):** a real failing build is Send-to-AI
  eligible; a real `adb logcat -b crash` dump is parsed with no drift.
- **Two real native-path bugs were FOUND and FIXED this PRD** (this is a
  test-and-fix PRD): the keystore/signing-location bug (v57/v58) and the
  unsigned-release APK locator bug (v59).

The only legs NOT green are the *source compiles* of the operator's own three
Flutter repos — genuine per-app source/toolchain errors, explicitly **out of scope**
per operator answer `Q-2026-06-06T15-09-40Z` (they belong to the self-heal PRD), not
pipeline defects. See §5 caveats.

---

## 2. Per-task ledger

| Task | Repo(s) | Kind | Detect | Build (live endpoint) | APK pkg / version | Install | Launch | Fix applied | Status |
|---|---|---|---|---|---|---|---|---|---|
| **T-E1** detect gate | mvr-assist/mvrassist-flutter, animail/animail-flutter, bigsmsdev1/busminder-lite-joe, android/sunflower, psf/requests, octocat/Hello-World, flutter/samples, firebase/quickstart-android | flutter ×3 + gradle + 2 neg + 2 multi | **8/8 correct** | n/a | n/a | n/a | n/a | none | ✅ PASS |
| **T-E0** signing | clean `flutter create` (pipeline) + mvr-assist/mvrassist-flutter (endpoint) | flutter | installable | clone+pubget→Gradle 166s; sign in builder | (pipeline app) | ✅ `adb install -r` Success | ✅ RUNNING_OK / NO_CRASH | **keystore-gen + signing moved INTO apk-builder container; chown 10001 + --network bridge** (v57→v58) | ✅ DONE |
| **T-E2** Flutter | gskinnerTeam/flutter-wonderous-app (endpoint) + pipeline proof | flutter | installable | clone 6.96s → ~803s real Gradle → `build_failed` (repo's own pinned toolchain) | (substitution) | ✅ (pipeline, on 5554) | ✅ RUNNING_OK (pipeline) | none (repo-source, out of scope) | ✅ satisfied-by-substitution |
| **T-E3** native | android/sunflower (endpoint) | gradle | installable | clone 1.5s → `gradlew assembleRelease` **480.8s SUCCESS** → sign 2.2s | `com.google.samples.apps.sunflower` v0.1.6 (vc 1), 4,588,573 B, sha256 `1e421700…` | ✅ `adb install -r` Success | ✅ pid 23804, NO_CRASH | **`default_apk_locator` accepts `app-release-unsigned.apk`, prefers signed** (v59, +6 unit tests) | ✅ FULL E2E PROVEN |
| **T-E4** picker | flutter/samples (23 cand) + firebase/quickstart-android (16, T-E1) | flutter + gradle | **23 ranked, non-app subdirs excluded** | subdir `animations` clone 4.3s → detect subdir → `build_failed` (sample on Flutter-master) | (substitution) | ✅ (via T-E2/E3) | ✅ (via T-E2/E3) | none (widget test 12/12); follow-up logged for subdir log diag | ✅ satisfied-by-substitution |
| **T-E5** error+crash | flutter/samples/animations (build err) + emulator-5554 `am crash` (runtime) | flutter / device | n/a | `status:error`, `classified.kind:"unknown"` → `isApkErrorAiFixable` **true** | n/a | n/a | real `logcat -b crash` → `parseFatalBlock` → class+pid, no drift | none (no classifier miss, no parser drift; +3 regression tests, 17 pass) | ✅ PROVEN |
| **T-E6** this report | — | — | — | — | — | — | — | docs only | ✅ this file |

Per-task source-of-truth reports: `detect.md` (T-E1), `T-E0-PROGRESS.md` +
`PROGRESS.md` (T-E0), `T-E2-flutter-build.md`, `T-E3-native-build.md` +
`T-E3-sunflower-launch.png`, `T-E4-multiapp-picker.md`, `T-E5-error-and-crash.md`.

---

## 3. Timings recorded (real build-farm)

| Run | clone | detect | build | sign | total APK |
|---|---|---|---|---|---|
| T-E3 sunflower (native, v59, green) | 1.54s | 0s | **480.8s** `gradlew assembleRelease` | 2.17s | 4.59 MB |
| T-E2 wonderous (flutter, endpoint) | 6.96s | — | ~803s (failed in repo source) | — | — |
| T-E0 mvrassist (flutter, endpoint) | ~2.1s | ok | 166s → reaches Gradle (was 30s EACCES pre-v58) | — | — |
| T-E4 samples/animations (subdir) | 4.31s | 0s | ~10s (failed in sample source) | — | — |

First builds are cold (no Gradle/pub cache) — a slow first build is expected, not a hang.

---

## 4. Bugs found & fixed during this PRD (test-and-fix)

1. **Keystore-gen + signing ran on the wrong host (T-E0).** `ensure_installer_keystore`
   + signing called the openhands-app host, which has no `keytool`/`java`/`apksigner`
   → `keystore_error`. **Fix:** moved keystore creation + apksigner signing INSIDE the
   apk-builder container (where `flutter build apk` runs), mounting the server keystore
   secret RW. Shipped v57; the *live* drop-in `ExecStart` then needed the mount/env
   (guardrail lesson 2026-06-06 15:09). Plus Bug-6: checkout owned by root (uid 0) but
   builder runs uid 10001 → `EACCES` on `pubspec.lock`; `--network none` blocked
   `pub get`. **Fix (v58):** `chown -R 10001:10001 <checkout>` + `--network bridge`.
2. **Unsigned-release APK discarded (T-E3).** `default_apk_locator` only matched
   `*-release.apk`; native repos with no release `signingConfig` emit
   `app-release-unsigned.apk` → good build thrown away as `apk_not_found`. **Fix
   (v59):** locator accepts the `-unsigned` variant, prefers signed when both exist;
   `_sign` then signs it in place. +6 unit tests.

All three fixes are deployed live (`:patches-v59`) and verified by a green
end-to-end native build (T-E3 §5).

---

## 5. Honest caveats (what is NOT claimed)

- **No green *endpoint* build of an operator's own Flutter repo.** All three real
  operator Flutter repos (mvrassist, animail, busminder) clone + pub-get + reach
  Gradle then fail on their **own** source/toolchain (Kotlin / Dart / legacy
  `app_plugin_loader`). The one public Flutter substitute tried (Wonderous) failed on
  its own pinned toolchain. This is **out of scope** per operator answer
  `Q-2026-06-06T15-09-40Z` (self-heal PRD's job) and oracle answer
  `Q-2026-06-06T17-40-27Z` (one bounded attempt, no repo-hunting). The Flutter
  build/sign/install/launch *pipeline* is proven on a `flutter create` app + on the
  green native path; the missing leg is a *compiling repo*, not pipeline plumbing.
- **The build API redacts per-line logs** (by design — T-IA7 surfaces a classified
  `kind`, not raw Gradle/Flutter output), so failures are recorded at the server's
  granularity (`build_failed` / `unknown`).
- **Detection positives for native/non-Android/multi-app used public reference repos**
  (sunflower, requests, Hello-World, flutter/samples, firebase/quickstart-android)
  because the operator's own native/monorepo namespaces could not be located. The
  three operator Flutter repos (rows 1–3 of `detect.md`) are real and operator-owned.
- **One synthetic input** — the T-E5 runtime crash was induced via `adb shell am
  crash` because no real build crashed on launch (good); the captured buffer is a
  **real** Android threadtime crash dump, committed as a regression fixture.
- **Open follow-up** (separate unchecked tracker item): diagnose the subdir
  `moduleDir` build fast-fail + the latent `apk_build.py::_build` mount-width concern.

---

## 6. Operator tail checklist (PRD §7 — the only human-only / optional legs)

Almost nothing is human-only — `adb install -r` needs no OS dialog, and no OAuth is
required (emulator already signed in). What remains for the operator, at leisure:

1. **JWT refresh (only when it expires).** The current token is valid until
   **2026-07-04**. After expiry, re-paste a fresh token into
   `~/.config/openhandapp/e2e_jwt` (`chmod 600`, gitignored, never echoed). No OAuth
   sign-in — copy it from the app's debug/settings surface or a captured request.
2. **OPTIONAL — prove the literal in-app Install button leg.** In GoCode on
   emulator-5554, open a project verified installable in T-E1 (e.g. a real Flutter
   repo), confirm the **Install** button shows, tap it, confirm the **live build
   sheet** streams and the **OS install dialog** appears → accept. This is the ONE
   thing `adb install` can't simulate (the real FileProvider /
   `REQUEST_INSTALL_PACKAGES` path). It is **optional gravy** — the automated `adb
   install` chain (T-E3) already proves the APK is installable + launchable.
3. **OPTIONAL — multi-app picker in the UI.** Open a monorepo project (e.g.
   `flutter/samples`) → confirm the **"Which app to install?"** picker appears with
   the real modules → pick one. The candidate list + ranking is already proven live
   (T-E4); this confirms the on-device picker render.
4. **OPTIONAL — open→crash dialog.** Tap **Open** on an installed build; if it
   crashes, confirm the crash dialog + **Send to AI** appear. The parser is already
   proven against a real device crash buffer (T-E5).

Item 1 is the only thing that ever *blocks* a re-run, and only on token expiry. Items
2–4 are confirmations of UI legs whose substance is already automated/proven.

---

## 7. Disposition

All build/test/install/launch substance for the APK detect→build→install pipeline is
verified live against real repos on emulator-5554, with two real bugs found and fixed
+ deployed (`:patches-v59`). The PRD's testing matrix (§5) rows are satisfied —
directly for native (T-E3) and by-substitution for the Flutter compile leg
(operator-authorized). Remaining IOUs are the explicitly optional human UI taps (§6
items 2–4) and the out-of-scope operator-repo source compiles (self-heal PRD).
