---
tags: [project-doc, pockethands, install, deploy, appbar, autopilot, background-jobs]
date: 2026-06-14
status: complete
---
# GoCode Install/Deploy App-Bar — Feature Summary

## Summary

This feature branch (homer/20260611-233958-install-deploy-appbar) implements the
Install/Deploy/AppBar trilogy for the GoCode (PocketHands) Flutter app: persistent
install detection, background-job tracking with an app-bar indicator, improved deploy
dialogs, branch/model pills in the chat sub-app-bar, a slim project-detail sub-app-bar
with Install/Open/Settings/Job-indicator actions, and the Fix-with-AI fast-path handoff.
All tasks shipped across 152+ Homer iterations.

## What Changed

### A — Install State Persistence (drift)
- `installed_targets` table in drift (account-scoped): upserts, reads, expiry.
- Buttons hydrate from drift on first frame, then revalidate from server.
- Known-repo always shows the Install/Open button (never hides it).

### B — Background Job Tracking
- `background_jobs` drift table persists in-flight deploy/build jobs across restarts.
- "Run in background" button on web + APK sheets.
- App-bar background-job `CircularProgressIndicator`; tapping re-opens the bound sheet.
- FCM push kinds: `deploy_done`, `deploy_failed`, `build_done`, `build_failed` emitted
  server-side (best-effort, never blocks the job).
- `_onPush` routing for 4 new kinds → success/error dialog bound to job_id; cold-start
  resolves via drift + `/result`.
- Foreground presenter banner on background-job completion.

### C — Dialog Simplification
- Single failure dialog (dropped intermediate Close-only card); "Fix with AI" button.
- Single success dialog with build-time breakdown (client + server timings) + Open + View live.

### D — URL Launcher
- `url_launcher` added; `defaultWebSiteOpener` promotes to external launch with clipboard
  fallback; provider seam and A2HS coach preserved.
- Success-dialog Open/View-live route through the launching opener.

### E — Deploy Speed
- Per-stage timing hooks (clone/detect/install/build/publish) in deploy pipeline.
- Structured `deploy_timing` / `build_timing` log line at end of run.
- `timings` key in deploy result JSON.
- `TimingBreakdown` widget in result dialog parses `result.timings`.
- Persistent pm-cache volume (pnpm store / npm / yarn / nuget) per user.
- Warm builder pool (min/max/ttl/reap, concurrency-safe).
- Lockfile-hash incremental build cache (exact-match reuse, never cross user/repo).

### F — Branch / Model / Slug / SubAppBars
- `/git/branches/search` 422 fixed (empty query lists; missing repo → 400).
- Branch service always sends `repository`+`provider`; chip shows real branch.
- `_BranchPickerSheet` simplified (compact auto-push line).
- Install-screen branch dropdown: defaults to project default, threads `gitRef`.
- Editable web slug field with live `/web/slug/check` + full-URL preview + `slugOverride`.
- `ModelBadge` shows real model name (after last `/`); search in switch sheet.
- Chat-screen slim sub-app-bar (`PreferredSize`) hosting branch+model pills; roof banner
  repositioned BELOW it.
- `ProjectDetailSubAppBar` widget:
  - Skeleton: slim half-height toolbar, full project name with `TextOverflow.ellipsis`.
  - Install/Open buttons wired to `apkDetectProvider`/`webDetectProvider`.
  - Settings `IconButton` + background-job `CircularProgressIndicator`.
  - Mounted in `project_detail_screen.dart` as `bottom:` slot above roof banner.

### G — Fix-with-AI Fast-Path
- Fix-with-AI handoff opens `ChatScreen` immediately (skips `LauncherScreen`).
- Warm hint shown at top; seed preloaded; send held until READY event.
- Normal new-chat flow unchanged.

## Architecture / Design Decisions

- **Drift persistence** for install state and background jobs ensures UI correctness across
  cold starts without relying solely on in-session optimistic state.
- **Best-effort FCM** push from server: wrapped in try/except; a failed push never aborts
  the deploy job itself.
- **Provider seam** for `WebSiteOpener` allows test injection without platform channels.
- **`ProjectDetailSubAppBar`** implemented as `PreferredSizeWidget` so it slots cleanly
  as `AppBar.bottom` in the Material scaffold.
- **Warm builder pool** reduces cold-start latency; pool entries are reaped on TTL to avoid
  stale containers.
- **Lockfile-hash cache** is user+repo scoped — never shares cached state across users
  (per-user isolation rule).

## Key Files

### Flutter (pockethands/lib/)
- `features/install_deploy/installed_targets_dao.dart` — drift DAO + table
- `features/install_deploy/background_jobs_provider.dart` — background jobs state
- `features/install_deploy/project_detail_sub_app_bar.dart` — slim sub-app-bar widget
- `features/install_deploy/install_screen.dart` — branch dropdown + slug field
- `features/chat/chat_screen.dart` — F7 sub-app-bar mount + G1 handoff
- `features/chat/chat_branch_chip.dart` — real branch from shared prefs
- `features/chat/model_badge.dart` — real model name after last `/`
- `services/web_site_opener.dart` — url_launcher external launch
- `widgets/success_dialog.dart` — timing breakdown + Open/View-live
- `widgets/failure_dialog.dart` — single dialog with Fix-with-AI

### Server overlays (.pockethands-patches/v0/)
- `openhands/server/web_deploy.py` — timing hooks, pm-cache volumes, warm pool
- `openhands/server/warm_pool.py` — WarmPool class
- `openhands/server/build_cache.py` — lockfile-hash incremental cache
- `openhands/server/fcm_notify.py` — best-effort FCM push helper
- `openhands/server/git_branches.py` — F1 branch search fix

### Tests
- `test/install_deploy_appbar/` — A1–A3 drift + provider widget tests
- `test/features/web_install/` — web install button states, slug, update action
- `test/push_notification_b4_routing_test.dart` — B4 push routing
- `test/install_deploy_appbar/project_detail_sub_app_bar_test.dart` — F8a–F8d
- `test/chat_screen_test.dart` — F7 sub-app-bar + G1 handoff

## Testing / Verification

- `flutter analyze`: **No issues found** (clean as of iter-153).
- `flutter test`: 2793 passed, 80 pre-existing failures (unchanged baseline — all
  pre-existing failures are in unrelated features: golden tests needing
  `--update-goldens`, `e1d_end_to_end_test` mock drift issue, settings hub goldens).
- Server pytest: all E1–E4 tests passing (28 tests covering timings, pm-cache,
  warm pool, build cache).
- Live Docker rebuild + warm-pool/cache-volume verification: operator task (NOT in loop).

## Dependencies / Side Effects

- `url_launcher: ^6.3.0` added to `pubspec.yaml`.
- New drift tables require a migration (additive, handled by `installed_targets_dao.dart`).
- `background_jobs` drift table is separate from `installed_targets`.
- Server: new `oh-pm-cache-<uid>` Docker volumes created on first deploy per user.
- Warm builder pool occupies ~N containers idle (configured by `min_pool_size`).
- FCM push requires a service account key to be present on the server (existing infra).

## Operator Notes (post-merge)

1. Run `docker build` on WSL to pick up E1–E4 server overlays.
2. Verify warm-pool is starting and `pm-cache` volumes are created on first deploy.
3. Check `journalctl_tail` for `deploy_timing:` log lines after a live deploy.
4. No database schema migration needed on the server (stateless; per-job timing is in-memory).
