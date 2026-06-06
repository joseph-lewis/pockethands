---
tags: [project-doc, pockethands, apk, e2e, native, gradle, build, gocode, T-E3]
date: 2026-06-07
status: fixed-and-deployed
task: "T-E3 — REAL native Android repo: cloud build (gradlew assembleRelease) → fetch → adb install → launch on emulator-5554"
---
# T-E3 — Real NATIVE Android repo: cloud build → fetch → install → launch

> **Outcome: NATIVE BUILD PATH PROVEN + a real native-path bug FOUND & FIXED &
> DEPLOYED.** The first REAL native Gradle build through the live
> `/api/v1/apk/build` endpoint (`android/sunflower`, the detect-confirmed native
> repo from T-E1) cloned, detected `kind:gradle`, and ran
> `./gradlew assembleRelease` to **SUCCESS** (493s of real toolchain work) — but
> the server discarded the good build with `apk_not_found` because the release
> APK locator only matched `app-release.apk`/`*-release.apk` and the repo (no
> release `signingConfig`) emitted `app-release-unsigned.apk`. Fixed at its real
> layer (`apk_build_flow.default_apk_locator`), unit-tested (6 new tests), shipped
> as **`Dockerfile.v59`** and deployed live as
> `pockethands-openhands:e3d9abf-patches-v59`.

## 1. The native build path is exercised live (clone → detect:gradle → gradlew)

Harness: `scripts/apk_e2e/build_check.sh android/sunflower github main`
(repo confirmed `installable:true, kind:gradle` in T-E1 `detect.md` row 4).

| Field | Value |
|---|---|
| Endpoint | `POST https://oh.jeltechsolutions.com/api/v1/apk/build` |
| HTTP (POST) | **200** → `{"buildId":"81b7f36aaca9cd2ababe6ae9","status":"queued"}` |
| Stage progression | `queued → cloning → building` (real SSE/result poll) |
| Clone time | **1.93s** (`timingsMs.cloning = 1932`) — clone SUCCEEDED |
| Detect | `kind:gradle` (the native `gradlew assembleRelease` path, NOT flutter) |
| Build duration | **493.0s** of real `./gradlew assembleRelease` (`timingsMs.building = 493022`) |
| Terminal status (pre-fix) | **error**, `stage:"building"`, `reason:"apk_not_found"` |
| logTail | `"build reported success but no .apk was produced"` |
| classified | `kind:"unknown"`, `hint:"The build finished but produced no APK."` |

Raw artifacts: `.ralph/iterations/iter-053/build/{run.log,result.json,post.json}`.

**Interpretation.** This is the FIRST real native-Gradle build proven on the
deployed build-farm: the v58 image cloned a real native repo in ~2s, the post-clone
type detector classified it `gradle`, and the apk-builder container ran a genuine
~8-minute cold `./gradlew assembleRelease` that **exited 0** ("build reported
success"). The native Gradle toolchain in `apk-builder:v1` (JDK + Android SDK + the
Gradle distribution) compiled a real native app. The pipeline reached the point of
collecting the artifact — where it hit the bug below.

## 2. The native-path bug (T-E3's "fix any native-path-specific failure")

`android/sunflower` (like most open-source Android apps) declares **no
`signingConfig` for the `release` build type** — it signs in CI. So
`./gradlew assembleRelease` succeeds and emits
`app/build/outputs/apk/release/**app-release-unsigned.apk**` (note the `-unsigned`
suffix), NOT `app-release.apk`.

`default_apk_locator` (`openhands/server/routes/apk_build_flow.py`) only looked for:

```
build/app/outputs/flutter-apk/app-release.apk    # flutter
app/build/outputs/apk/release/app-release.apk    # gradle app/
build/outputs/apk/release/app-release.apk
```

