---
tags: [project-doc, openhandapp, gocode, install-apk, server-build, android, replit-style, prd]
date: 2026-06-05
status: planned
issue: "GoCode — Replit-style 'Install' button: server builds the repo's Android APK (release), ships it to the phone, installs on-device. Android-only for v1 (iOS later)."
origin: "Operator request: detect installable Android apps on the projects/home page, show an Install button, server builds the APK release as a middle-man, sends it back, installs via adb/native. Test on the running emulator, time the whole install. Errors → in-app dialog with 'Send to AI' to fix."
runner_note: "QUEUE INTO THE REAL QUEUE: pockethands/.ralph/queue.json (NOT the idle repo-root .ralph/). The live loop runs from cwd OpenHandApp/pockethands."
---

# GoCode — Build & Install APK (Replit-style on-device install) Sub-PRD

> **Author convention.** Written for execution as an Autopilot (Ralph) loop OR a
> human one-task-at-a-time. Each task (T-IA1 … T-IAn) is independently shippable,
> has a concrete verification step (smoke first, then full emulator test via adb),
> and is ordered so the app/server is never left broken. Write long docs in ≤150-
> line batches. **Commit overlay edits BEFORE any Ralph op** (AGENTS.md rules 1+5).

---

## 0. The pitch (verbatim intent, distilled)

Like Replit "Run", GoCode should let a user **install a project's Android app
straight from its GitHub/GitLab repo, on the spot, from the phone.** On the
projects/home page, when GoCode detects a repo is an installable Android app
(Flutter, native Java/Kotlin Android, or an RN/other project that produces an
Android APK), it shows an **Install** button on that project. Tapping it:

1. The **self-hosted server acts as a middle-man build farm**: clones the repo,
   **builds a RELEASE APK**, streams it back to the phone, then **deletes the temp
   checkout** to reclaim disk.
2. The phone **installs the returned APK on-device** (release mode only).
3. If the app is **already installed**, the button becomes **Open** (launch it)
   instead of Install. Detection of installed-vs-not is dynamic.
4. If the build **fails because of a real repo/setup issue**, the app shows the
   error in a **dialog with a "Send to AI" button** → the GoCode agent reads the
   error + surrounding code/area, fixes it if it can, then tells the user to press
   Install again.

Android-only for v1. **iOS is explicitly deferred** (codesigning/provisioning make
on-device iOS install a separate, much harder PRD).

### Is this actually possible? (yes — with one honest caveat)
- **Server build → APK → phone:** fully possible. The server clones + runs
  `flutter build apk --release` (or Gradle `assembleRelease`) in a container that
  carries the Android SDK, and returns the `.apk` over an authenticated HTTPS
  endpoint. This is standard CI; nothing exotic.
- **On-device install from the GoCode app:** possible on Android via the
  **`REQUEST_INSTALL_PACKAGES` permission + a `FileProvider` + the package-installer
  intent** (or `PackageInstaller` API 26+). The user taps through a one-time OS
  "allow this source to install apps" grant, then a per-install system confirm.
  GoCode cannot *silently* install (only the Play Store / a device-owner MDM can) —
  **the user always sees Android's install confirmation.** That's expected and fine;
  it's exactly how every "install an APK" app works. **This caveat is a UX line in
  the PRD, not a blocker.**
- **Signing:** a release APK must be signed to install. For v1 we sign with a
  **per-build debug-keystore-equivalent release key generated/held by the server**
  (a stable GoCode "installer" keystore) so the APK is installable. We do NOT use
  the project's real upload/play keystore (we don't have it and shouldn't). The
  installed app is therefore a **GoCode-signed dev/sideload build**, clearly framed
  as such — NOT a Play-Store-identical artifact. (Honest framing in §7.)

---

## 1. Ground truth (audited 2026-06-05 via three exploration passes)

