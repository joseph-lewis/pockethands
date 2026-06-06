---
tags: [project-doc, openhandapp, gocode, install-apk, e2e, emulator, real-test, prd]
date: 2026-06-06
status: planned
issue: "GoCode — REAL end-to-end verification of the APK detect→build→install pipeline against the operator's OWN GitHub/GitLab repos on emulator-5554 (a real test, not synthetic fixtures). Detection must SHOW the Install button on installable repos, the cloud must build a signed release APK (or return a fixable error), the returned APK installs + launches on-device, and a multi-app repo offers a candidate picker. Fix anything that breaks."
origin: "Operator: 'I'd prefer it chooses one of my repos so it tests the whole process E2E — check the Install button even shows (proves detection), tap triggers the cloud build (or errors → AI fix), server returns the APK and you install it. That is a real test. Why fake it?' All implementation is DONE (T-IA1..T-IA8 + T-RC1..T-RC6); this PRD is TEST-AND-FIX only."
runner_note: "QUEUE INTO THE REAL QUEUE: pockethands/.ralph/queue.json (NOT the idle repo-root .ralph/). The live loop runs from cwd OpenHandApp/pockethands. Infra is READY (verified 2026-06-06): emulator-5554 + 5556 live; GoCode installed on 5554 (com.jeltechsolutions.pockethands); apk-builder:v1 SDK image built on WSL (8.94GB, RC=0); server v52 build routes mounted (422/401)."
---

# GoCode — Real APK Detect→Build→Install E2E Verification Sub-PRD

> **Author convention.** Written for execution as an Autopilot (Ralph) loop OR a
> human one-task-at-a-time. Each task (T-E1 … T-En) is independently verifiable
> against REAL repos on the REAL emulator + the REAL deployed build-farm — NOT
> mocks, NOT synthetic fixtures. Write long docs in ≤150-line batches. **Commit
> overlay/test edits BEFORE any Ralph op** (AGENTS.md rules 1+5). This PRD is
> **TEST-AND-FIX**: the feature code already ships (T-IA1..T-IA8 + T-RC1..T-RC6).
> Ralph's job is to RUN the real pipeline, capture what breaks, and FIX it.

---

## 0. The pitch (verbatim intent, distilled)

The Build & Install APK feature + the Runtime-Crash Self-Heal feature are both
**fully coded and unit-tested** — but every on-device / authed-build step was
**deferred** by the autonomous loop (it can't tap an OS dialog or mint an OAuth
JWT). The operator is right: **unit tests with fake channels and synthetic crash
demos prove the logic, not the pipeline.** A *real* test is:

1. Point GoCode at the operator's OWN GitHub/GitLab repos (10+ available, a MIX of
   **Flutter AND native Android**).
2. **Detection runs for real** → the **Install button SHOWS** only on genuinely
   installable repos (proves the §3.2 SOLID gate end-to-end), and a repo with
   **multiple app modules offers a "Which app to install?" picker** (proves
   `candidates[]` + the picker UI).
