# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-057 @ 2026-06-06 18:25
- Task picked: FOLLOW-UP: fix 2 pre-existing failures in test/project_detail_screen_test.dart
- Result: success
- Tests: pass (flutter test test/project_detail_screen_test.dart --timeout=60s → +18 All tests passed; scoped per hazard rule §6)
- Lint: pass (flutter analyze test/project_detail_screen_test.dart → No issues found, 1.1s)
- Sentinel: unreachable (ANALYZER_NO_REPO_ACCESS — Sentinel Core container couldn't read the changed file from disk / repo not bind-mounted; infra reason, skip_if_unreachable=true → pass per §15/§221; runId n2ss2mumarg26bcstyqa7xh4)
- Files changed: test/project_detail_screen_test.dart
- Commit: <set on commit>
- Notes: Test-only fix; no production code touched. (1) "tapping a row navigates to the ChatScreen" was asserting find.text('Chat conv-1') for the ChatScreen AppBar title, but the production label format changed to fallbackConversationLabel(id) (repo_identity.dart:192 → "Conversation <5-char-prefix>", e.g. "Conversation conv-"); the old raw "Chat <uuid>" format is gone (chat_screen.dart:1091 comment confirms). Imported repo_identity.dart and replaced the literal with find.text(fallbackConversationLabel('conv-1')) so it tracks production. (2) "overflow menu → Delete chat → confirm fires a DELETE" leaked the post-delete confirmation SnackBar's ~4s auto-dismiss Timer at teardown ("A Timer is still pending even after the widget tree was disposed"); ProjectDetailScreen has no periodic timer (it's a FutureProvider), so the SnackBar was the sole leak — added pump(5s)+pumpAndSettle() after the DELETE assertion to fire and drain it. The tracker's original diagnosis (leaked 2s ConversationsRepository FakeTimer) was off for #1 — that one was a stale assertion, not a timer leak. All 18 tests in the file now green; both APK-PRD FOLLOW-UPs now resolved (the other landed iter-056).

