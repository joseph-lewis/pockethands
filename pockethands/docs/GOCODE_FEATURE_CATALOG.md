# GoCode Feature Catalog

> A running ledger of shipped GoCode features, their source-of-truth files, and
> their verification status. One row per feature. Status legend:
> ✅ shipped & tested · 🔵 in progress · ⏸️ deferred/optional · `*` = server piece
> whose live verification awaits a deploy + real JWT (contract locked by unit tests).
>
> This catalog is appended to by feature PRDs (Ralph loop or human). Keep entries
> terse — the deep detail lives in each feature's `docs/*_SUMMARY.md`.

---

## Build & Install APK (Replit-style on-device install)

- **Status:** ✅ shipped (client) · ✅ server (overlay `v59`, `apk-builder` image) · ✅ **real E2E verified** (2026-06-07)
- **What:** GoCode "Install" button — the server build-farm clones a repo, builds a
  **release APK**, streams stage progress, and the phone installs it on-device. The
  **build-failure** self-heal (T-IA7) catches Gradle/Flutter **BUILD-time** errors →
  dialog → "Send to AI" seeds a GoCode chat to fix the repo.
- **Runtime-crash coverage:** ✅ — after install, GoCode now also detects a
  **launch-window runtime crash** and offers the same Send-to-AI self-heal. See the
  *Post-Install Runtime-Crash Self-Heal* entry below.
- **Source of truth:**
  - Phone: `lib/features/apk_install/apk_build_service.dart`,
    `apk_build_sheet.dart`, `apk_detect_service.dart`, `apk_installer.dart`,
    `apk_error_dialog.dart`, `install_app_bar_action.dart`;
    native channel `gocode/apk_install` in
    `android/app/src/main/kotlin/com/jeltechsolutions/pockethands/MainActivity.kt`.
  - Server: per-user overlay `apk_build.py` / `apk_build_flow.py` routes
    (`/api/v1/apk/build`, `.../stream`, `.../result`, `.../apk`).
- **Real E2E (2026-06-07):** the deployed build-farm (`:patches-v59`) was driven
  against REAL repos on emulator-5554 with the operator's real JWT. Detection gate
  8/8 correct; native Gradle path (`android/sunflower`) built `gradlew
  assembleRelease` → signed RELEASE APK → `adb install -r` → launch → NO_CRASH,
  end-to-end through the live endpoint; multi-app picker proven on a real
  23-candidate monorepo; build-error → Send-to-AI gate fires on a real failing
  build. Two real native-path bugs found + fixed + deployed (keystore-in-builder
  v57/v58; unsigned-release APK locator v59). The operator's own Flutter repos fail
  on their OWN source/toolchain (out of scope — self-heal PRD).
- **Docs:** `docs/POCKETHANDS_DEPLOY_RUNBOOK.md` (§ "GoCode Install — APK build
  farm"); **real E2E report:** `docs/test-reports/2026-06-06-apk-real-e2e/REPORT.md`
  (per-task: `detect.md`, `T-E2-flutter-build.md`, `T-E3-native-build.md`,
  `T-E4-multiapp-picker.md`, `T-E5-error-and-crash.md`, `PROGRESS.md`).

## Build & Host & Install Web App (Vercel-style on-device PWA install)

- **Status:** ✅ shipped (client) · ✅ server (overlay `v66`, `web-builder:v1` image) ·
  ✅ **build+host+install real E2E verified** (2026-06-07) · ⛔ live `https://<slug>`
  TLS leg + on-device A2HS screenshot **BLOCKED-ON-OPERATOR** (one-time Caddy DNS-01
  wildcard block — `CADDY_BLOCK.md`).
- **What:** the web sibling of the APK Install pipeline. The server detects a web
  project of any stack (`static|node|next|vite|cra|blazor_wasm|dotnet`), builds it
  in a one-shot non-root `web-builder:v1` sidecar, publishes the static bundle, and
  hosts it at `<slug>.jeltechsolutions.com` (Host-header routed, per-user isolated,
  90-day TTL). The phone "Install" button offers a web target (and a [Android]/[Web]
  picker when a repo has both), streams SSE build progress, flips to **Open**, and
  offers **Add-to-Home-Screen** with the site's own favicon (PWA manifest injected
  server-side). Build-failure → "Send to AI" self-heal (reuses the APK seed seam).
- **Source of truth:**
  - Phone: `lib/features/web_install/` (`web_detect_service.dart`,
    `web_build_service.dart`, `web_build_sheet.dart`, `web_error_dialog.dart`,
    `web_opener.dart`); multi-target gate in
    `lib/features/apk_install/install_app_bar_action.dart`.
  - Server overlay: `web_detect_flow.py`, `web_build_flow.py`, `web_deploy.py`,
    `web_host.py`, `web_registry.py`, `web_reaper.py`, `web_pwa.py`
    (`/api/v1/web/{detect,deploy,deploy/:id/stream,deploy/:id/result,slug/check,
    sites,sites/:slug DELETE,tls-ask}` + Host-header `WebHostMiddleware`).
  - Build image: `pockethands/builds/web-builder/{Dockerfile,README.md}`
    (Node 22 LTS + pnpm + yarn + .NET 8 SDK, non-root uid 10001).
- **Real E2E (2026-06-07):** deployed `:patches-v66` driven against the operator's
  REAL GitHub repos + JWT on emulator-5554. Detect gate correct across web/lib/
  Android/Python/PHP repos; static publish proven on disk (`.git` excluded);
  container-mode gate fires on the SSR `next` repo; slug allocation/collision/
  reserved/registry persisted; Host-header serving + traversal-safety proven via the
  `Host:` fallback harness; `tls-ask` 200/404 gate live; PWA manifest+favicon proven
  via ASGI. App: `flutter analyze` clean + 210 server + 109 app tests green. One real
  bug found+fixed+redeployed (`.git/` leaked into the published bundle → v63).