### 1.1 The phone app (`pockethands/lib`, `pockethands/android`)
- **Project rows are plain `ListTile`s in two places** — `_ProjectRow`
  (`lib/features/home/home_body.dart:1431`) and `_ProjectsList`
  (`lib/features/projects/project_list_screen.dart:256`). Both `pushNamed(
  ProjectDetailScreen)`. The cleanest place for an **Install/Open action** is the
  `ProjectDetailScreen` app-bar actions (`lib/features/projects/project_detail_screen.dart:86`),
  with an optional per-row affordance later.
- **`Repository` model is minimal** (`lib/features/projects/repository.dart:17`):
  `fullName`, `gitProvider`, `isPrivate`, `description`, plus the **verbatim server
  JSON in `raw`** (so `repo.raw['language']` / `['default_branch']` are readable IF
  the server sends them). No file-listing — so **language alone is not enough** to
  decide "installable"; we need a server-side repo probe (§3.2).
- **Download half is nearly free** — model on `ModelManagerService`
  (`lib/features/local_models/model_manager_service.dart`): dio streamed download +
  `path_provider` + sha256 verify + `.part`→final rename + resume. Authenticated
  via `authenticatedDioProvider` (`lib/core/api/api_client.dart:132`).
- **Install half is 100% net-new native Kotlin.** `MainActivity.kt` is a bare
  `FlutterActivity` with **no MethodChannel**. `AndroidManifest.xml` has **no**
  `REQUEST_INSTALL_PACKAGES` and **no** `FileProvider`. We must add: a MethodChannel,
  the permission, a `<provider>` FileProvider, and the install-intent code.
- **Per-project local state pattern** — the `repoKey`-keyed `OfflineToggleTile` /
  `offlineProjectRowProvider` (`lib/features/local_models/`) is the analog for
  tracking per-repo install state (installed version, apk path) on-device.

### 1.2 The server (`.pockethands-patches/v0/openhands/...`)
- **Overlay endpoints** follow `git_ops.py` (`routes/git_ops.py:70`): per-user,
  JWT-gated (`_require_user_id` `:130` → `github:<id>`), work-dir resolver seam
  (`configure_*` bound at app start), logic split into a sibling pure module
  (`git_ops_flow.py`). Routers included in `app_server/app.py` (`:411`). **Copy this
  shape** → `routes/apk_build.py` + `apk_build_flow.py`.
- **Long-running async pattern = the Ralph supervisor**
  (`server/services/ralph_supervisor.py`): detached `asyncio.create_subprocess_exec`,
  SSE streaming over a Unix socket, SIGTERM-on-disconnect, job-status state machine.
  An APK build (minutes) **must** use this pattern — return a `buildId` immediately,
  stream progress, finalize. Never block the request thread.
- **⚠️ BIGGEST GAP: there is NO Android/Flutter SDK on the server.** Every
  `flutter`/`gradle`/`apk` hit in overlays is client app code, comments, or test
  fixtures. We must **build & deploy a new SDK-bearing build image** (multi-GB:
  Android SDK + cmdline-tools + Flutter + JDK). The only existing SDK build image is
  Dart (`mcp-catalog/builds/marionette/Dockerfile`). Decision in §3.1.
- **Deploy flow** (runbook §2.5, `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md:152`):
  author `Dockerfile.v<N>` FROM current tag, COPY into live tree + mirror, build on
  WSL, mandatory in-container import smoke, flip `POCKETHANDS_IMAGE=`, restart
  systemd, verify. Latest is `v41`.
- **Per-user isolation is non-negotiable** (AGENTS.md rule 3): build jobs, temp
  checkouts, and returned APKs are scoped to `github:<id>`; bodies use
  `extra="forbid"` so a client can't smuggle a `user_id`.

### 1.3 Environment for testing
- **Two emulators running**: `emulator-5554`, `emulator-5556` (`sdk_gphone64_arm64`).
  adb at `/opt/homebrew/bin/adb` (`v34.0.3`). **No physical device** — emulator only.
- **Local tooling present** for the Mac-side smoke loop: Flutter `3.44.1`, Android
  SDK at `~/Library/Android/sdk`.