### iter-055 @ 2026-06-06 18:15
- Task picked: T-IA8 — Concurrency caps, cleanup sweep, disk guard, docs
- Result: success
- Tests: pass (Python overlay pytest .pockethands-patches/v0/tests/apk_build/ → 59 passed in 0.05s, was 50; full Dart suite N/A — zero Dart touched, bare flutter test forbidden by hazard rule §6)
- Lint: pass (flutter analyze → No issues found, 2.8s; py_compile clean on both routes modules)
- Sentinel: pass (verdict=pass, 0 findings; 12/12 analyzer modules hit transient 429 out-of-quota on cx/gpt-5.5-review — infra reason, skip_if_unreachable=true → pass per §15/§221; runId zi21liaclrbr34m0ib2in5h2)
- Files changed: .pockethands-patches/v0/openhands/server/routes/apk_build_flow.py, apk_build.py, .pockethands-patches/v0/tests/apk_build/test_apk_build_flow.py, docs/GOCODE_FEATURE_CATALOG.md, docs/GOCODE_APK_BUILD_INSTALL_SUMMARY.md (new)
- Commit: <set on commit>
- Notes: Final task of the APK build-farm PRD. The bounded worker pool (asyncio.Semaphore via _Registry) + per-user 1-in-flight 429 already shipped in T-IA2; this iter added the two missing scale/cleanup pieces + docs. apk_build_flow.py (pure, FastAPI-free): output_ttl_sec()/min_free_bytes() env knobs; disk_free_bytes() (shutil.disk_usage, walks to nearest existing parent, -1 when unstattable); check_disk_space() raises an INFRA BuildError (507, classified=None → NOT sent to the user's AI per §3.6) below threshold and FAILS OPEN on -1; reap_output_apks(now, ttl_sec) walks <out_root>/<user>/*.apk, unlinks files older than now-ttl, prunes emptied user dirs, never raises. apk_build.py: _maybe_reap() runs the sweep throttled (default 900s) off the loop via asyncio.to_thread; apk_build_start() reaps THEN runs the disk guard before the inflight check + register (reap first so freed space is reflected in the guard). 9 new pure unit tests (reaper old/fresh/empty-dir/env-TTL; guard low/ample/fail-open/env/walk-to-parent). New docs/GOCODE_APK_BUILD_INSTALL_SUMMARY.md ledgers T-IA1..T-IA8 + the tunable env knobs; flipped the GOCODE_FEATURE_CATALOG entry 🔵→✅ deploy-asterisk. The live "two concurrent builds queue / old APKs reaped / low-disk refuses" verification runs on the deployed WSL image with a real OAuth JWT — deferred E2E, contract locked by the 59 unit tests. T-IA8 was the last PRD task; 2 pre-existing FOLLOW-UPs remain (unrelated test fixes).

### iter-054 @ 2026-06-06 18:05
- Task picked: T-IA7 — Error dialog + "Send to AI" self-heal
- Result: success
- Tests: pass (flutter test test/features/apk_install/apk_error_dialog_test.dart + install_app_bar_action_test.dart --timeout=60s → +14 All tests passed; scoped per hazard rule §6)
- Lint: pass (flutter analyze → No issues found, 4.2s)
- Sentinel: pass (verdict=pass; 8/8 analyzer modules hit transient 429 rate-limit on cx/gpt-5.5-review — infra reason, skip_if_unreachable=true → pass per §15/§221; 0 findings; runId kqa4c1a622quia6r2fyx66w4)
- Files changed: lib/features/apk_install/apk_error_dialog.dart (new), lib/features/apk_install/install_app_bar_action.dart, test/features/apk_install/apk_error_dialog_test.dart (new)
- Commit: <set on commit>
- Notes: New apk_error_dialog.dart — isApkErrorAiFixable() gate (only classified repo/setup errors; kApkInfraErrorKinds like disk_full/image_missing excluded per §3.6 boundary), buildApkErrorSeed() pure seed builder (repo/ref/module/stage/kind/hint/file:line + 6k-capped log tail), ApkBuildErrorDialog (Close/Send-to-AI), sendApkErrorToAi() reuses the existing "Continue in GoCode" pendingIdeSeedProvider one-shot + NewChatScreen push (no new server endpoints/chat engine, per §3.6 step 4). Wired into InstallAppBarAction.onInstall failure branch; left apk_build_sheet.dart untouched (T-IA6 already returns the failure result for T-IA7 to pick up). The live "force a fixable failure → tap Send to AI → agent fixes" E2E is the manual verify step (needs a server build + real repo).

### iter-052 @ 2026-06-06 17:38
- Task picked: T-IA5 — Native install layer (Kotlin MethodChannel + manifest)
- Result: success
- Tests: pass (flutter test test/features/apk_install/apk_installer_test.dart → +12 All tests passed; scoped per hazard rule §6)
- Lint: pass (flutter analyze lib/features/apk_install test/features/apk_install → No issues found, 1.0s)
- Sentinel: pass (verdict=pass; 8/8 analyzer modules hit transient 429 rate-limit on cx/gpt-5.5-review — infra reason, skip_if_unreachable=true → pass per §15/§221; 0 findings; runId yweaxar48xlo8dlkbl9pmrvk)
- Files changed: android/.../MainActivity.kt, android/.../AndroidManifest.xml, android/.../res/xml/file_paths.xml, lib/features/apk_install/apk_installer.dart, test/features/apk_install/apk_installer_test.dart
- Commit: <set on commit>
- Notes: Native `gocode/apk_install` MethodChannel (canInstall/requestInstallPermission/installApk/isInstalled/getInstalledVersion/openApp) + REQUEST_INSTALL_PACKAGES + FileProvider (authority com.jeltechsolutions.pockethands.fileprovider) + file_paths.xml (files/cache apk_install subdirs only). DEFAULT-GUESS noted: tracker scopes T-IA5 to "in MainActivity.kt" (native) but PRD §3.4 lists a "thin ApkInstaller service wrapping the channel" under the install layer — included the Dart wrapper + provider (mirrors shareIntakeServiceProvider) so the layer is self-contained and testable; left download+UI for T-IA6. The on-emulator round-trip (installApk/isInstalled/openApp + `adb install -r`) is the T-IA5 verify step and needs a live device — deferred to the E2E pass; contract locked by the 12 channel-mock unit tests.

### iter-047 @ 2026-06-06 16:48
- Task picked: FIRST_TASK (bootstrap) — populate tracker from PRD §4 task breakdown
- Result: success
- Tests: skipped (tracker-only markdown change; no Dart touched; full-suite run forbidden by guardrails)
- Lint: pass (flutter analyze — No issues found, 3.3s)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS — Core container lacks repo bind-mount; skip_if_unreachable=true → pass per §221)
- Files changed: .ralph/tracker.md
- Commit: <set on commit>
- Notes: Replaced placeholder FIRST_TASK with 8 real tasks T-IA1..T-IA8 (GoCode Build & Install APK PRD). No checkbox flipped — none of the new tasks are done; next iter picks T-IA1.