3. **Tapping Install triggers the real cloud build** → the deployed server
   build-farm clones the repo (user's token), builds a **signed RELEASE APK**, and
   streams it back — OR fails with a **classified error** that surfaces in the
   error dialog with **Send to AI** (proves T-IA7).
4. **The returned APK installs on-device** (emulator-5554) and **launches** — and
   if it crashes, the runtime-crash watcher surfaces the crash + Send to AI (proves
   T-RC1..T-RC4 against a REAL build, not a synthetic crash).
5. Prove this for **both a Flutter repo AND a native Android repo** so both the
   `flutter build apk` and the `gradlew assembleRelease` server paths are exercised
   and both show the Install button.

**Install always uses the latest code** (the server clones HEAD of the ref), so
after an AI fix the next build picks it up — the operator explicitly said NOT to
test the post-fix rebuild leg; just prove the error→Send-to-AI handoff fires.

### What Ralph CAN automate vs. the human/operator tail (be honest)
- **Ralph CAN (the bulk of the real test):** call the authed detect + build API
  against real repos, assert the Install-button gate + candidate picker via the
  detect response, drive the real build-farm, fetch + validate the signed APK,
  `adb install -r` it on emulator-5554, launch it, capture logcat, and **FIX** any
  detection / build / install / launch failure it finds.
- **Human/operator tail (MINIMAL — NOT Ralph):** (a) provide the EXISTING JWT once
  (no OAuth — the emulator is already signed in; §2.1), and (b) OPTIONALLY the one
  in-app **tap of the Install button + OS confirm dialog** to prove the real
  FileProvider leg. `adb install` needs no dialog, so (b) is optional gravy — the
  operator offered to "press one button" and that's all it is. Surfaced in §7.

---

## 1. Ground truth (audited 2026-06-06 — infra is READY)

### 1.1 Verified-live prerequisites (all GREEN as of 2026-06-06)
- **Emulators:** `emulator-5554` + `emulator-5556` live (`adb devices`); adb at
  `/opt/homebrew/bin/adb` (v34.0.3). The operator is **signed in on 5554**.
- **GoCode installed on 5554:** `com.jeltechsolutions.pockethands` present
  (`adb shell pm list packages`).
- **apk-builder SDK image:** `apk-builder:v1` built on the WSL host (8.94GB,
  `APK_BUILDER_BUILD_DONE_RC=0`) — the cloud build-farm can build APKs NOW.
- **Server build routes:** v52 deployed; `POST /api/v1/apk/build`→422 (body-validated),
  `…/result|/stream`→401 (auth-gated), `GET /api/v1/apk/detect` mounted — all live on
  `https://oh.jeltechsolutions.com`.
- **Local build tooling:** Flutter 3.44.1; Android SDK at `~/Library/Android/sdk`
  (`aapt`/`build-tools/34.0.0` for APK validation).

### 1.2 The feature code under test (already shipped — do NOT rebuild)
- **Detection:** `lib/features/apk_install/apk_detect_service.dart` (`ApkCandidate`,
  `candidates[]`, `hasMultipleCandidates`) + server `apk_detect_flow.py` (§3.2
  language-gate + recursive multi-module file probe).
- **Install button + picker:** `lib/features/apk_install/install_app_bar_action.dart`
  — Install/Open gate, the `_pickCandidate` **SimpleDialog**
  (`ValueKey('apk-candidate-picker')`, title "Which app to install?") shown only when
  `hasMultipleCandidates`, the live build sheet, the dio-stream download + native
  install, and the runtime-crash watcher arm-before-launch.
- **Build farm:** `.pockethands-patches/v0/openhands/server/routes/apk_build.py` +
  `apk_build_flow.py` (POST /build, SSE /stream, /result, streamed /apk; per-user
  isolation; signed release APK; temp-checkout teardown).
- **Error→AI:** `apk_error_dialog.dart` (`buildApkErrorSeed`, `sendApkErrorToAi`).
- **Runtime crash:** `apk_crash.dart`, `apk_crash_watcher.dart`, `apk_crash_dialog.dart`.

### 1.3 Candidate operator repos (a MIX — operator said "they should all compile")
- **Flutter:** `MVRAssist/mvrassist` (GitLab, app in a SUBDIR — also proves subdir
  detection), `EasyGrocery/easy_grocery`, `OvaLevel/ovalevel`, `RealtorRoll/realtorroll`,
  `animail-flutter-1`.
- **Native Android (Gradle):** `MercurySend/MercurySend-Android-master`, `OrderItz/Android`,
  and the operator's **Hub2One** repo(s).
- **Multi-app monorepo (for the picker test):** any repo with >1 installable module
  — the operator has several; the probe ranks candidates and the UI offers the picker.
- Final repo choice is made at test time from what the signed-in session can reach;
  the REQUIREMENT is: **≥1 Flutter + ≥1 native, both must SHOW the Install button and
  both must build + install**, plus **≥1 multi-app repo to prove the picker**.

---

## 2. How the real test is driven (Ralph automatable vs. operator tail)

### 2.1 The JWT seam (NO OAuth sign-in needed — the operator is already signed in)
The detect + build endpoints are `Authorization: Bearer <JWT>`-gated. **The operator
is already signed in on emulator-5554, so a valid JWT already exists** — there is NO
fresh OAuth mint to do. The test just needs to OBTAIN that existing token.

**Verified 2026-06-06:** the app stores the JWT via `FlutterSecureStorage` with
`AndroidOptions(encryptedSharedPreferences: true)` → it lands in
`/data/data/com.jeltechsolutions.pockethands/shared_prefs/FlutterSecureStorage.xml`
**AES-SIV encrypted** (androidx security-crypto / Tink; keyset in
`FlutterSecureKeyStorage.xml`). The build IS debuggable (`adb ... run-as` works), but
the value is **encrypted at rest — a raw `adb cat` does NOT yield the plaintext JWT.**
So the JWT is obtained by ONE of (in preference order):
- **Network capture (automatable):** the app sends `Authorization: Bearer <jwt>` on
  every authed call. Capture it once from the app's live request — e.g. a logging
  proxy, or a debug log line — and stash it. Cheapest fully-automatable option.
- **One-time operator paste (simplest, operator is present anyway):** the operator
  copies the token (from the app's debug/settings surface, or a captured request)
  into `~/.config/openhandapp/e2e_jwt` (`chmod 600`, gitignored, NEVER echoed). Ralph
  reads it for the whole run. The operator is already on hand for the one in-app tap,
  so this is a near-zero-cost handoff.

The JWT is a SECRET: read from the file/capture, never logged, never committed.

### 2.2 What Ralph drives directly (the real pipeline, no UI taps needed)
Ralph exercises the SAME server + native paths the UI uses, via the authed API +
adb — so a green run is genuine proof, not a mock:
- **Detection** → `GET /api/v1/apk/detect?repo=&gitProvider=&ref=` for each chosen
  repo. Assert `installable:true` + correct `kind`/`moduleDir` for the installable
  ones, `candidates[]>1` for the monorepo, and `installable:false`+`reason` for a
  deliberately non-Android repo. **This is exactly what gates the Install button**,
  so a correct detect response == the button would show correctly.
- **Build** → `POST /api/v1/apk/build` → SSE `/stream` → `/result` → `/apk`. Validate
  the signed APK with `aapt dump badging` (package + versionName/Code), sha256.
- **Install** → `adb -s emulator-5554 install -r <apk>` → launch via `monkey` →
  `adb logcat -b crash -d` to confirm clean launch (or capture the crash the
  runtime-watcher would surface).
- **Error path** → if a build fails, confirm the result carries a CLASSIFIED error
  (`classified.kind`) so the in-app dialog would offer Send to AI (proves T-IA7
  without needing the chat seed itself).

### 2.3 The operator tail (a short human checklist, §7 — NOT Ralph)
With the operator present + signed in on 5554: tap the actual **Install** button in
the app on a chosen repo, confirm the **OS install dialog** appears and the app
installs + opens. This proves the literal UI leg Ralph can't tap. Everything else
above is automated and is the bulk of the real test.

---

## 3. Task breakdown (REAL repos, REAL emulator, REAL build-farm — test & fix)

> **Build order rationale:** prove the JWT seam + detection gate FIRST (cheap, proves
> the Install button logic), then a real Flutter build+install, then a real native
> build+install, then the multi-app picker + negative gate, then the error + runtime
> paths against real builds, then capture results + the operator checklist. FIX any
> failure before checking the box — this PRD is test-and-fix, so a red result is a
> task, not a deferral.

### T-E1 — JWT seam + detection gate against real repos (proves the Install button)
- Establish the real-JWT seam (§2.1): read from the signed-in emulator session or
  the `chmod 600` file; never log/commit it. Write a small repo-agnostic harness
  `scripts/apk_e2e/detect_check.sh` (reads JWT, hits `/api/v1/apk/detect`).
- Run `detect` against: ≥1 Flutter repo, ≥1 native repo, ≥1 multi-app repo, and ≥1
  KNOWN non-Android repo. Assert: installable ones → `installable:true` + right
  `kind`/`moduleDir`; multi-app → `candidates[]>1`; non-Android → `false`+`reason`.
- **Fix** any wrong gate (false Install button, missed installable, wrong moduleDir,
  missing candidate) in `apk_detect_flow.py` / `apk_detect_service.dart`.
- **Verify (real):** the detect responses prove the Install button would show
  correctly for every class of repo; a results table is written to
  `docs/test-reports/2026-06-06-apk-real-e2e/detect.md`.

### T-E2 — Real Flutter repo: cloud build → fetch → install → launch
- Pick a Flutter repo (e.g. `MVRAssist/mvrassist` — also exercises subdir build).
  `POST /build` → stream stages → `/result` ok → fetch `/apk`. Validate with `aapt`
  (package, versionName/Code), sha256.
- `adb -s emulator-5554 install -r` the signed APK; launch via `monkey`; confirm a
  clean launch (`logcat -b crash -d` empty for the package) OR capture the crash.
- **Fix** any failure (build-farm error, unsigned/invalid APK, install reject,
  launch crash that's a GoCode-build artifact not a repo bug) at its real layer.
- **Verify (real):** a signed RELEASE APK from the operator's real Flutter repo is
  installed + launched on emulator-5554; timings (clone/build/transfer/install)
  recorded; screenshot/log saved under the report dir.

### T-E3 — Real NATIVE Android repo: cloud build → fetch → install → launch
- Same as T-E2 but for a native Gradle repo (e.g. `MercurySend` or `Hub2One`),
  exercising the `gradlew assembleRelease` server path (not `flutter build apk`).
- **Fix** any native-path-specific failure (Gradle/JDK/SDK mismatch in the builder
  image, applicationId resolution, signing) at its real layer.
- **Verify (real):** a signed RELEASE APK from the operator's real NATIVE repo is
  installed + launched on emulator-5554. Both T-E2 (Flutter) and T-E3 (native) now
  prove the Install button + build + install for BOTH builder paths.

### T-E4 — Multi-app picker + negative gate (real monorepo)
- Run `detect` against a real repo with >1 installable module → assert `candidates[]`
  lists each real app module (correct `moduleDir`/`kind`/`packageId`), ranked. Build
  ONE chosen candidate end-to-end (install + launch) to prove the picked module path
  actually builds. Assert a NON-app subdir is NOT offered as a candidate.
- Confirm (widget-level, fast) that `_pickCandidate`'s SimpleDialog renders one row
  per candidate with the module label — the UI the operator taps.
- **Fix** any mis-ranking, missing/extra candidate, or wrong moduleDir.
- **Verify (real):** the picker would correctly offer N apps for a real monorepo,
  and the chosen module builds + installs; results in the report dir.

### T-E5 — Error→Send-to-AI + runtime-crash against REAL builds
- **Build error path:** point `/build` at a repo/ref that genuinely fails to build
  (or a known-broken branch) → assert `/result` returns `status:error` with a
  `classified.kind` that `isApkErrorAiFixable` accepts → the in-app dialog would
  offer Send to AI. (Do NOT need the chat itself — the operator said skip the
  post-fix rebuild leg; just prove the classified-error → dialog gate fires.)
- **Runtime crash path:** if any REAL installed build crashes on launch, confirm
  `parseFatalBlock` against the real `adb logcat -b crash` output matches the native
  `getLastCrash` shape (exception class + pid) — proving the crash watcher fires on a
  real crash, not just a synthetic fixture. If no real repo crashes (good!), build a
  one-line crash variant of a real repo ONLY as a fallback to exercise the path.
- **Fix** any classifier miss (real error not classified → no Send-to-AI) or parser
  drift vs. real logcat.
- **Verify (real):** a real failing build yields a Send-to-AI-eligible classified
  error; a real (or minimally-induced) launch crash is captured by the watcher.

### T-E6 — Results report + operator checklist + catalog/docs
- Write `docs/test-reports/2026-06-06-apk-real-e2e/REPORT.md` ledgering every real
  run (repo, kind, detect result, build time, APK package/version, install result,
  launch result, any fix applied) + screenshots/logs. Update GOCODE_FEATURE_CATALOG
  to flip the APK rows from "deploy-asterisk / deferred E2E" to **"✅ real E2E
  verified"** with the report link. Write the **operator tail checklist** (§7) for
  the in-app Install-button + OS-dialog leg + the OAuth JWT mint.
- **Verify:** report + catalog updated; the only remaining IOUs are the explicitly
  human-only legs (OS dialog tap, OAuth), clearly listed for the operator.

---

## 4. Per-user isolation & security (non-negotiable — AGENTS.md rule 3+4)
- The real JWT is a SECRET: read from the signed-in session or a `chmod 600` file,
  NEVER logged, NEVER committed, NEVER echoed (rule 2). The harness redacts it.
- Every detect/build call uses the operator's OWN JWT (`sub: github:<id>`); repos are
  cloned with the operator's own token. No cross-user paths are exercised.
- `OPENHANDS_ALLOWED_GITHUB_LOGINS` is NOT widened for this test.
- adb operations target `emulator-5554` explicitly (`-s emulator-5554`) so the test
  never touches a wrong device.

## 5. Testing matrix (REAL — the whole point of this PRD)

| Layer | Real assertion |
|---|---|
| Detection gate (T-E1) | Install button SHOWS for real Flutter + native repos (`installable:true`); HIDDEN for a real non-Android repo (`false`+reason); multi-app → `candidates[]>1` |
| Flutter build+install (T-E2) | real `MVRAssist/mvrassist`-class repo → signed release APK → `adb install -r` → launches clean on emulator-5554 |
| Native build+install (T-E3) | real native repo (MercurySend/Hub2One) → `gradlew assembleRelease` path → APK → install → launch |
| Multi-app picker (T-E4) | real monorepo → picker lists N real app modules; chosen module builds + installs; non-app subdir excluded |
| Error→AI (T-E5) | real failing build → `classified.kind` → Send-to-AI-eligible dialog |
| Runtime crash (T-E5) | real (or minimally-induced) launch crash captured by the watcher vs. real `adb logcat -b crash` |
| Operator tail (T-E6) | in-app Install tap + OS dialog (human, §7) |

**Use `emulator-5554` (operator signed in).** Record build+install timings for each
repo type. Every row above is a REAL repo + REAL build-farm + REAL emulator — no
mocks, no synthetic-only fixtures (synthetic crash allowed ONLY as a T-E5 fallback).

## 6. Honest caveats
- **No OAuth needed** — the operator is already signed in on emulator-5554; the test
  reuses the existing JWT (§2.1). The only "OAuth" the parent docs mentioned is gone.
- **`adb install -r` installs with NO OS confirm dialog** — it is the standard
  automated test-harness path and needs zero taps. The OS confirm dialog ONLY appears
  for the real in-app FileProvider + REQUEST_INSTALL_PACKAGES flow (a real user on a
  real phone). So Ralph fully automates install + launch; the in-app button tap is
  OPTIONAL operator gravy (§7), not a blocker.
- **Both install paths are legitimate:** `adb install` proves the built APK is
  installable + launchable (the substance); the FileProvider path is what a real user
  taps (proven once by the operator if desired, §7).
- **First build of a repo is slow** (cold Gradle/pub cache) — stream + time it; don't
  treat a slow first build as a hang.
- **Install always uses latest code** — the server clones HEAD of the ref, so a
  post-fix rebuild naturally picks up the fix. The operator said NOT to test the
  post-fix rebuild leg; T-E5 only proves the error→Send-to-AI handoff fires.

## 7. Operator tail (MINIMAL — emulator already signed in; adb install needs no dialog)
**Almost nothing is human-only now.** No OAuth (already signed in). `adb install -r`
needs NO OS dialog, so the entire detect→build→install→launch chain is automatable.
The only genuinely-human bits:
1. **JWT (one-time, ~30s):** provide the existing token once (network-capture or
   paste into `~/.config/openhandapp/e2e_jwt`, `chmod 600`). No sign-in.
2. **OPTIONAL — prove the literal in-app button leg (the operator's "I'll press one
   button" offer):** in GoCode on 5554, open a project verified installable in T-E1,
   confirm the **Install** button shows, tap it, confirm the **live build sheet**
   streams and the **OS install dialog** appears → accept. This is the ONE thing adb
   can't simulate (the real FileProvider on-device path). It is OPTIONAL gravy — the
   automated `adb install` chain already proves the APK is installable + launchable;
   this just proves the in-app FileProvider intent fires. The operator can do this
   one tap whenever convenient, then Ralph proceeds.
3. **Multi-app:** open a monorepo project → confirm the **"Which app to install?"**
   picker appears with the real modules → pick one → it builds + installs.
4. **Open→crash (if any):** tap **Open**; if it crashes, confirm the crash dialog +
   "Send to AI" appear.

## 8. Non-goals
- **No post-fix rebuild verification** (operator explicitly excluded it; Install uses
  latest code so it's covered by design).
- **No iOS.** **No widening of allowed logins.** **No fresh OAuth sign-in** (reuse the
  existing signed-in session). **No bypass of the OS install dialog** in the in-app
  path (only `adb install`, the legitimate test harness, skips it).
- **No synthetic-only testing** — synthetic crash allowed ONLY as a T-E5 fallback if
  no real repo crashes.

> **Net:** this PRD turns the APK feature's biggest IOU — "does the whole thing
> actually work against real repos?" — into a REAL, recorded E2E: detection shows the
> Install button on the operator's own Flutter AND native repos, a multi-app repo
> offers the picker, the deployed build-farm produces signed release APKs that
> `adb install` + launch on emulator-5554, and the error + runtime-crash paths fire
> against real builds. Ralph runs it and FIXES what breaks; only the OS-dialog tap +
> OAuth mint remain as a short operator checklist.
