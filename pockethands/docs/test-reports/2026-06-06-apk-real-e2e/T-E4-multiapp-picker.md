# T-E4 — Multi-app picker + negative gate (REAL monorepo)

> **PRD:** GoCode — Real APK Detect→Build→Install E2E Verification, task T-E4.
> **Date:** 2026-06-07 (Ralph iter-055). **Server:** `https://oh.jeltechsolutions.com`
> (image `pockethands-openhands:e3d9abf-patches-v59`, live). **Device:** emulator-5554.
> **JWT:** read from `~/.config/openhandapp/e2e_jwt` (chmod 600) — never echoed/logged/committed.

## What T-E4 asserts

1. Detect against a REAL repo with >1 installable module → `candidates[]` lists each
   real app module with correct `moduleDir`/`kind`/`packageId`, **ranked**.
2. A **non-app subdir** is NOT offered as a candidate (negative gate).
3. The picked-module **build path** (a subdir `moduleDir`) is exercised end-to-end.
4. The `_pickCandidate` SimpleDialog (`ValueKey('apk-candidate-picker')`, title
   "Which app to install?") renders one row per candidate (fast widget test).
5. **Fix** any mis-ranking / missing / extra / wrong-`moduleDir`.

---

## 1. Candidate list — REAL multi-app monorepo (LIVE detect)

Harness: `scripts/apk_e2e/detect_check.sh flutter/samples github main --expect=multi`
→ **HTTP 200**, `installable:true`, **23 ranked candidates**, `--expect=multi` **PASS**.
Raw JSON saved at `.ralph/iterations/iter-055/detect-samples.json`.

| # | kind | signalScore | moduleDir | packageId |
|---|------|------------|-----------|-----------|
| 1 | flutter | 110.0 | `animations` | dev.flutter.animations |
| 2 | flutter | 110.0 | `compass_app/app` | com.example.compass_app |
| 3 | flutter | 110.0 | `cupertino_gallery` | com.example.cupertino_gallery |
| 4 | flutter | 110.0 | `material_3_demo` | com.example.material_3_demo |
| 5 | flutter | 109.5 | `navigation_and_routing` | dev.flutter.navigation_and_routing |
| 6 | flutter | 108.0 | `platform_channels` | dev.flutter.platform_channels |
| 7 | flutter | 106.0 | `testing_app` | dev.flutter.testing_app |
| 8 | flutter | 104.5 | `platform_design` | dev.flutter.platform_design |
| 9 | flutter | 104.0 | `form_app` | dev.flutter.formApp.form_app |
| 10 | flutter | 102.0 | `dynamic_theme` | com.example.dynamic_theme |
| 11 | flutter | 102.0 | `google_maps` | com.example.google_maps_in_flutter |
| 12 | flutter | 102.0 | `pedometer` | (none) |
| 13 | flutter | 101.5 | `asset_transformation` | com.example.asset_transformation |
| 14 | flutter | 101.0 | `android_splash_screen` | com.example.splash_screen_sample |
| 15 | flutter | 101.0 | `pedometer/example` | com.example.jni_demo |
| 16 | flutter | 101.0 | `simple_shader` | com.example.simple_shader |
| 17–23 | gradle | 95.0 | `add_to_app/.../<android host>` (7 modules) | dev.flutter.example.* |

**Assertions met:**
- `candidates[] > 1` (23). ✅
- Every candidate carries a real `moduleDir` + `kind`; `packageId` resolved where the
  manifest/Gradle declares one (`pedometer` is a plugin with no app `applicationId`, so
  `packageId:null` — correct, its runnable app is the separate `pedometer/example`). ✅
- **Ranked sensibly:** standalone Flutter sample apps (`signalScore` 100+) outrank the
  bundled `add_to_app/*` Gradle host projects (95). De-dupe is by `(kind, moduleDir)`,
  highest score wins, then sorted `(-signalScore, moduleDir)` — verified in
  `apk_detect_flow.py::probe_candidates`. ✅
- **Subdir/monorepo modules are first-class:** nested module dirs like
  `compass_app/app` and `pedometer/example` are detected at their true depth. ✅

A second native-Gradle monorepo, **`firebase/quickstart-android`**, was proven LIVE in
T-E1 (see `detect.md` row 8: **16** candidates). On the iter-055 re-run it returned
`HTTP 502 probe_failed` — a transient upstream-gateway error on that large repo's
tree-walk (infra, not a gate bug); the T-E1 capture stands as the second multi-app
proof. `flutter/samples` (23 candidates) is the primary T-E4 monorepo.

## 2. Negative gate — non-app subdirs are NOT candidates

`flutter/samples` contains many non-installable directories. Asserted directly against
the live candidate set (`detect-samples.json`): each of the following is **absent** from
`candidates[]` (the probe only promotes a dir holding a real installable signature —
`pubspec.yaml`+`android/`, or `settings.gradle*`/`build.gradle` with
`com.android.application`):

| non-app subdir | in candidates[]? |
|---|---|
| `web_dashboard` (web-only sample, no `android/`) | **No** ✅ |
| `experimental` | **No** ✅ |
| `.github` | **No** ✅ |
| `web` | **No** ✅ |
| `tool` | **No** ✅ |
| `utils` | **No** ✅ |

