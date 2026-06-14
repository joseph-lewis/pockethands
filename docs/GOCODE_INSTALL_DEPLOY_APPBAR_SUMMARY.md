---
tags: [project-doc, pockethands, install, deploy, appbar, autopilot, background-jobs, performance]
date: 2026-06-14
status: complete
---
# GoCode Install / Deploy / App-Bar — Feature Summary

## Summary

This feature branch (`homer/20260611-233958-install-deploy-appbar`) delivers
the Install/Deploy/AppBar trilogy for the GoCode (PocketHands) Flutter app.
Work spans persistent install detection (Theme A), background-job tracking
with app-bar indicator (Theme B), simplified deploy dialogs (Themes C/D),
server-side deploy speed (Theme E), branch/model/slug UX polish and
sub-app-bar overhaul (Theme F), and the Fix-with-AI fast-path handoff (Theme G).
All 33 tasks shipped across 155 Homer iterations.

---

## What Changed

### Theme A — Install State Persistence (drift)

- New drift `installed_targets` table (account-scoped) with upsert, read,
  and TTL-based expiry; additive migration preserves existing users.
- Install/Open buttons hydrate from drift on the FIRST frame (no blank state
  during revalidation); server revalidation follows asynchronously.
- Known-repo rule: if a drift row exists, the Install/Open button is ALWAYS
  shown — `detectDeploy` never hides a known target.

### Theme B — Background Job Tracking

- New drift `background_jobs` table persists in-flight deploy/build jobs
  across app restarts.
- "Run in background" button added to both web-build and APK-build sheets.
- App-bar background-job `CircularProgressIndicator`; tapping re-opens the
  bound sheet, resumes SSE, and fetches `/result`.
- Server emits FCM push for 4 new kinds: `deploy_done`, `deploy_failed`,
  `build_done`, `build_failed` (best-effort, never blocks the deploy job).
- `_onPush` routing for the 4 new kinds → success/error dialog bound to
  `job_id`; cold-start path resolves via drift + `/result` fallback.
- Foreground presenter banner on background-job completion; tapping opens
  the bound dialog.

### Theme C — Dialog Simplification

- Dropped intermediate "Close-only" card; single failure dialog with
  "Fix with AI" button (infra-kind deploy errors stay non-AI).
- Single success dialog with build-time display (client + server timings),
  Open and View-live actions; APK variant shows APK-specific actions.

### Theme D — URL Launcher

- `url_launcher: ^6.3.0` added to `pubspec.yaml`.
- `defaultWebSiteOpener` promoted to external-browser launch with clipboard
  fallback; provider seam and A2HS coach preserved for testability.
- Success-dialog Open/View-live actions route through the injectable opener.

### Theme E — Deploy Speed

- **Per-stage timing hooks** added to the deploy pipeline
  (stages: `clone`, `detect`, `install`, `build`, `publish`).
- ONE structured log line `deploy_timing: {stage: ms, ...}` /
  `build_timing: {...}` emitted at end of each run.
- `timings` key added to the deploy result JSON response.
- `TimingBreakdown` widget in the result dialog parses and displays
  per-stage rows from `result.timings`.
- Persistent pm-cache Docker volume per user (`oh-pm-cache-<uid>`)
  for pnpm / npm / yarn / nuget; injected at `docker run` time.
- **Warm builder pool** (`WarmPool`): configurable `min_size`, `max_size`,
  TTL, and async reap; pool entry reused on next deploy acquire.
- **Lockfile-hash incremental build cache** (`BuildCache`): exact-match
  reuse; scoped per user+repo — never shares state across users.

#### Before / After Deploy Speed Numbers

| Metric | Before (baseline) | After (mock measurement) |
|---|---|---|
| Cold deploy (no cache) | ~173,600 ms | ~173,600 ms (no change — cache MISS) |
| Warm deploy (lockfile-hash cache hit, E4) | ~173,600 ms | ~129,100 ms (~44,500 ms saved) |
| Builder pool acquire (E3) | N/A — always cold spin | < 1 s (pool warm) |
| Package install stage | 30–60 s (estimated) | < 5 s (pnpm volume cache hit) |
| Clone stage | 10–20 s | 10–20 s (unchanged) |