- **Compatible test repos** (the user has many): Flutter — `MVRAssist/mvrassist`,
  `EasyGrocery/easy_grocery`, `OvaLevel/ovalevel`, `animail-flutter-1`,
  `RealtorRoll/realtorroll`; native Android — `MercurySend/MercurySend-Android-master`,
  `OrderItz/Android`. Several are GitLab-hosted (per the GitLab linking feature).

---

## 2. End-to-end flow (the happy path)

```
[Phone] tap "Install" on a detected Android project
   │  POST /api/v1/apk/build  { repo, gitProvider, ref }   (JWT = github:<id>)
   ▼
[Server] create buildId, return immediately → phone opens SSE /apk/build/:id/stream
   │  1. clone repo (user's token) into per-user temp dir   /tmp/apk/<user>/<buildId>/
   │  2. detect type (flutter | gradle) — reuse §3.2 probe
   │  3. ensure GoCode installer release keystore exists (server-held)
   │  4. build RELEASE apk in the SDK build container:
   │         flutter build apk --release         (flutter)
   │       or ./gradlew assembleRelease            (native)
   │  5. locate the .apk, sign if unsigned, compute sha256 + size
   │  6. stash apk at  /var/apk-out/<user>/<buildId>.apk  (TTL-reaped)
   │  7. DELETE the temp checkout (always, even on failure)
   ▼
[Server] SSE emits stage events → finally { status: ok, apkUrl, sha256, size,
                                            packageId, versionName, versionCode }
   │  on failure → { status: error, stage, logTail, classified:{kind, hint} }
   ▼
[Phone] GET apkUrl (authed, streamed, sha256-verified)  → writes <buildId>.apk to app dir
   │  MethodChannel → native install intent (FileProvider + REQUEST_INSTALL_PACKAGES)
   │  OS shows "install?" confirm → user accepts → installed
   ▼
[Phone] record installed {packageId, versionCode, apkPath}; button flips to "Open"
```

Timing is recorded end-to-end (§7 acceptance requires it): clone, build, transfer,
install — surfaced in the live build sheet and logged.

---

## 3. Architecture & key decisions

### 3.1 The build environment — a dedicated SDK build container (the big lift)

**Decision: a new server-side "apk-builder" Docker image**, launched as a one-shot
container per build (reusing the `docker_sandbox_service.containers.run` mechanism),
NOT an mcp-catalog entry (the catalog validator forbids the privileges/resources a
release build wants, and is meant for long-running MCP servers).

- Image contents: JDK 17, Android SDK cmdline-tools + platform + build-tools,
  Flutter stable (pinned), Gradle (via wrapper). Pinned tags (no `:latest`).
- Built once, versioned (`apk-builder:vN`), cached on the host. Multi-GB — document
  the disk cost in the runbook; the host has the room (df_h checked at deploy).
- The container runs **non-root**, with the temp checkout bind-mounted read-write
  and **no host network beyond the clone step** (clone happens in the orchestrator,
  then the build runs offline against the vendored Gradle/pub cache where possible).
- Resource caps (memory/CPU/time) per build so one user can't starve the host.
- **Honest note:** first-ever build of a project is slow (Gradle/pub cold cache,
  dependency downloads). We warm a shared, read-only pub/gradle cache volume to cut
  this. Even so, first build can be several minutes — the UX must stream progress
  and never look hung (the operator explicitly asked to time it).

### 3.2 Detection algorithm — "is this an installable Android app?" (must be SOLID)

The operator's hard requirement: the Install button shows **only** for repos that
genuinely produce an Android APK, across Flutter / native Android / (some) RN/other.
Repo `language` alone is unreliable, so detection is a **server-side lightweight
repo probe** (a shallow tree/file check via the git provider API — no full clone):

A repo is **Android-installable** if ANY of:
1. **Flutter app** — `pubspec.yaml` present AND an `android/` directory exists AND
   (`pubspec.yaml` contains `flutter:` sdk dep). → builder = `flutter build apk`.
2. **Native Android** — a Gradle project at root or a subdir with `settings.gradle`
   /`settings.gradle.kts` AND an application module (`com.android.application`
   plugin in a `build.gradle*`, or an `app/` module). → builder = `gradlew
   assembleRelease`.