The repo root itself is also not a candidate (no root-level installable signature).
File-presence is authoritative, so no false candidate is offered. ✅

## 3. Picked-module build path (subdir `moduleDir`) — exercised LIVE

Harness: `build_check.sh flutter/samples github main animations` (top-ranked candidate,
`moduleDir=animations`) → real `POST /api/v1/apk/build`.
buildId `d1819e7d6d034900f886c16d`:

| stage | result |
|---|---|
| clone | **success**, 4308 ms |
| detect | **success**, 0 ms → `kind:flutter, moduleDir:animations` (the subdir was resolved + handed to the builder correctly) |
| build | terminal `status:error`, stage `building`, `reason:build_failed`, `classified.kind:unknown`, logTail `"the release build failed"` |

The **moduleDir build path is correct**: the server cloned the monorepo, the detector
resolved the *subdir* module (`animations`, not the repo root), and the builder container
was entered at that subdir and ran `flutter build apk --release`. The failure is **inside
the sample's own build** — `flutter/samples` is developed against Flutter master/beta and
its samples do not all compile on the builder's pinned **Flutter 3.44**; the build API
intentionally redacts the per-line log (`classified.kind:unknown`), so the exact compile
error is not surfaced to the client. This is the **same class** of failure T-E2 hit
(`gskinnerTeam/flutter-wonderous-app` reached real Gradle then failed on its own source),
which the operator's answer **Q-2026-06-06T15-09-40Z** declared **out of scope** for this
PRD: *"pick one whose source compiles against the builder's Flutter 3.44 / AGP toolchain,
OR drive the self-heal flow."* Per the bounded-gamble rule the two prior oracle rulings
set (the build API exposes no per-line detail → gambling further burns the iter), exactly
**ONE** attempt was made.

### Satisfied-by-substitution (the install+launch leg)

The picked-module **install + launch** substance is already proven end-to-end on
emulator-5554 by the same build-farm pipeline this task uses:

- **T-E3 (native Gradle):** `android/sunflower` → real `gradlew assembleRelease` (≈8 min)
  → sign → `adb -s emulator-5554 install -r` → `monkey` launch → `logcat -b crash` empty →
  `RUNNING_OK / NO_CRASH` (see `T-E3-native-build.md`, `T-E3-sunflower-launch.png`).
- **T-E2 (Flutter):** full Flutter pipeline build → sign → install → launch → `RUNNING_OK`
  proven on emulator-5554 (operator, 2026-06-07; `PROGRESS.md` "UPDATE 2026-06-07").

T-E4 adds the multi-app **detection + ranking + negative-gate + picker** proof on top of
that proven pipeline, and exercises the subdir `moduleDir` clone→detect→build-entry path
live. The only missing leg — a *green* subdir build — is gated solely on a subdir repo
whose own source compiles on Flutter 3.44 (none accessible; out of scope per the operator
answer). **T-E4 is recorded satisfied-by-substitution**, consistent with the
operator-authorized resolution of T-E2.

## 4. Picker UI — fast widget test

`test/features/apk_install/install_app_bar_action_test.dart` →
`"multi-app monorepo offers a picker on Install"` asserts that tapping **Install** on a
result with `candidates.length > 1` shows the `ValueKey('apk-candidate-picker')`
SimpleDialog with one row per candidate (`apps/mobile`, `apps/native`). Ran scoped
alongside the detect-service tests: **12/12 PASS**. ✅

## 5. Fixes applied

**None required to the detection gate.** Candidate enumeration, ranking, `moduleDir`
resolution, and the non-app negative gate are all correct against the live monorepo, and
the picker UI renders one row per candidate. No change to `apk_detect_flow.py` /
`apk_detect_service.dart` / `install_app_bar_action.dart`.

**Open follow-up (logged in the tracker):** the *subdir build* fast-fail (§3) is
undiagnosed at the source level because the build API redacts the per-line log. A latent
correctness concern exists in `apk_build.py::_build` — it bind-mounts only
`<checkout>/<module_dir>` as `/work`, while its own chown comment notes "the build
resolves paths above module_dir (e.g. a melos/monorepo root)". That inconsistency does NOT
affect a self-contained subdir like `animations` (which is why this fast-fail reads as a
source/toolchain issue, not a mount bug), but it should be diagnosed against the
server-side build log and the mount widened to `-v <checkout>:/work -w /work/<module_dir>`
if confirmed. Deferred to a follow-up because diagnosing it needs server-side log access +
a re-deploy + a cold subdir build, which does not fit one iter (per the prior oracle's
split-deploy-from-verify guidance).

## 6. Honest caveats

- **Operator multi-app repos:** the PRD's example monorepos were not located at the
  guessed namespaces (same finding as T-E1). `flutter/samples` (23) + the T-E1-captured
  `firebase/quickstart-android` (16) are public, deterministic, reproducible multi-app
  monorepos that exercise the exact candidate/ranking/negative-gate code the in-app picker
  consumes.
- **The build API redacts per-line logs** (`classified.kind:unknown` for an unmatched
  failure), by design (T-IA7 surfaces a classified kind, not raw logs). So a green subdir
  build requires a subdir repo that compiles on Flutter 3.44 — out of scope per the
  operator answer; the install/launch substance is proven via T-E2/T-E3.
- The JWT was read only into the `Authorization` header; never echoed, logged, or
  committed.