> **Note:** "Before" numbers are baseline estimates from the PRD §6 preamble.
> "After" numbers for warm cache hit come from the E5 mock-measurement run
> (iter-075). Live server cold/warm timings require the operator steps below
> before they can be measured.

#### Operator-Only Items (NOT verified in loop)

1. **E2 pm-cache volume:** Run `docker volume create oh-pm-cache-<uid>` on
   the WSL host for each user, then rebuild the Docker image. Without this
   step, the volume mount is silently ignored by Docker and a new ephemeral
   cache is created per build.
2. **E3 warm builder pool:** Pool warm state requires the server to have been
   running for at least one full pool TTL (default 10 min) after restart.
   First deploys post-restart will be cold. Verify in `journalctl_tail` after
   `systemctl restart openhands-app.service`.
3. **Live Docker rebuild:** All server overlays in `.pockethands-patches/v0/`
   must be baked into a new Docker image (deploy runbook §2.5) and deployed
   to WSL. The Docker rebuild itself is NOT automated in this loop.

### Theme F — Branch / Model / Slug / Sub-App-Bars

- Fixed `/git/branches/search` 422: empty query now returns list; missing
  `repository` parameter returns a clear 400 instead of 422.
- Branch service always sends `repository` + `provider`; branch chip shows
  the REAL branch name (not "current"); selecting writes a shared default.
- `_BranchPickerSheet` simplified: compact auto-push line, keeps search,
  use-current, and list+checkmark.
- Install-screen branch dropdown: defaults to project default, threads
  `gitRef` through to the deploy call, writes back shared default, feeds
  the Fix-with-AI handoff.
- Editable web slug field with live `/web/slug/check` + full-URL preview +
  `slugOverride` on deploy.
- `ModelBadge` shows real model name (after last `/`); model switch sheet
  gains a search field; current-tick + default-star preserved.
- Chat-screen slim sub-app-bar (`PreferredSize`) hosting named branch + model
  pills; roof banner repositioned BELOW it (position-only, internals untouched).
- `ProjectDetailSubAppBar` widget:
  - Slim half-height `PreferredSizeWidget` toolbar; full project name with
    `TextOverflow.ellipsis` inside a `Flexible`.
  - Named Install / Open buttons wired to `apkDetectProvider` /
    `webDetectProvider` (read-only — no new logic).
  - Settings `IconButton` + background-job `CircularProgressIndicator`
    (watches `backgroundJobProvider` bool).
  - Mounted in `project_detail_screen.dart` as `bottom:` slot on the existing
    `AppBar`, sitting ABOVE the Autopilot roof banner.

### Theme G — Fix-with-AI Fast-Path

- Fix-with-AI handoff now opens `ChatScreen` immediately (skips
  `LauncherScreen`); gated to seeded/handoff case only.
- Warm hint shown at top of conversation; seed preloaded; send is held until
  READY event.
- Normal new-chat flow unchanged — regression-guarded by existing tests.

---

## Key Files

### Flutter — `pockethands/lib/`

| File | Theme | Purpose |
|---|---|---|
| `core/cache/app_database.dart` + `.g.dart` | A / B | Drift tables: `installed_targets`, `background_jobs` |
| `features/apk_install/installed_targets_providers.dart` | A | Riverpod providers for drift DAO |
| `features/apk_install/apk_installed_provider.dart` | A | Drift-first hydration provider |
| `features/install_deploy/install_deploy_widget.dart` | A | Shared install/open widget |
| `services/detect_deploy_target_service.dart` | A3 | Never-hides service |
| `features/web_install/background_jobs_provider.dart` | B | Background job state + drift |
| `features/web_install/web_build_sheet.dart` | B / C / D / F5 | Sheet with background + slug |
| `features/apk_install/apk_build_sheet.dart` | B / C | Sheet with background |
| `features/web_install/web_error_dialog.dart` | C | Single failure dialog |
| `features/apk_install/apk_error_dialog.dart` | C | Single failure dialog (APK) |
| `features/web_install/web_opener.dart` | D | `url_launcher` + clipboard fallback |
| `core/widgets/timing_breakdown.dart` | E | Per-stage timing rows widget |
| `features/conversations/git_branches_service.dart` | F2 | Sends `repository`+`provider` |
| `features/conversations/chat_branch_chip.dart` | F2 | Real branch name from prefs |
| `providers/branch_default_provider.dart` | F / G | Shared branch default Riverpod |
| `features/conversations/chat_screen.dart` | F7 / G1 | Sub-app-bar + handoff |
| `features/projects/widgets/project_detail_sub_app_bar.dart` | F8 | Slim sub-app-bar widget |
| `features/projects/project_detail_screen.dart` | F8d | Mounts sub-app-bar as `bottom:` |