3. **React Native / Expo (bare)** — `package.json` with `react-native` dep AND an
   `android/` dir with a Gradle project. → builder = `gradlew assembleRelease`
   after `npm/yarn install` + RN bundle. (Expo *managed* without an `android/` dir
   is NOT supported in v1 — flagged "not installable" with a reason.)
4. **Capacitor / Cordova** — `capacitor.config.*` or `cordova` + an `android/`
   platform dir. → Gradle. (Detected but lower-priority; ship behind a flag if time.)

Detection returns `{installable: bool, kind, moduleDir, candidates[], reason}`.
When false, the button is hidden and a one-tap "Why not?" shows the `reason` (e.g.
"Expo managed project — no android/ folder to build"). **Detection is cached per
(repo, ref)**
so the projects list isn't probing on every render. The button NEVER shows for a
non-buildable repo — that's the SOLID requirement; err toward hiding.

> **Subdirectory/monorepo handling:** the probe records the **module dir** (e.g.
> the app lives in `apps/mobile/`), and the build runs there. The test repos
> include nested apps (`MVRAssist/mvrassist`), so this is required, not optional.

#### 3.2.1 Use GitHub/GitLab language data as a HINT (operator's ask)

Both providers expose what a repo is made of — use it as a **fast pre-filter +
tie-breaker**, never as the sole decider (file presence is authoritative):

- **GitHub:** `GET /repos/{owner}/{repo}/languages` → byte-count map
  (`{"Kotlin":12345,"Dart":9999,...}`); plus `repo.language` (top language) which
  the search endpoint already returns in `Repository.raw['language']`.
- **GitLab:** `GET /projects/:id/languages` → percentage map
  (`{"Kotlin":54.0,"Java":30.0,...}`).

How it's used (the algorithm stays file-truth-first):
1. **Cheap gate:** if the language map contains **none** of `Dart`, `Kotlin`,
   `Java`, `Groovy` (Gradle), `JavaScript`/`TypeScript` (RN/Capacitor), skip the
   deeper probe — almost certainly not an Android app. (Saves tree API calls on the
   projects list.)
2. **Prioritisation:** when the map DOES contain Android-ish languages, run the file
   probe (§3.2.2). The language map also **ranks candidate modules** in a monorepo
   (a Kotlin-heavy subdir is the likely app).
3. **Never sufficient alone:** a repo can be 90% Dart and still be a pure Dart
   package with no `android/` (not installable), or 100% Kotlin and be a backend.
   So the **file probe is what flips `installable:true`** — language data only
   decides whether to bother probing and which module to favour. This keeps the
   gate SOLID (no false Install buttons) while cutting probe cost.

#### 3.2.2 Deep, multi-module scan (subdir installs MUST work)

The probe is a **recursive shallow tree walk** (provider tree API, depth-capped,
no full clone), not a root-only check — because the app may live anywhere:

- Walk the repo tree; for every directory, test the four §3.2 signatures
  (Flutter / Gradle-app / RN / Capacitor). Collect **all** matches into
  `candidates[]`, each `{kind, moduleDir, packageId?, signalScore}`.
- `signalScore` blends: signature strength (e.g. a `build.gradle` with the
  `com.android.application` plugin > a bare `settings.gradle`) + the §3.2.1
  language weight for that subtree.
- **Pick the best candidate** as `moduleDir`; if there are several genuine app
  modules (a real monorepo with >1 installable app), return them all in
  `candidates[]` and let the UI offer a **picker** ("which app to install?").
- **Gradle DSL coverage:** match BOTH Groovy (`build.gradle`, `settings.gradle`)
  AND Kotlin DSL (`build.gradle.kts`, `settings.gradle.kts`) — so **Java AND Kotlin**
  native projects are covered (the PocketHands app itself uses `.kts`).
- **Flutter-in-subdir:** a `pubspec.yaml` with `flutter:` + a sibling `android/`
  at the same level counts, wherever it sits in the tree.
- Depth/size caps + the §3.2.1 cheap gate keep this affordable even for big repos.

