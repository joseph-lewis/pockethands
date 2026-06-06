# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] T-IA1 — apk-builder Docker image (the SDK build environment). Author a pinned `builds/apk-builder/Dockerfile` (JDK17 + Android SDK cmdline-tools/platform/build-tools + Flutter stable + Gradle), non-root, pinned tags, accept-licenses baked. Smoke: `docker run` on the WSL host; inside, `flutter --version` and `sdkmanager --list` succeed; build a `flutter create` demo to APK; record image size + first-build time.
- [x] T-IA2 — Server build endpoint + async job (copy git_ops + ralph_supervisor). `routes/apk_build.py` + `apk_build_flow.py`: POST `/api/v1/apk/build` (JWT-scoped, `extra="forbid"`) → `{buildId}`; SSE `GET /api/v1/apk/build/:id/stream`; `GET /api/v1/apk/build/:id/result`; authed streamed `GET /api/v1/apk/build/:id/apk` (sha256 in headers). Detached subprocess launches the builder container; temp checkout deleted in `finally`; output APK TTL-stashed per user; server-held GoCode installer release keystore signs the APK. Smoke: `curl` build a Flutter repo (`mvrassist`); SSE streams stages; signed `.apk` returned; `aapt dump badging` valid; temp dir gone afterward.
- [x] T-IA3 — Deploy the image + overlay to WSL (runbook §2.5). New `Dockerfile.v<N>` FROM current tag, COPY new overlay files (live tree + mirror), in-container import smoke, flip `POCKETHANDS_IMAGE`, restart systemd, verify new routes respond; document the apk-builder image build + disk cost in the runbook. Verify: `/api/v1/apk/build` reachable on `https://oh.jeltechsolutions.com` with a real JWT; a build of a GitLab Flutter repo completes server-side.
- [x] T-IA4 — Detection probe + endpoint (SOLID gating). `GET /api/v1/apk/detect?repo=&gitProvider=&ref=` → `{installable, kind, moduleDir, candidates[], packageId?, reason}` using §3.2.1 GitHub/GitLab language-data cheap gate + prioritisation, then §3.2.2 recursive multi-module file probe (provider tree API, depth-capped, no full clone) covering Flutter, native Java AND Kotlin (Groovy + `.kts` Gradle DSL), React Native, and Capacitor/Cordova; cache per (repo, ref). Verify: `installable:true` (correct kind+moduleDir) for Flutter / native Kotlin / native Java / RN / subdir app (`MVRAssist/mvrassist`); multiple `candidates[]` for a monorepo; `false`+reason for non-Android, pure-Dart package, Expo-managed; language gate skips the deep probe for obvious non-Android.
- [x] T-IA5 — Native install layer (Kotlin MethodChannel + manifest). Add `REQUEST_INSTALL_PACKAGES`, the FileProvider `<provider>` + `file_paths.xml`, and the `gocode/apk_install` MethodChannel (`canInstall`, `requestInstallPermission`, `installApk`, `isInstalled`, `getInstalledVersion`, `openApp`) in `MainActivity.kt`. Verify (full, emulator): push a known signed APK; `installApk` → installs; `isInstalled` true; `openApp` launches; also prove the `adb install -r` test path on `emulator-5554`.
- [ ] T-IA6 — Flutter Install/Open button + live build sheet + download. Conditional Install/Open app-bar action on `ProjectDetailScreen` (visible only when detection says installable); multi-candidate "which app?" picker when needed; live build sheet (SSE clone→build→transfer→install with a timer); on success dio-stream the APK (sha256-verify) → channel install; Install↔Open state per §3.5. Verify (full, emulator): E2E from the app against a real repo; release app installs on `emulator-5554`; button flips to Open; total install time displayed + logged.
- [ ] T-IA7 — Error dialog + "Send to AI" self-heal. On a classified repo/setup build failure, show the error dialog with a "Send to AI" button; wire it to seed a GoCode chat with repo + ref + classified error + log tail + file/area context; the agent fixes if capable and tells the user to re-Install. Verify: force a known-fixable failure (e.g. stale Gradle plugin), tap Send to AI, confirm the agent receives the context and proposes/makes a fix.
- [ ] T-IA8 — Concurrency caps, cleanup sweep, disk guard, docs. Bounded build worker pool (N concurrent, 1/user in-flight), TTL reaper for output APKs, `df_h` low-space guard, plus the GOCODE_FEATURE_CATALOG entry + a `docs/` summary. Verify: two concurrent build requests queue correctly; old APKs get reaped; a simulated low-disk state refuses new builds cleanly.
- [ ] FOLLOW-UP: fix stale `test/core/cache/app_database_test.dart` — asserts `schemaVersion == 5` but committed schema is `6` (`lib/core/cache/app_database.dart:293`). Pre-existing, unrelated to the APK PRD; surfaced during iter-050's test gate (fails identically on HEAD). Update the expectation to 6 (and assert the v6 tables exist).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