- **Operator tail:** apply the one-time Caddy DNS-01 wildcard block
  (`docs/test-reports/2026-06-07-web-deploy-e2e/CADDY_BLOCK.md`) — then every site
  is automatic forever (one auto-renewed `*.jeltechsolutions.com` cert).
- **Docs:** **final E2E report:**
  `docs/test-reports/2026-06-07-web-deploy-e2e/REPORT.md` (per-task: `detect.md`,
  `builder.md`, `deploy-static.md`, `slugs.md`, `routing.md`, `tls.md`, `app-ui.md`,
  `pwa.md`, `ttl.md`, `CADDY_BLOCK.md`).

## Post-Install Runtime-Crash Self-Heal

- **Status:** ✅ shipped (client, Android, v1) · ✅ **real E2E verified** (parser vs. real `adb logcat -b crash`, 2026-06-07) · ⏸️* optional server persist/symbolicate (T-RC5)
- **What:** the post-install half of the install story. After a GoCode-built APK
  installs and the user opens it, GoCode **watches for a launch-window crash** via a
  scoped native `logcat` reader (armed BEFORE launch so a <200 ms launch crash isn't
  missed), tells the user plainly when the app dies (exception class + stack/log
  tail), and offers **"Send to AI"** seeded with the runtime crash signature —
  telling the agent to fix the bug, push, and **rebuild + reinstall**. A SOLID
  classifier means no false "it crashed" alarms; on locked-down devices it degrades
  to a soft "couldn't auto-detect — did it crash? tap Fix" path. Android-only for v1.
- **Source of truth:**
  - Pure model/classifier/seed/parser: `lib/features/apk_install/apk_crash.dart`
  - Dart watcher + provider: `lib/features/apk_install/apk_crash_watcher.dart`
    (`ApkCrashWatcher.armAndLaunch`, `apkLastCrashProvider`)
  - UI: `lib/features/apk_install/apk_crash_dialog.dart` (`ApkCrashDialog`,
    `sendApkCrashToAi`) + the "crashed — fix?" chip in `install_app_bar_action.dart`
  - Native crash-watch: `startCrashWatch` / `stopCrashWatch` / `getLastCrash` on the
    existing `gocode/apk_install` channel in `MainActivity.kt`
- **Real E2E (2026-06-07):** a real on-device fatal was induced on emulator-5554
  (`adb shell am crash`) and its REAL `adb logcat -b crash` buffer captured +
  committed as a regression fixture; `parseFatalBlock` extracts the same shape
  native `getLastCrash` returns (exception class + pid), no drift, no false alarm
  for an unrelated package. See `docs/test-reports/2026-06-06-apk-real-e2e/T-E5-error-and-crash.md`.
- **Docs:** `docs/GOCODE_APK_RUNTIME_CRASH_SELFHEAL_SUMMARY.md`; **real E2E report:**
  `docs/test-reports/2026-06-06-apk-real-e2e/REPORT.md` (T-E5).

## Autopilot — Front-Loaded Clarification

- **Status:** ✅ shipped (server overlay `v70`, adaptive pre-flight sweep)
- **What:** when a user starts a GoCode Autopilot loop (Ralph) with a vague message, the system now asks all material questions **upfront in ONE batched round** (not drip-fed mid-loop). After synthesis writes the PRD, an adaptive pre-flight sweep reads the WHOLE finished PRD + the original message, judges whether clarification is needed, and if so surfaces ≤4 questions in a single card. The user answers once, then the loop runs quiet — **"answer-once-then-walk-away"** experience. If the PRD is already clear, the sweep is a no-op: no card, no push, loop starts immediately.
- **Mechanism:**
  - Adaptive judgment: gated behind the existing `ralph_mode_ask_if_ambiguous` flag (shared with Shared-Spine eager-ask policy).
  - Pre-seeding: sweep answers are written to `.ralph/questions/answered/` BEFORE iter-1, so grinding iterations read them and never re-ask (drip-feed eliminated).
  - Push: on detached paths (background), the sweep fires the existing `ralph_synth_question` push kind (already push-worthy per Notify-Gating). Inline sessions show the card directly (no double-fire).
  - Graceful degradation: any sweep failure (model down, timeout) never blocks the loop — it just starts normally.
- **NO-REGRESSION GUARDRAILS (§0.1):**
  - ✅ Does NOT modify `PUSH_WORTHY_KINDS` or re-promote `ralph_question`.
  - ✅ Does NOT touch `_gate_and_dispatch`, foreground-presence store, or offline/quota-stall state machine.
  - ✅ All Notify-Gating pytest suites still GREEN (verified 2026-06-09).
  - ✅ No double-fire when showing the question card inline.
- **Source of truth:**
  - Server overlay: `openhands/server/routes/ralph_preflight.py` (sweep implementation + batching logic) + `openhands/server/questions/models.py` (added `ralph_preflight` to `QuestionOrigin`).
  - Tests: `tests/ralph/test_ralph_preflight.py` (22 tests: adaptive skip-if-clear, batching, cap, pre-seed, origin validation, spine inheritance TODOs).
  - Integration: swept into `ralph_synthesize` route AFTER PRD write, BEFORE loop auto-start (shared-spine compliance).
- **Docs:** `docs/RALPH_FRONTLOADED_CLARIFICATION_SUMMARY.md` (question lifecycle: synthesis → pre-flight sweep → in-loop oracle). Part B (notification coalescing) dropped as superseded by Notify-Gating PRD.