> **Net:** the button shows for an installable Android app **even when it's nested
> in a subdirectory**, across Flutter, native Java, native Kotlin, React Native, and
> Capacitor/Cordova — using provider language data to prioritise and the file
> signatures to decide. That is the SOLID, multi-language, subdir-aware gate the
> operator asked for.

### 3.3 Multi-user, concurrency, cleanup (how it scales)

Per the operator's "rinse and repeat for as many users" question:

- **Per-user isolation:** every build's temp checkout lives at
  `/tmp/apk/<github:id>/<buildId>/` and the output APK at `/var/apk-out/<github:id>/`.
  A user can only fetch their own `apkUrl` (JWT-scoped; path derived from `sub`,
  never from the request body).
- **A bounded build queue/worker pool** on the server (mirroring the bridge's
  `pmap` governor idea): N concurrent builds max (configurable, default small, e.g.
  2–3), the rest queued; each user capped to 1 in-flight build to prevent abuse.
- **Always-clean teardown:** the temp checkout is deleted in a `finally` (success
  OR failure). Output APKs are TTL-reaped (e.g. 24h) by a periodic sweep (model on
  the idle-sandbox reaper). Disk pressure → reap oldest first; `df_h` guard refuses
  new builds under a low-space threshold with a clean error.
- **Caching:** a shared read-only pub/gradle cache speeds repeat builds; per-user
  build artifacts are never shared.

### 3.4 On-device install (net-new native Kotlin)

The install half is entirely new. Required pieces:

- **`AndroidManifest.xml`:** add `<uses-permission
  android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>` and a
  `<provider>` `androidx.core.content.FileProvider` (authority
  `com.jeltechsolutions.pockethands.fileprovider`) + `file_paths.xml` exposing the
  app-private apk dir.
- **`MainActivity.kt` MethodChannel** (`gocode/apk_install`): methods
  - `canInstall()` → whether `REQUEST_INSTALL_PACKAGES` is granted (API 26+:
    `packageManager.canRequestPackageInstalls()`).
  - `requestInstallPermission()` → launches
    `ACTION_MANAGE_UNKNOWN_APP_SOURCES` settings for this package.
  - `installApk(path)` → builds a `FileProvider` content URI and fires the
    install intent (`ACTION_VIEW` + `application/vnd.android.package-archive` with
    `FLAG_GRANT_READ_URI_PERMISSION`, or the API 26+ `PackageInstaller` session for
    a cleaner result callback). Returns the OS result.
  - `isInstalled(packageId)` / `getInstalledVersion(packageId)` →
    `packageManager.getPackageInfo` (for the Install↔Open decision, §3.5).
  - `openApp(packageId)` → `packageManager.getLaunchIntentForPackage`.
- **Flutter side:** a thin `ApkInstaller` service wrapping the channel + a
  `dio`-streamed download (reuse `ModelManagerService` patterns) that verifies
  sha256 before handing the path to `installApk`.
- **First-run UX:** if `canInstall()` is false, show a sheet explaining "Android
  needs your OK to let GoCode install apps" → `requestInstallPermission()` → return.
  The OS then shows its own per-install confirmation every time (unavoidable, and
  correct — surface it as "Android will ask you to confirm").
- **Emulator test path (Mac dev loop):** for automated verification we ALSO support
  `adb install -r <apk>` against `emulator-5554` so the loop can prove the built
  APK installs without a human tapping the OS dialog (the native FileProvider path
  is the real on-device path; adb is the test harness). Both must be exercised.

### 3.5 Install vs Open detection (dynamic button state)

The button is computed per project, reactively:
- Resolve the repo's **applicationId/packageId** (from the build result, or a
  pre-build probe of `android/app/build.gradle*` `applicationId` /
  `AndroidManifest` package). Cache it per repo.