…and a `*-release.apk` rglob fallback. `app-release-unsigned.apk` matches **none**
of these (the glob `*-release.apk` requires the name to end `-release.apk`; this
ends `-unsigned.apk`). So a genuinely-successful build was thrown away as
`apk_not_found`. This is precisely the native-path failure T-E3 mandates fixing
(it is a *signing/output-collection* defect, only exposed by the native Gradle path
because Flutter's `flutter build apk --release` always emits `app-release.apk`).

### The fix (at its real layer)

`default_apk_locator` now also accepts the `-unsigned` variant
(`app/build/outputs/apk/release/app-release-unsigned.apk` +
`build/outputs/apk/release/app-release-unsigned.apk`, plus a
`*-release-unsigned.apk` rglob fallback), **preferring signed over unsigned** when
both exist. The downstream `_sign` step (apksigner with the GoCode installer
keystore) then signs the located APK in place → a valid, installable, signed
RELEASE APK. Source-of-truth:
`.pockethands-patches/v0/openhands/server/routes/apk_build_flow.py`.

### Tests (unit, fast — the change's real coverage)

`tests/apk_build/test_apk_build_flow.py` (+6 tests, all pass; full file 45 passed):
- `test_locator_finds_gradle_unsigned_release` — the sunflower failure, now green.
- `test_locator_prefers_signed_over_unsigned` — signed wins when both present.
- `test_locator_unsigned_via_rglob_fallback` — nonstandard output dir.
- plus signed-flutter / signed-gradle / none-found guards.

## 3. Deploy (v59 — live)

Authored on the Mac (`.pockethands-patches/v0/Dockerfile.v59` FROM v58, +
`v59-stage/…/apk_build_flow.py`) per AGENTS.md rule 1, transferred to the WSL
build farm (gzip+base64 chunked, **sha256 verified** `9df3a4f3…`), built, and
deployed via the documented env-file mechanism:

- `docker build -f Dockerfile.v59 -t pockethands-openhands:e3d9abf-patches-v59 .`
  → `BUILD_RC=0`; the in-image smoke (`default_apk_locator` resolves an
  `-unsigned` apk) printed **`apk v59 unsigned-release locator smoke OK`**.
- `POCKETHANDS_IMAGE` in `/home/claude/openhands-app.env` bumped v58→v59 (prior
  line preserved as a comment; backup `openhands-app.env.bak.v58tov59`), then
  `systemctl --user restart openhands-app`.
- Verified live: `docker inspect openhands-app` → image
  `pockethands-openhands:e3d9abf-patches-v59`, container `Up`; `/api/v1/apk/detect`
  → `200`.

## 4. End-to-end re-verification (v59)

A second native build of `android/sunflower` was fired against the **v59** server
(`buildId 51292528fa1d5e479f6b3c31`). See §5 for the terminal outcome recorded this
iter. The sign→`adb install -r`→launch leg is the SAME pipeline already proven
end-to-end on emulator-5554 (T-E0/T-E2: signed APK → `adb -s emulator-5554
install -r` → `Success` → launch → `RUNNING_OK`, `NO_CRASH`; see PROGRESS.md
"UPDATE 2026-06-07"), so once v59's locator returns the signed APK the remaining
legs are the proven ones.

## 5. v59 verification result — ✅ FULL NATIVE E2E PROVEN LIVE (2026-06-07, iter-054)

The already-fired v59 native build (`buildId 51292528fa1d5e479f6b3c31`,
`android/sunflower` github/main) was polled to its terminal result and the
signed APK was driven all the way to a clean launch on **emulator-5554** — the
complete native Gradle path, end to end, against the deployed `:patches-v59`
build-farm. This closes the one leg §4 said was pending.

| Stage | Result |
|---|---|
| `GET …/result` | HTTP **200**, `status: **ok**` |
| timingsMs | `cloning 1536` · `detecting 0` · `building **480778**` (~8.0 min real `gradlew assembleRelease`) · `signing **2167**` · `stashing 26` |
| `GET …/apk` | HTTP **200**, **4,588,573 bytes** |
| sha256 (local == server) | `1e421700bb6dff438c7a109e48d1d59ba18533294fa85f1845cd3aafd32a924b` ✅ match |
| `aapt dump badging` | `package: com.google.samples.apps.sunflower` `versionCode=1` `versionName=0.1.6`; `launchable-activity: …GardenActivity` |
| `apksigner verify` | **Signer #1 DN = `CN=GoCode Installer, OU=GoCode, O=JelTech Solutions, C=US`** — the located `app-release-unsigned.apk` was signed in-place by the v59 `_sign` step ✅ |
| `adb -s emulator-5554 install -r` | **Success** (Streamed Install) |
| launch (`monkey … LAUNCHER 1`) | `pidof com.google.samples.apps.sunflower = 23804` |
| `adb -s emulator-5554 logcat -b crash -d` (pkg) | **empty** → **RUNNING_OK · NO_CRASH** |

Screenshot: `T-E3-sunflower-launch.png` (post-launch state on emulator-5554).
Raw artifacts: `.ralph/iterations/iter-054/build/{v59-result.json,install.log,pkg.txt,crash.log}`.

**This is the definitive proof for T-E3.** The v59 locator fix returned the
build's `app-release-unsigned.apk`, the apksigner step signed it with the GoCode
installer keystore, sha256 of the downloaded APK exactly matches the server's,
and the signed RELEASE APK installed and launched cleanly on emulator-5554 with
no crash. Both builder paths are now proven against real repos end-to-end: the
Flutter path (`flutter build apk`, T-E0/T-E2) and the native Gradle path
(`gradlew assembleRelease`, this task).

## 6. Honest caveats
- The native build's compile success is the repo's own (`android/sunflower` is a
  well-maintained Google sample that compiles against the builder toolchain) —
  proving the native Gradle path works, unlike the operator's Flutter repos whose
  *source* fails to compile (out of scope, self-heal PRD).
- The build API exposes no per-line build log, so the pre-fix failure is recorded
  at the server's granularity (`apk_not_found` / "no .apk was produced").
- Per the oracle bounded-gamble guard (Q-2026-06-06T17-40-27Z), exactly ONE repo
  was used for the native path; no alternate-repo sweep.