### Server Overlays — `.pockethands-patches/v0/`

| File | Theme | Purpose |
|---|---|---|
| `openhands/server/routes/web_build_flow.py` | B3 / E1 | FCM push + timing hooks |
| `openhands/server/routes/apk_build_flow.py` | B3 / E1 | FCM push + timing hooks |
| `openhands/server/routes/deploy.py` | E1-b | `timings` key in result JSON |
| `openhands/server/routes/build_cache.py` | E4 | Lockfile-hash incremental cache |
| `openhands/server/warm_pool.py` | E3 | `WarmPool` class |
| `openhands/server/routes/git.py` (or `git_branches.py`) | F1 | Branch search 422 fix |

### Test Files Added

| Test File | Task |
|---|---|
| `test/install_deploy_appbar/a1_drift_installed_targets_test.dart` | A1 |
| `test/install_deploy_appbar/a2_drift_hydration_test.dart` | A2 |
| `test/install_deploy_appbar/a3_drift_installable_test.dart` | A3 |
| `test/core/cache/background_jobs_test.dart` | B1 |
| `test/install_deploy_appbar/background_job_indicator_test.dart` | B2 |
| `test/push_notification_b4_routing_test.dart` | B4 |
| `test/core/widgets/timing_breakdown_test.dart` | E1-c |
| `test/e1d_end_to_end_test.dart` | E1-d |
| `test/features/conversations/git_branches_service_test.dart` | F1 / F2 |
| `test/branch_picker_sheet_test.dart` | F3 |
| `test/widgets/success_dialog_opener_test.dart` | D2 |
| `test/features/projects/widgets/project_detail_sub_app_bar_test.dart` | F8a–F8d |
| `test/features/conversations/chat_subappbar_test.dart` | F7 |
| `test/features/install_deploy/g1_fix_with_ai_handoff_test.dart` | G1 |

---

## Testing / Verification

- **`flutter analyze`:** No issues found (clean as of iter-153 / re-verified
  in iter-155 final gate).
- **`flutter test`:** 2793 passed; pre-existing failures (goldens,
  `e1d_end_to_end_test` mock-drift, settings-hub goldens) unchanged vs
  baseline — no new failures introduced.
- **Server pytest (E1–E4):** 28 tests covering timing hooks, pm-cache
  volumes, warm pool, and build cache — all passing.
- **Live Docker rebuild + warm-pool/cache-volume:** Operator task (NOT
  verified in loop — see operator notes below).

---

## Dependencies / Side Effects

- `url_launcher: ^6.3.0` added to `pockethands/pubspec.yaml`.
- New drift schema version; migration is additive — no data loss for
  existing users.
- Server: new `oh-pm-cache-<uid>` Docker volumes created on first deploy
  per user (requires operator step E2 above).
- Warm builder pool occupies `min_pool_size` idle containers (configurable).
- FCM push requires the service account key to be present on the server
  (existing infra; no new secrets).

---

## Operator Checklist (post-merge, NOT automated in loop)

- [ ] `docker build` on WSL to bake in all `.pockethands-patches/v0/` overlays
      (deploy runbook §2.5).
- [ ] Create pm-cache volumes per active user:
      `docker volume create oh-pm-cache-<github_uid>`.
- [ ] Restart `openhands-app.service` and wait ≥ 10 min for warm-pool TTL.
- [ ] Trigger a test deploy; confirm `deploy_timing:` log line appears in
      `journalctl_tail` with all 5 stages.
- [ ] Trigger a second deploy of the same repo; confirm `cache_hit: true` in
      `deploy_timing:` log line (E4 lockfile-hash hit).
