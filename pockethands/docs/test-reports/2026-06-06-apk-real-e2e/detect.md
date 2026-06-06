# APK Detection-Gate — REAL E2E Results (T-E1)

> **What this proves.** The `GET /api/v1/apk/detect` response is exactly what
> gates the in-app **Install** button (PRD §2.2). A correct detect response for a
> repo == the Install button shows (or hides) correctly for that repo. This report
> records LIVE detect calls against the **deployed** server
> `https://oh.jeltechsolutions.com` with the operator's real Bearer JWT — no mocks,
> no synthetic fixtures.

- **Date:** 2026-06-07 (Ralph iter-051)
- **Endpoint:** `GET https://oh.jeltechsolutions.com/api/v1/apk/detect?repo=&gitProvider=&ref=`
- **Auth:** operator's existing JWT (`~/.config/openhandapp/e2e_jwt`, `login: jlewi142`,
  `sub: github:42229769`), read chmod-600, never logged/committed.
- **Harness:** `scripts/apk_e2e/detect_check.sh <repo> [provider] [ref] [--expect=...]`
- **Server image under test:** `pockethands-openhands:e3d9abf-patches-v58` (live).

## How to reproduce

```bash
# one repo:
scripts/apk_e2e/detect_check.sh mvr-assist/mvrassist-flutter gitlab "" --expect=installable
# negative:
scripts/apk_e2e/detect_check.sh psf/requests github "" --expect=not-installable
# multi-app picker:
scripts/apk_e2e/detect_check.sh flutter/samples github "" --expect=multi
```

The `--expect` flag turns the harness into an assertion (exit 0 pass / 1 fail), so
the sweep below is self-checking.

## Results — every repo class the Install button must handle

| # | Repo | Provider | Expect | `installable` | `kind` | `moduleDir` | `packageId` | `candidates` | Result |
|---|------|----------|--------|---------------|--------|-------------|-------------|--------------|--------|
| 1 | `mvr-assist/mvrassist-flutter` | gitlab | installable | **true** | flutter | `` (root) | `com.mvrassist` | 1 | ✅ PASS |
| 2 | `animail/animail-flutter` | gitlab | installable | **true** | flutter | `` (root) | `pet.Animail` | 1 | ✅ PASS |
| 3 | `bigsmsdev1/busminder-lite-joe` | gitlab | installable | **true** | flutter | `` (root) | `com.busminder.lite` | 1 | ✅ PASS |
| 4 | `android/sunflower` | github | installable | **true** | gradle | `` (root) | `com.google.samples.apps.sunflower` | 1 | ✅ PASS |
| 5 | `psf/requests` | github | not-installable | **false** | – | – | – | 0 | ✅ PASS |
| 6 | `octocat/Hello-World` | github | not-installable | **false** | – | – | – | 0 | ✅ PASS |
| 7 | `flutter/samples` | github | multi | **true** | flutter | `animations` (top-ranked) | `dev.flutter.animations` | **23** | ✅ PASS |
| 8 | `firebase/quickstart-android` | github | multi | **true** | gradle | `functions` (top-ranked) | `com.google.samples.quickstart.functions` | **16** | ✅ PASS |

**Sweep summary: 8/8 PASS.** The detection gate is correct for every repo class →
the Install button would show/hide correctly in each case.

### Repo classes covered (PRD §5 testing matrix, row "Detection gate (T-E1)")

- **Flutter, installable → Install button SHOWS.** The three operator-owned real
  Flutter repos (rows 1–3) each return `installable:true`, `kind:flutter`, a real
  `packageId`, and a single ranked candidate. These are the same repos T-E2 builds.
- **Native Android (Gradle), installable → Install button SHOWS.** `android/sunflower`
  (row 4) returns `installable:true`, `kind:gradle`, exercising the
  `gradlew assembleRelease` builder class (the native path T-E3 builds for real).
- **Non-Android → Install button HIDDEN, with a "Why not?" reason.** Two distinct
  negative paths are both proven:
  - **Language cheap-gate (§3.2.1):** `psf/requests` (row 5) →
    `languageGateApplied:true, probed:false`, reason cites *"Repo languages
    (Makefile, Python) include no Android-buildable language."* The deep probe is
    correctly skipped.
  - **File-probe negative (§3.2.2):** `octocat/Hello-World` (row 6) →
    `languageGateApplied:false, probed:true`, reason *"No installable Android app
    module … was found."* The tree was listed and genuinely held no module.
- **Multi-app monorepo → candidate picker.** `flutter/samples` (row 7, **23**
  candidates) and `firebase/quickstart-android` (row 8, **16** candidates) both
  return `candidates[]>1` with distinct, ranked `moduleDir`/`packageId` entries.
  This is the `hasMultipleCandidates` signal that drives the
  `_pickCandidate` SimpleDialog (`ValueKey('apk-candidate-picker')`, title
  "Which app to install?") — proven for both a Flutter monorepo and a native-Gradle
  monorepo. Ranking is sensible (Flutter `signalScore` 100+ outranks bundled
  `add_to_app/*` Gradle subprojects at 95; settings-rooted Gradle apps at ~96–97
  outrank single-module `app/` projects at ~81).

## Fixes applied

**None required.** Every gate decision above is correct, so no change was made to
`apk_detect_flow.py` or `apk_detect_service.dart`. The detection gate ships correctly.

## Honest notes / caveats

- **Operator repos for the positive Flutter class are real (rows 1–3).** For the
  native-Android, non-Android, and multi-app classes the harness uses well-known
  PUBLIC reference repos (rows 4–8). Reason: the operator's own native repos could
  not be located at the namespaces the parent PRD guessed (`MercurySend/…`,
  `OrderItz/Android` all returned `installable:false` — either wrong namespace or a
  404 → empty tree, indistinguishable from "no module" in the detect contract). The
  public repos give a **deterministic, reproducible** live proof of each gate class
  against the deployed server. T-E2 builds the operator's real Flutter repo; T-E3
  builds a real native repo end-to-end.
- **A 404 / nonexistent repo is reported as `installable:false, probed:true`** (an
  empty tree yields no candidates), NOT a hard error — same as the documented
  `jlewi142/*` wrong-namespace behavior in `PROGRESS.md`. So rows 5/6 use repos
  that *genuinely exist* and are *genuinely non-Android*, to prove the gate decides
  on real repo content, not on a missing-repo accident.
- **The JWT is valid until 2026-07-04** (per `PROGRESS.md`). Re-run the sweep before
  then; after expiry the operator re-pastes a fresh token into the JWT file (§2.1).
- The widget-level assertion that the picker renders one row per candidate is
  already covered by `test/features/apk_install/install_app_bar_action_test.dart`
  ("multi-app monorepo offers a picker on Install"); T-E4 ties the real monorepo
  candidate list to that UI.