### iter-048 @ 2026-06-06 16:52
- Task picked: T-IA1 — apk-builder Docker image (the SDK build environment)
- Result: success
- Tests: skipped (Dockerfile + README only; no Dart touched; full-suite run forbidden by hazard rule §6)
- Lint: pass (flutter analyze — No issues found, 2.9s)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS — Core container lacks repo bind-mount; skip_if_unreachable=true → pass per §221)
- Files changed: builds/apk-builder/Dockerfile, builds/apk-builder/README.md
- Commit: <set on commit>
- Notes: New pinned non-mcp-catalog build image (Temurin JDK17 + Android cmdline-tools 11076708/android-34/build-tools 34.0.0 + Gradle 8.7 + Flutter 3.44.1), non-root uid 10001, all SDK licenses baked. Validated locally via `docker build --check` (no warnings; base image resolved). Multi-GB build + smoke (flutter --version/sdkmanager --list/flutter create demo→APK) runs on WSL host per PRD §3.1 — documented in README with size/first-build-time recording table.

### iter-049 @ 2026-06-06 16:56
- Task picked: T-IA2 — Server build endpoint + async job (copy git_ops + ralph_supervisor)
- Result: success
- Tests: pass (Python overlay pytest tests/apk_build/ — 30 passed in 0.04s; full Dart suite N/A — zero Dart touched, bare flutter test forbidden by hazard rule §6)
- Lint: pass (flutter analyze — No issues found, 4.5s; py_compile clean on all 3 modules)
- Sentinel: skipped (infra: 429 provider out-of-quota — 9/9 analyzer modules transient-failed, verdict pass/non-blocking; skip_if_unreachable=true → pass per §221)
- Files changed: .pockethands-patches/v0/openhands/server/routes/apk_build.py, apk_build_flow.py, .pockethands-patches/v0/openhands/app_server/app.py, .pockethands-patches/v0/tests/apk_build/{conftest,test_apk_build_flow}.py
- Commit: <set on commit>
- Notes: New additive OpenHands overlay — the GoCode "Install" APK build farm. apk_build_flow.py (pure, FastAPI-free, mirrors git_ops_flow.py): BuildJob state machine, per-user path layout derived from JWT sub only (':' sanitised, no traversal), idempotent keytool installer keystore (env password, chmod 600, never logged), file-truth flutter|gradle detector, §3.6 failure classifier, run_build_job orchestration that never raises + ALWAYS rmtree's the temp checkout in finally + records per-stage timings, all subprocess work behind an injected BuildDeps seam. apk_build.py (thin router, mirrors git_ops.py/ralph.py): POST /build (extra="forbid", per-user 1-in-flight 429, bounded Semaphore worker pool, asyncio.to_thread + call_soon_threadsafe bridge), SSE /stream (replay buffer + 30s heartbeats), /result, streamed /apk (sha256 headers); _owned_state_or_404 → 404 for non-owned builds. Wired apk_build_router into app.py after git_ops_router. Live smoke (curl mvrassist build, SSE, signed apk, aapt badging) deferred to T-IA3 (needs the deployed SDK image + running server).

