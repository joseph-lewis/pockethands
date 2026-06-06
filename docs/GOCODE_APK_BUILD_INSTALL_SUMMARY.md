---
tags: [project-doc, openhandapp, gocode, install-apk, server-build, android, summary]
date: 2026-06-06
status: shipped
prd: POCKETHANDS_BUILD_AND_INSTALL_APK_PRD_2026-06-05.md
---

# GoCode — Build & Install APK (Replit-style on-device install) — Shipped Summary

> Implementation summary for the "Install" build farm (PRD
> `POCKETHANDS_BUILD_AND_INSTALL_APK_PRD_2026-06-05.md`). All code (T-IA1…T-IA8)
> is written; the server-side image build + the on-emulator/real-repo E2E are the
> remaining deploy/verification steps (noted per task below).

## What it does

A **Replit-style "Install" button**: GoCode detects an installable **Android**
repo (Flutter / native Java/Kotlin / React Native / Capacitor), the self-hosted
server **clones + builds a RELEASE APK** as a middle-man build farm, streams the
signed `.apk` to the phone, and the phone **installs it on-device**. If already
installed, the button flips to **Open**. Build failures from real repo/setup
issues surface a dialog with **"Send to AI"** that seeds a GoCode chat to self
-heal. Android-only for v1 (iOS deferred).

## Task ledger (T-IA1 … T-IA8)

| Task | What shipped | Where |
|---|---|---|
| **T-IA1** | Pinned `apk-builder` SDK Docker image (JDK17 + Android SDK + Flutter + Gradle, non-root) | `builds/apk-builder/Dockerfile` + `README.md` |
| **T-IA2** | Build endpoint + async job: `POST /build`, SSE `/stream`, `/result`, streamed `/apk`; per-user paths; server-held installer keystore; always-clean teardown | `routes/apk_build.py`, `routes/apk_build_flow.py` |
| **T-IA3** | Deployed image overlay to WSL (`Dockerfile.v52`), routes verified live; runbook updated | `Dockerfile.v52`, `docs/POCKETHANDS_DEPLOY_RUNBOOK.md` |
| **T-IA4** | SOLID detection probe + `GET /detect`: language cheap-gate + recursive multi-module file probe (Flutter / Java / Kotlin / RN / Capacitor), per-(repo,ref) cache | `routes/apk_detect_flow.py`, `routes/apk_build.py` |
| **T-IA5** | Native install layer: `REQUEST_INSTALL_PACKAGES` + FileProvider + `gocode/apk_install` MethodChannel | `android/.../MainActivity.kt`, `AndroidManifest.xml`, `file_paths.xml`, `lib/features/apk_install/apk_installer.dart` |
| **T-IA6** | Flutter Install/Open button + live timed build sheet + sha256-verified download | `lib/features/apk_install/*`, `project_detail_screen.dart` |
| **T-IA7** | Build-failure dialog + "Send to AI" self-heal (seeds a GoCode chat) | `lib/features/apk_install/apk_error_dialog.dart`, `install_app_bar_action.dart` |
| **T-IA8** | Concurrency caps + per-user 1-in-flight, TTL reaper, `df` low-space guard, catalog + this doc | `routes/apk_build.py`, `routes/apk_build_flow.py` |

## T-IA8 — scale, cleanup & disk pressure (this iteration)

The build farm is bounded so one box (or one user) can't starve it, cleans up
after itself, and refuses gracefully under disk pressure (PRD §3.3):

- **Bounded build worker pool** — a process-wide `asyncio.Semaphore`
  (`POCKETHANDS_APK_MAX_BUILDS`, default **2**) caps concurrent builds; excess
  requests **queue** on the semaphore rather than overloading the host. *(Shipped
  in T-IA2; the cap is the `_Registry` governor in `apk_build.py`.)*
- **Per-user 1-in-flight cap** — a user with a build already running gets a clean
  **429** (`build_in_flight`) instead of a second concurrent build. *(T-IA2.)*
- **TTL reaper for output APKs** — `reap_output_apks(now, ttl_sec)` walks
  `<out_root>/<user>/*.apk`, unlinks any APK older than the TTL
  (`POCKETHANDS_APK_OUT_TTL_SEC`, default **24h**), and prunes emptied user dirs.
  It runs **opportunistically + throttled** on `/build` requests
  (`POCKETHANDS_APK_REAP_INTERVAL`, default **900s**) — no app-lifecycle timer to
  wire — and is best-effort (never breaks a build request).
- **`df`-style low-space guard** — `check_disk_space()` reads free space on the
  output filesystem via `shutil.disk_usage` (the programmatic `df`) and **refuses
  a new build with HTTP 507** (`low_disk`) when free space is below
  `POCKETHANDS_APK_MIN_FREE_MB` (default **2048 MB**). The reaper runs *before*
  the guard so space it frees is reflected immediately. The guard **fails open**
  if free space can't be determined (a transient stat error must never block all
  builds). `low_disk` is an INFRA error (`classified=None`) — it surfaces as a
  "service busy/low on disk, try again later" message and is **not** sent to the
  user's AI (PRD §3.6 boundary).

### Tunable env knobs (set in the deploy runbook)

| Env var | Default | Meaning |
|---|---|---|
| `POCKETHANDS_APK_MAX_BUILDS` | `2` | Max concurrent server-side builds |
| `POCKETHANDS_APK_OUT_TTL_SEC` | `86400` | Age after which a stashed APK is reaped |
| `POCKETHANDS_APK_REAP_INTERVAL` | `900` | Min seconds between opportunistic reaper sweeps |
| `POCKETHANDS_APK_MIN_FREE_MB` | `2048` | Refuse new builds below this free space |

## Verification

- **Unit:** `pytest .pockethands-patches/v0/tests/apk_build/` — 59 passing,
  including reaper (old reaped / fresh kept / empty-dir pruned / env TTL) and
  disk guard (blocks when low / allows when ample / fails open on unknown / env
  threshold) cases. The bounded pool + per-user 1-in-flight remain covered by the
  T-IA2 flow tests.
- **Live (deploy/E2E, per the deferred test steps):** two concurrent builds queue
  on the semaphore; a third for the same user 429s; a simulated low-disk env
  (`POCKETHANDS_APK_MIN_FREE_MB` set high) refuses cleanly; APKs older than the
  TTL get reaped. These run on the deployed WSL image with a real OAuth JWT —
  see `docs/test-reports/2026-06-06-apk-build-farm-joseph-e2e-script.md`.

## Honest caveats (from the PRD §7)

- The user always sees Android's install confirmation — GoCode cannot silently
  install (only the Play Store / a device-owner MDM can).
- The installed app is a **GoCode-signed sideload/dev build**, not the project's
  Play-signed artifact.
- First build is slow (cold Gradle/pub cache, multi-GB SDK image); the UX streams
  progress and times it.
- iOS is out of scope for v1.