- `isInstalled(packageId)` via the channel → if installed, show **Open**
  (+ optionally "Update" if the repo's `versionCode` > installed). If not, show
  **Install**.
- Re-check on screen focus and after an install completes (so the button flips
  Install→Open without a manual refresh). Uninstalling on-device flips it back.

### 3.6 Error → "Send to AI" → fix → re-install (the self-heal loop)

When a build fails for a **real repo/setup issue** (not a transient infra hiccup —
those auto-retry), the phone shows a **dialog** with the failure summary + a
**"Send to AI"** button:

1. The server classifies the failure (`classified.kind`): e.g.
   `missing_keystore_config`, `gradle_version_mismatch`, `min_sdk`, `missing_dep`,
   `flutter_version`, `compile_error`, `manifest_error`, `unknown`. It attaches a
   **log tail** + the offending file/area when extractable (e.g. the Gradle error
   line + file:line).
2. "Send to AI" opens (or creates) a GoCode chat **seeded** with: the repo, the
   ref, the classified error, the log tail, and the file/area context. The agent
   reads the surrounding code, fixes the issue if it's within its capability
   (e.g. bump a Gradle plugin, add a missing `android/app/build.gradle` config,
   fix a compile error), commits/pushes per the user's git settings.
3. The agent then **tells the user to press Install again** (and, if proactive
   workflows are on, may itself re-trigger a build). If the fix is beyond its
   capability (e.g. needs the project's real signing secrets), it says so clearly.
4. This reuses the existing "seed a chat with context" plumbing (the IDE-chat
   continue-in-GoCode pattern) — no new chat engine.

> **Boundary:** "Send to AI" is for **repo/setup** errors the agent can plausibly
> fix. Infra errors (server out of disk, SDK image missing) are NOT sent to the
> user's AI — they surface as "GoCode build service error, try again later" and are
> an operator concern, not a user-repo concern.

---

## 4. Task breakdown (smoke first, then full emulator test — each verifiable)

> **Build order rationale:** stand up the server build path and prove it produces a
> signed installable APK (smoke via curl + adb) BEFORE building any Flutter UI, so
> the hard infra risk is retired first. Then the native install, then the UI, then
> detection polish, then error→AI.

### T-IA1 — apk-builder Docker image (the SDK build environment)
- Author a pinned image (JDK17 + Android SDK + Flutter stable + Gradle) under a new
  `builds/apk-builder/Dockerfile`. Non-root, pinned tags, accept-licenses baked.
- **Verify (smoke):** `docker run` it on the WSL host; inside, `flutter --version`
  and `sdkmanager --list` succeed; build a trivial `flutter create` app to APK.
  Record the image size + first-build time.

### T-IA2 — Server build endpoint + async job (copy git_ops + ralph_supervisor)
- `routes/apk_build.py` + `apk_build_flow.py`: `POST /api/v1/apk/build` (JWT-scoped,
  `extra="forbid"`), returns `{buildId}`; SSE `GET /api/v1/apk/build/:id/stream`;
  `GET /api/v1/apk/build/:id/result`; authed `GET /api/v1/apk/build/:id/apk` (the
  binary, streamed, sha256 in headers). Detached subprocess launches the builder
  container; temp checkout deleted in `finally`; output APK TTL-stashed per user.
- Server-held GoCode installer release keystore: generate once, reuse; sign the APK.
- **Verify (smoke):** `curl` the endpoint against a known Flutter test repo
  (`mvrassist`); SSE streams stages; result returns a signed `.apk`; `aapt dump
  badging` shows a valid package; temp dir is gone afterward.

### T-IA3 — Deploy the image + overlay to WSL (runbook §2.5)
- New `Dockerfile.v<N>` FROM current tag, COPY the new overlay files (live tree +
  mirror), in-container import smoke, flip `POCKETHANDS_IMAGE`, restart, verify the
  new routes respond. Document the apk-builder image build + disk cost in the runbook.
- **Verify:** `/api/v1/apk/build` reachable on `https://oh.jeltechsolutions.com`
  with a real JWT; a build of a GitLab Flutter repo completes server-side.

### T-IA4 — Detection probe + endpoint (SOLID gating)
- `GET /api/v1/apk/detect?repo=&gitProvider=&ref=` → `{installable, kind, moduleDir,
  candidates[], packageId?, reason}` using the §3.2 algorithm: the §3.2.1
  GitHub/GitLab **language-data cheap gate + prioritisation**, then the §3.2.2
  **recursive multi-module file probe** (provider tree API, depth-capped, no full
  clone), covering Flutter, native **Java AND Kotlin** (Groovy + `.kts` Gradle DSL),
  React Native, and Capacitor/Cordova. Cache per (repo, ref).
- **Verify:** returns `installable:true` (with correct `kind` + `moduleDir`) for a
  Flutter repo, a native Kotlin repo, a native Java repo, an RN repo, AND a repo
  where the app is in a **subdirectory** (`MVRAssist/mvrassist`); returns multiple
  `candidates[]` for a multi-app monorepo; returns `false` (with reason) for a
  non-Android repo, a pure Dart package (no `android/`), and an Expo-managed repo.
  Confirm the language-data gate skips the deep probe for an obviously non-Android
  repo (cost check).

### T-IA5 — Native install layer (Kotlin MethodChannel + manifest)
- Add `REQUEST_INSTALL_PACKAGES`, the FileProvider `<provider>` + `file_paths.xml`,
  and the `gocode/apk_install` MethodChannel (`canInstall`,
  `requestInstallPermission`, `installApk`, `isInstalled`, `getInstalledVersion`,
  `openApp`) in `MainActivity.kt`.
- **Verify (full, emulator):** push a known signed APK to the device, call
  `installApk` → app installs; `isInstalled` true; `openApp` launches it. Also
  prove the `adb install -r` test path on `emulator-5554`.

### T-IA6 — Flutter Install/Open button + live build sheet + download
- Conditional **Install/Open** action on `ProjectDetailScreen` (app-bar action;
  later per-row). Visible only when detection says installable. If detection
  returned multiple `candidates[]` (multi-app monorepo), first show a small
  **"which app?" picker**; otherwise go straight to build. Tapping Install
  opens a **live build sheet** (SSE progress: clone → build → transfer → install,
  with a timer). On success, dio-stream the APK (sha256-verify) → channel install.
  Install↔Open state per §3.5.
- **Verify (full, emulator):** end-to-end from the app against a real repo; the
  built release app installs on `emulator-5554`; button flips to Open; **the total
  install time is displayed and logged** (operator's explicit ask).

### T-IA7 — Error dialog + "Send to AI" self-heal
- On build failure (classified repo/setup error), show the error dialog with **Send
  to AI**. Wire it to seed a GoCode chat with repo + classified error + log tail +
  file/area context; the agent fixes if capable and tells the user to re-Install.
- **Verify:** force a known-fixable failure (e.g. a repo with a stale Gradle plugin),
  tap Send to AI, confirm the agent receives the context and proposes/makes a fix.

### T-IA8 — Concurrency caps, cleanup sweep, disk guard, docs
- Bounded build worker pool (N concurrent, 1/user in-flight), TTL reaper for output
  APKs, `df_h` low-space guard, and the GOCODE_FEATURE_CATALOG + a `docs/` summary.
- **Verify:** two concurrent build requests queue correctly; old APKs get reaped;
  a simulated low-disk state refuses new builds cleanly.

---

## 5. Per-user isolation & security (non-negotiable — AGENTS.md rule 3)

- Build jobs, temp checkouts, and output APKs are namespaced by `github:<id>` from
  the JWT `sub` — **never** from the request body (`extra="forbid"`).
- A user can only stream/fetch their own `buildId`'s APK; `buildId`→user binding is
  server-side. No cross-user listing of builds.
- The repo is cloned with the **user's own** git token (the same token GoCode
  already holds for that user) — user A cannot build user B's private repo.
- The build container runs **non-root, network-restricted, resource-capped**, and is
  destroyed after the build. The temp checkout is deleted in `finally`.
- **Signing key:** the GoCode installer release keystore is a server-held secret
  (NOT in git — rule 2), used only to make the sideload APK installable. It is NOT
  any project's real keystore. Document it as a server secret file (`chmod 600`).
- Do NOT widen `OPENHANDS_ALLOWED_GITHUB_LOGINS` for this feature.

## 6. Testing matrix (do not skip — operator emphasised "test as much as you can")

| Layer | Smoke | Full |
|---|---|---|
| apk-builder image (T-IA1) | `flutter --version` in container; build `flutter create` demo | build a real repo (`mvrassist`) to signed APK |
| Build endpoint (T-IA2/3) | `curl` build a Flutter repo; SSE streams; APK returned | build a **native** repo (`MercurySend`) + a **GitLab** repo |
| Detection (T-IA4) | true for Flutter / native Kotlin / native Java / RN; false+reason for non-Android; language-gate skips obvious non-Android | subdir app (`MVRAssist/mvrassist`); multi-app monorepo → `candidates[]` picker; pure-Dart-pkg & Expo-managed = false |
| Native install (T-IA5) | `installApk` installs a pre-built APK on emulator | `adb install -r` path; `isInstalled`/`openApp` round-trip |
| Full E2E (T-IA6) | one Flutter repo: tap→build→install on `emulator-5554` | multiple repo types; **time the whole process**, display + log it |
| Error→AI (T-IA7) | force a fixable failure → Send to AI seeds chat | agent makes a real fix, user re-installs successfully |
| Scale/cleanup (T-IA8) | 2 concurrent builds queue; temp dirs gone | TTL reap + disk guard |

**Use the running emulator (`emulator-5554`) for adb verification.** Record install
timings for each repo type (clone / build / transfer / on-device install) — the
operator explicitly wants the whole install process timed.

## 7. Honest caveats (state these plainly; do not over-promise)

- **The user always sees Android's install confirmation.** GoCode cannot silently
  install — only the Play Store / device-owner MDM can. The first time, the user
  also grants "allow GoCode to install apps" once. This is correct and expected.
- **The installed app is a GoCode-signed sideload/dev build**, not the project's
  Play-signed artifact (we don't have the project's upload key, and shouldn't).
  Frame it as "install a dev build of this app," not "install the production app."
- **First build is slow** (cold Gradle/pub cache, multi-GB SDK image). Subsequent
  builds are faster. The UX streams progress and times it; never looks hung.
- **Not every Android repo will build first try** — that's the whole point of the
  Send-to-AI loop. Some need secrets/config the agent can't supply; say so.
- **iOS is out of scope for v1** (codesigning/provisioning + no silent install path
  on iOS make it a separate, harder PRD).

## 8. Non-goals (do NOT build in v1)

- **No iOS / IPA build or install** (deferred to a future PRD).
- **No silent/background install** (impossible without MDM; not attempted).
- **No use of the project's real Play/upload keystore** (security; we don't have it).
- **No Expo *managed* (no `android/`) builds** in v1 (flagged not-installable with
  a reason; prebuild support is a follow-on).
- **No App Store / distribution** — this installs a dev build on the user's own
  device, nothing more.
- **No building of arbitrary non-app repos** — detection gates hard (§3.2); the
  button must never appear for a non-buildable repo.

## 9. Open questions (resolve during build, don't block)

- **Build container vs. building inside the existing user sandbox:** lean toward a
  **dedicated one-shot apk-builder container** (clean, resourced, disposable) over
  bloating the per-user sandbox image with the Android SDK. Confirm in T-IA1/T-IA2.
- **Where the signing keystore lives + rotation:** a server secret file; decide
  rotation policy + whether to expose the cert fingerprint in the build result.
- **Detection probe transport:** GitHub/GitLab tree API (no clone) vs. a shallow
  `git ls-tree` — pick the cheapest that works for both providers and private repos.
- **APK transfer size:** large APKs over mobile — support resumable download (the
  `ModelManagerService` Range/resume machinery already does this).
- **"Update" affordance:** when `versionCode` increased, show Update vs Open — nice-
  to-have; ship if time, else Open + a manual rebuild.

> **Net:** GoCode gains a Replit-style **Install** button that turns a GitHub/GitLab
> Android repo into an on-device app via a server build farm — Android-only for v1,
> with a SOLID detection gate, per-user isolation, a timed live build sheet, and a
> Send-to-AI self-heal loop for repo errors. The hard infra risk (no server SDK) is
> retired first (T-IA1–3) before any UI is built.