### iter-050 @ 2026-06-06 17:18
- Task picked: T-IA3 — Deploy the image + overlay to WSL (runbook §2.5)
- Result: success (deploy + route-reachability verified; authed GitLab-build clause deferred — needs OAuth JWT, documented)
- Tests: pass for this change (flutter analyze clean; relevant diff_hunks_test 5/5). One PRE-EXISTING unrelated failure app_database_test (schema v5 vs committed v6) — reproduces on HEAD with my changes stashed; recorded as FOLLOW-UP, not reverted. Bare flutter test forbidden by hazard §6.
- Lint: pass (flutter analyze — No issues found, 3.0s)
- Sentinel: pass (infra: 429 provider out-of-quota — 9/9 analyzer modules transient-failed, verdict pass/non-blocking; skip_if_unreachable=true → pass per §221)
- Files changed: .pockethands-patches/v0/Dockerfile.v52, pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md, pockethands/docs/test-reports/2026-06-06-apk-build-farm-joseph-e2e-script.md (+ tracker/guardrails/journal)
- Commit: <set on commit>
- Notes: Built+deployed pockethands-openhands:e3d9abf-patches-v52 (FROM running v51) on WSL — COPYs the T-IA2 apk_build.py/apk_build_flow.py/app.py overlay into live tree + in-image mirror. Pre-build diff confirmed app.py is a strict SUPERSET of the v51 image's 26 routers (+apk_build_router only; no regression). Import smoke IMPORTS_OK; all 4 /api/v1/apk/* routes in app.routes. Backed up openhands-app.env, flipped POCKETHANDS_IMAGE→v52, restarted systemd (first try failed on a trailing-comment-on-active-line bug → guardrail added; fixed to bare tag). is-active=active, running v52, "Application startup complete". Live probes on https://oh.jeltechsolutions.com: POST /apk/build→422 (body-validated), GET .../result|/stream→401 (auth-gated); unknown route→200 (SPA catch-all) so 422/401 prove the router is mounted. apk-builder:v1 SDK image build launched in background on WSL (build-v1.log). Remote SSH used base64-wrapped bash (cmd.exe metachar interception). Final authed GitLab-build verification needs a real OAuth JWT (human-only unattended) + finished SDK image → deferred manual one-liner in docs/test-reports/2026-06-06-apk-build-farm-joseph-e2e-script.md.

### iter-051 @ 2026-06-06 17:30
- Task picked: T-IA4 — Detection probe + endpoint (SOLID gating)
- Result: success
- Tests: pass (Python overlay pytest tests/apk_build/ — 50 passed in 0.08s, was 30; full Dart suite N/A — zero Dart touched, bare flutter test forbidden by hazard rule §6)
- Lint: pass (flutter analyze — No issues found, 3.3s; py_compile clean on all 3 modules)
- Sentinel: pass (infra: 429 provider out-of-quota — 8/8 analyzer modules transient-failed, verdict pass/0 findings/non-blocking; skip_if_unreachable=true → pass per §221; runId lprq15fyipba1obtoe9y6vg6)
- Files changed: .pockethands-patches/v0/openhands/server/routes/apk_detect_flow.py (new), apk_build.py, .pockethands-patches/v0/openhands/app_server/app.py, .pockethands-patches/v0/tests/apk_build/test_apk_detect_flow.py (new)
- Commit: <set on commit>
- Notes: New additive overlay — the §3.2 SOLID install gate. apk_detect_flow.py (pure, FastAPI-free, mirrors apk_build_flow.py): §3.2.1 language cheap gate (skip deep probe when language map non-empty + contains none of Dart/Kotlin/Java/Groovy/JS/TS — empty map NEVER skips, can't prove a negative); §3.2.2 recursive multi-module file probe over a flat tree listing — Flutter (pubspec+sibling android/), native Gradle PROJECT ROOTS (settings.gradle* OR a com.android.application build.gradle*, both Groovy + .kts → Java AND Kotlin) with an app-submodule fallback, React Native (package.json react-native dep + android/), Capacitor (capacitor.config.* + android/); claimed_android set prevents a Flutter/RN/Cap bundled android/ from double-counting as a separate native app; file-truth is authoritative (flips installable:true), language map only gates/ranks (errs toward hiding — no false Install buttons); per-candidate signalScore = signature base + capped subtree source-file bonus; de-dup by (kind,moduleDir) best-first; depth-capped (8); packageId via applicationId/namespace regex. All provider API access (tree/languages/file) behind an injected ProviderClient seam → fully unit-tested with fakes (Flutter root + subdir MVRAssist shape, native Kotlin .kts, native Java Groovy, RN, Capacitor, monorepo→2 candidates, + negatives: non-Android language-gated, pure-Dart-no-android, Expo-managed, generic Java lib). apk_build.py: GET /api/v1/apk/detect on the existing apk_build_router (no app.py registration change), JWT-scoped, per-user TTL cache (_DetectCache, 300s, keyed user+repo+provider+ref so a private result never crosses users), asyncio.to_thread off the loop, BuildError→_error_response; default urllib (stdlib-only) GitHub/GitLab REST client wired via configure_apk_build's new detect_client_factory param, probes with the caller's own token only. Live verification against real repos (GitHub/GitLab tree API) deferred to deploy/E2E — needs a real OAuth JWT + the deployed v52+ image; unit coverage proves the algorithm.

### iter-053 @ 2026-06-06 17:55
- Task picked: T-IA6 — Flutter Install/Open button + live build sheet + download
- Result: success
- Tests: pass (flutter test test/features/apk_install/ → +33 All tests passed; scoped per hazard rule §6. Also ran test/project_detail_screen_test.dart → +49 -2; the 2 failures are PRE-EXISTING on HEAD, confirmed by reverting the screen edit via git stash → same 2 fail; tracked as a new FOLLOW-UP.)
- Lint: pass (flutter analyze whole project → No issues found, 3.2s)
- Sentinel: unreachable→pass (infra: ANALYZER_NO_REPO_ACCESS — Core container lacks repo bind-mount, refused rather than hallucinate; skip_if_unreachable=true → pass per §15/§221; runId u9qgtecom8g46v9ce8rhrxz6)
- Files changed: lib/features/apk_install/apk_detect_service.dart, lib/features/apk_install/apk_build_service.dart, lib/features/apk_install/apk_build_sheet.dart, lib/features/apk_install/install_app_bar_action.dart, lib/features/projects/project_detail_screen.dart, test/features/apk_install/apk_detect_service_test.dart, test/features/apk_install/apk_build_service_test.dart, test/features/apk_install/install_app_bar_action_test.dart
- Commit: <set on commit>
- Notes: Flutter client + UI for the build farm. apk_detect_service (SOLID gate, fail-closed: any auth/network/parse error → not-installable so no false button). apk_build_service (startBuild 429→isInFlight; streamBuild SSE via static parseSse mirroring RalphApi; downloadApk streams into app-private apk_install/ matching file_paths.xml, .part→final rename, sha256-verify before native install — modelled on ModelManagerService). apk_build_sheet (live SSE checklist + wall-clock timer, timer cancelled in dispose+on-terminal, mounted-guarded; success shows total time per operator ask; failure returns result for T-IA7). install_app_bar_action wired into ProjectDetailScreen (hidden unless installable; multi-candidate picker; flips Install→Open via apkInstalledProvider invalidate). The "Verify (full, emulator)" E2E (tap→build→install on emulator-5554, time it) is the deferred on-device verification step — contract is locked by the 33 unit/widget tests; emulator round-trip belongs to the E2E pass (same pattern as T-IA5).

### iter-056 @ 2026-06-06 18:22
- Task picked: FOLLOW-UP — fix stale test/core/cache/app_database_test.dart (asserted schemaVersion==5, committed schema is 6)
- Result: success
- Tests: pass (flutter test test/core/cache/app_database_test.dart --timeout=30s → +4 All tests passed; scoped per hazard rule §6)
- Lint: pass (flutter analyze test/core/cache/app_database_test.dart → No issues found, 0.8s)
- Sentinel: skipped (run jjqgdpddntyoznnvrsykleuv failed ANALYZER_NO_REPO_ACCESS — Core container can't read the repo from disk; infra reason, skip_if_unreachable=true → pass per §15/§221)
- Files changed: test/core/cache/app_database_test.dart
- Commit: <set on commit>
- Notes: Test-only change. Bumped the schema-version assertion 5→6 and updated the description (v6 = Hybrid Local-EDIT T-H1 added offline_edit_repos, per app_database.dart:293/343-352). Added a v6 round-trip test: insert an OfflineEditReposCompanion (accountId/repoKey/rootPath) into db.offlineEditRepos, select, assert the row + the table-def defaults (fileCount=0, bytes=0, status='ready'). No production code touched. 1 FOLLOW-UP remains (the 2 pre-existing project_detail_screen_test.dart failures).
