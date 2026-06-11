---
tags: [project-doc, openhandapp, gocode, install, deploy, web, apk, appbar, branch, model, pwa, notifications, prd]
date: 2026-06-11
status: planned
owner-loop: Homer (autonomous, parallel worktree)
test-device: Android emulator-5554 (already logged in)
---

# GoCode — Install/Deploy Overhaul + App-Bar & Branch/Model UX (PRD)

**Codename:** `GOCODE_INSTALL_DEPLOY_APPBAR`
**Author:** Claude for Joseph
**Date:** 2026-06-11
**Target loop:** Homer (OpenAI-endpoint Ralph Wiggum loop; auto-creates its own branch)
**Status:** Ready to queue — RUN IMMEDIATELY on a fresh worktree

---

## 0. TL;DR for the runner

Six themes, all grounded by reading the ACTUAL code on 2026-06-11. The
"GROUND TRUTH — what already exists" catalog in §1 is **authoritative**:
do NOT rebuild anything listed there. Honor the HARD GATES in §12.

- **Theme A — Install button is instant & cached.** Persist deploy/install
  state on-device (drift, account-scoped) so "this repo has a live website /
  installed APK" shows the Open button INSTANTLY on revisit, then silently
  revalidates. Kill the 5s "pop-in".
- **Theme B — Background deploy/build + push notify + app-bar indicator.**
  Web deploy AND APK build can run in the background; a slim app-bar
  indicator shows progress; FCM push fires on done/error; tapping the
  notification (or the indicator) deeplinks back into the SAME dialog with
  live progress / final result / error → Send-to-AI.
- **Theme C — One unified result/error dialog** (no two stacked dialogs).
  Build failure shows the informative error + Send-to-AI in ONE dialog.
  Success shows time-to-build + Open + View Live + Send-to-background in ONE
  dialog.
- **Theme D — "Open & Install" actually opens** (url_launcher) so Chrome's
  native PWA install prompt fires (the manifest/apple-touch-icon plumbing is
  already built server-side — see §1.4). Keeps the A2HS coach as fallback.
- **Theme E — Deploy speed.** Instrument per-stage timings end-to-end +
  persistent package-manager cache (pnpm store / npm cache volume) + warm
  builder pool + lockfile-hash incremental build cache. Report REAL before/
  after numbers. (Operator does the live Docker rebuild — see §12.)
- **Theme F — Branch + App-bar UX.** (1) An Install-screen branch dropdown
  that defaults to the project default branch, writes back the shared
  per-project default on change, and feeds the AI-fix handoff. (2) Fix the
  branch chip showing literal "current" → show the real branch. (3) Fix the
  `/git/branches/search` 422. (4) Custom editable slug field with live
  availability check. (5) Model chip shows the real model name + a searchable,
  ticked switch sheet. (6) A slim **sub-app-bar** (half-height secondary
  toolbar) on BOTH the chat screen and the project detail screen — room for
  the project name + named buttons + branch + model — sitting ABOVE the
  in-flight Autopilot roof banner.

**Each deliverable ships its own widget/unit tests + a green `flutter analyze`.**

---

## 1. GROUND TRUTH — what already exists (DO NOT REBUILD)

Verified by reading code on 2026-06-11. Treat as authoritative.

### 1.1 Install button + detection
- Button widget: `pockethands/lib/features/apk_install/install_app_bar_action.dart`
  → `InstallAppBarAction` (line 45), mounted in
  `pockethands/lib/features/projects/project_detail_screen.dart:94`.
- It watches `apkDetectProvider` (`GET /api/v1/apk/detect`) AND
  `webDetectProvider` (`GET /api/v1/web/detect`); renders NOTHING unless at
  least one target is installable (`build()` lines 76–102). Until both futures
  resolve it returns `SizedBox.shrink()` → the ~5s "pop-in".
- Detect caching ALREADY EXISTS (two layers):
  - Server TTL cache per `(user,repo,provider,ref)` — `apk_build.py` `_DetectCache`
    (~line 264); web equivalent `_DETECT_TTL_SEC` in `web_deploy.py` (~285).
  - On-device **stale-while-revalidate** cache in
    `pockethands/lib/features/apk_install/detect_cache_store.dart`
    (`PrefsDetectCacheStore` = SharedPreferences; keys
    `apk_detect|<repo>|<provider>|<ref>`). Providers return cached value
    instantly then revalidate (`apk_detect_service.dart:253`,
    `web_detect_service.dart:310`).
- The monorepo "Which app to install?" dialog: `_pickCandidate`
  (`install_app_bar_action.dart:478`) / `_pickWebCandidate` (503). Candidates
  from `ApkDetectResult.candidates` / `WebDetectResult.candidates`.

### 1.2 Deploy / build flow
- Web: `POST /api/v1/web/deploy` → `GET /web/deploy/:id/stream` (SSE) →
  `/web/deploy/:id/result` (`web_build_service.dart` 242/295/318;
  `WebDeployStage` enum at 27). Server job is ASYNC
  (`asyncio.ensure_future(_run_deploy(...))` ~`web_deploy.py:452`), bounded by
  `_MAX_CONCURRENT_DEPLOYS` (~236) + per-user 1-in-flight → HTTP 429
  `deploy_in_flight` (386–393). SSE is a VIEW of an already-running job;
  `/result` is pollable later.
- APK: `POST /api/v1/apk/build` (`apk_build.py:315`), SSE `/build/:id/stream`
  (400), `/build/:id/result` (412), streamed `/build/:id/apk` (420).
- "Live in 665s" headline = CLIENT-side `Stopwatch` in the sheet
  (`web_build_sheet.dart` 113–118, label at 385); server ALSO returns per-stage
  `timingsMs` → `WebDeployResult.timingsMs`/`totalServerMs`
  (`web_build_service.dart` 151–165) but it isn't the headline yet.
- **Client sheets are BLOCKING:** `WebBuildSheet.show` / `ApkBuildSheet.show`
  are `isDismissible:false, enableDrag:false` (web 82–84, apk 81–83). There is
  NO background+notify wiring for deploys today.

### 1.3 FCM / push infra (reuse, don't rebuild)
- Server `/.pockethands-patches/v0/openhands/server/push/notify_routes.py`:
  `POST /api/v1/notify/send`; the five existing kinds are
  `finished, error, awaiting_input, loop_completed, loop_halted` (line 142).
  Pairing at `/notify/keys`, `/notify/launch`; auth via `gck_` key (NOT JWT).
- Client: `firebase_push_notification_service.dart`,
  `push_notification_service.dart` (`_onPush` routing),
  `foreground_push_presenter.dart`.
- This is WIRED to IDE/Autopilot loop completion, NOT to web/APK deploys —
  that wiring is THIS PRD (Theme B).

### 1.4 PWA / Add-to-Home-Screen (BUILT — do not rebuild)
- Server `openhands/server/routes/web_pwa.py` + `web_host.py` inject
  `manifest.webmanifest`, `apple-touch-icon`, `apple/mobile-web-app-capable`,
  theme-color into the served `index.html`; serve `/_pwa/icon.svg` fallback;
  PREFER the bundle's own favicon. (Test report
  `docs/test-reports/2026-06-07-web-deploy-e2e/pwa.md`.) So opening the live
  URL in Chrome makes the native "Install app" prompt fire and the home-screen
  icon becomes the site favicon. **The ONLY gap is the app opener.**
- The opener `web_opener.dart` `defaultWebSiteOpener` (33–40) currently just
  copies the URL to clipboard — `url_launcher` was DELIBERATELY deferred to a
  single swappable provider (`webSiteOpenerProvider`, line 43). Theme D
  promotes it.

### 1.5 Slug / domain
- Slug derived from repo name (`web_detect_flow.suggest_slug` 157; `slugify`
  148, `SLUG_MAX_LEN=30`). Public URL `web_build_flow.site_url(slug)` =
  `https://{slug}.{POCKETHANDS_WEB_BASE_DOMAIN|jeltechsolutions.com}`.
- Collision handling EXISTS: `web_registry.WebRegistry.allocate_slug` (243) —
  same user re-deploy keeps slug; different owner auto-suffixes `-a4f`;
  `RESERVED_SLUGS` denylist. Records at `<root>/<user_id>/<slug>.json` (userId
  is the DIR, never the public hostname).
- Availability endpoint EXISTS: `GET /api/v1/web/slug/check`
  (`web_deploy.py:558`) → `{slug, available, reason?, suggestion?}`. **No
  Flutter UI uses it yet** — Theme F adds the editable field.

### 1.6 Failure dialogs + Send-to-AI
- TWO surfaces today: (a) in-sheet `_failureBody` with a Close button
  (`apk_build_sheet.dart:498` key `apk-build-close-button`; web
  `web_build_sheet.dart:415`), THEN (b) a separate `showApkErrorDialog`
  /`showWebErrorDialog` AlertDialog (`apk_error_dialog.dart:126`,
  `web_error_dialog.dart:124`) with Close + "Send to AI"
  (`apk-send-to-ai-button`).
- "Send to AI" → `sendApkErrorToAi`/`sendWebErrorToAi` builds a seed
  (`buildApkErrorSeed`/`buildWebErrorSeed`, log tail capped 6000 chars),
  stages `pendingIdeSeedProvider`, `router.pushNamed(NewChatScreen.routeName)`.
- `new_chat_screen.dart` `initState` ALREADY preloads the seed into the
  composer (478–490) and shows "Warming up your sandbox…" (`_Launcher` ~974),
  but requires tapping "Open chat" (`new-chat-open` ~984 → `_openChat` 584) to
  reach `ChatScreen`. First send is held until sandbox READY
  (`NewChatHandoff.initialMessage`).

### 1.7 Branch picker + chat app bar + the 422
- Chat app bar assembled in `chat_screen.dart` (AppBar line 1151, actions
  1186–1220): `ChatBranchChip` (the "current" chip), `ModelBadge`,
  `AutopilotAppBarAction`, `ChatOverflowMenu`.
- `ChatBranchChip` (`chat_branch_chip.dart`): label logic lines 124–128 returns
  literal `'current'` when no per-repo override set (it does NOT resolve the
  real checked-out branch). Bottom sheet `_BranchPickerSheet` (305–526).
- 422 root cause: `git_branches_service.dart` `search()` (55–110) calls
  `GET /api/v1/git/branches/search` but CONDITIONALLY OMITS `repository` (70)
  and `provider` (71) when blank; the chip passes `repoFullName ?? ''`. Server
  overlay `.pockethands-patches/v0/openhands/app_server/git/git_router.py`
  `search_branches` (210–296) declares `provider, repository, query` all
  REQUIRED no-default → FastAPI 422 "field required" when any is omitted.
- `ModelBadge` (`model_badge.dart`): shows the PROFILE NAME
  (`s.currentProfileName ?? 'Model'`, line 280) — NOT the model string. Switch
  sheet `_ProfilesSheet` (318–533) DOES tick the current (`check_circle` +
  "Currently using", stars the global default) but has NO search field; the
  model string is only a subtitle (446–452).

### 1.8 Autopilot roof banner (IN-FLIGHT — do not touch internals)
- `AutopilotRoofBanner` (`autopilot_roof_banner.dart`) mounted in
  `chat_screen.dart` 1228–1232 as the FIRST body child under the AppBar,
  gated on `loopActive`. It is being actively built/extended in the
  `homer-20260611-093544-sync-autopilot` worktree (tasks D4.x:
  collapsed/expanded, branch in banner, tokens). **THIS PRD must NOT modify
  the banner's internals — only ensure the new sub-app-bar sits ABOVE it.**

### 1.9 Reusable sub-toolbar patterns
- `AppBar.bottom: PreferredSize` already used for 2px progress bars in
  `ralph_queue_screen.dart` (380), `active_runs_screen.dart` (270),
  `ralph_dashboard_screen.dart` (289), `ralph_archives_screen.dart` (157).
  This is the cleanest hook for a real secondary toolbar.
- `GitBar`/`GitBarHost` (`git_bar.dart`/`git_bar_host.dart`) — an existing
  in-body collapsible toolbar that collapses on typing (`composerActiveProvider`).

---

## 2. THEME A — Install button instant + on-device deploy/install cache

**Problem (user #1, #2e):** The Install/Open button takes ~5s to appear after
the project loads, and leaving + returning to a project loses the Open button
until `/web/sites` re-resolves. Deploy/install state is NOT persisted on-device
(only detect *installability* is, via SharedPreferences). A reinstall + relogin
should still remember "this repo has a hosted site / installed app for this
user".

### A1 (dart): Persist deploy/install state in drift (account-scoped)
- Add a drift table `installed_targets` (account-scoped, same pattern as the
  offline cache `cache_conversations`): columns `account_key`, `repo_full_name`,
  `target` (`web`|`apk`), `slug` (nullable), `url` (nullable),
  `package_id` (nullable, apk), `last_deployed_at`, `expires_at` (nullable),
  `status` (`live`|`expired`|`building`). Migration is ADDITIVE (bump
  schemaVersion, follow the existing offline-cache migration pattern; do NOT
  drop/recreate).
- Write-through: on a successful web deploy (`onWebInstall` success) and a
  successful APK install, upsert the row. On detect/`/web/sites`/apk-installed
  revalidation, reconcile (update/expire/delete) the row.
- **Acceptance:** unit tests — upsert/read/expire round-trip; account isolation
  (account B never reads account A's rows); legacy DB (no table) migrates
  cleanly; expired row → `expired` not `live`.

### A2 (dart): Button hydrates from drift FIRST, then revalidates
- `webInstallStateProvider` / the multi-target button read the drift row
  SYNCHRONOUSLY on build (via a fast cached provider) so Open/Install shows
  INSTANTLY on screen mount — BEFORE `/web/sites` and `/web/detect` resolve.
- Then kick the existing network revalidation in the background; reconcile the
  drift row + flip the button if reality differs (e.g. site expired/torn down).
- Remove the dependency on the in-session `webInstalledUrlOptimisticProvider`
  being the ONLY source on revisit (the documented race at
  `web_build_service.dart:428–430`).
- **Acceptance:** widget tests — with a seeded drift `live` row, the Open button
  is present on first frame (pump once, no settle) with NO network call
  resolved; if revalidation returns "expired", the button flips to Install +
  the row is marked expired; APK path mirrors with a seeded apk row.

### A3 (dart): Eliminate the detect "pop-in" for known-installable repos
- When a drift row exists for the repo, treat the repo as installable
  immediately (show the correct button) instead of waiting on `apk/web detect`.
  Detect still runs to surface NEW targets / monorepo candidates, but it never
  HIDES a button we already know exists.
- For repos with NO drift row, keep the existing detect-cache behavior but
  ensure the SharedPreferences detect cache is consulted on the very first
  frame (it already is — confirm no regression).
- **Acceptance:** widget test — known repo (drift row present) shows the button
  on first frame even with both detect providers still loading; unknown repo
  falls back to detect-cache then network (existing behavior, regression test).

### A4 (server, optional-if-cheap): `/web/sites` + `/apk/installed` fast path
- Confirm `GET /api/v1/web/sites` returns quickly (registry JSON read). If the
  per-user list scan is slow, add a tiny per-user index file. (Likely already
  fast — only do this if instrumentation in Theme E shows it's a bottleneck.)
- **Acceptance:** pytest — `/web/sites` returns the user's live sites; ISOLATION
  (user B can't see user A's sites); expired sites flagged not omitted silently.

---

## 3. THEME B — Background deploy/build + push notify + app-bar indicator

**Problem (user #2a, #3b):** Deploys take 650s and pin the user to a blocking
modal. Both web deploy and APK build must offer "run in background, notify when
done/errored", show an app-bar indicator while running, and deeplink back into
the same dialog on tap (notification OR indicator). Errors deeplink straight to
the error + Send-to-AI; success shows the full result.

### B1 (dart): "Send to background" affordance on both build sheets
- Add a **"Run in background"** button to `web_build_sheet.dart` AND
  `apk_build_sheet.dart` (visible while the job is in-flight; key
  `build-sheet-background-button`). Tapping it dismisses the sheet but the
  server job keeps running (server is already async — §1.2). The deploy/build
  id + repo + target is stashed in a new `backgroundJobsProvider` (account
  scoped; persist to drift `background_jobs` so it survives app restart).
- The success dialog (Theme C) ALSO offers "View live" so users who DON'T want
  background can still finish inline.
- **Acceptance:** widget test — tapping "Run in background" pops the sheet,
  registers the job id in `backgroundJobsProvider`, and the job row persists.

### B2 (dart): Slim app-bar progress indicator while a job runs
- A small animated indicator in the app bar (reuse the slim sub-app-bar from
  Theme F, or `AppBar.bottom: PreferredSize` LinearProgressIndicator pattern,
  §1.9) shows whenever ≥1 background build job is running for the current repo/
  user; key `background-job-appbar-indicator`. Tapping it RE-OPENS the same
  build sheet/dialog showing CURRENT progress (re-attach to the SSE stream via
  the stored job id; if the stream ended, fetch `/result`).
- Indicator must coexist with (sit ABOVE / separate from) the Autopilot roof
  banner — do not collide (§1.8).
- **Acceptance:** widget test — with a running background job, the indicator
  shows; tapping it re-opens the sheet bound to the stored job id and resumes
  streaming; with no job, no indicator.

### B3 (server): Emit FCM push on deploy/build terminal state
- In `web_deploy.py` `_run_deploy` and `apk_build.py` build job: on terminal
  `ready`/`error`, POST to the existing notify pipeline (reuse the `gck_` key
  path, NOT JWT) with NEW push kinds `deploy_done` / `deploy_failed` /
  `build_done` / `build_failed`. Payload carries `repo`, `target`, `slug`/`url`
  (on success), `error_kind`/`stage` (on failure), `job_id`, and a deeplink
  hint. Failed POST must NEVER block/raise inside the job (best-effort).
- Extend the allowed-kinds set in `notify_routes.py` (line 142) to include the
  four new kinds.
- **Acceptance:** pytest — on a fake ready job a `deploy_done` notify is
  composed + posted with correct payload; on error a `deploy_failed`; a failing
  notify POST does NOT fail the deploy job; user-scoping/auth intact; ISOLATION
  (notify keyed to the deploying user only).

### B4 (dart): Notification routing deeplinks into the SAME dialog
- Extend `push_notification_service.dart` `_onPush` routing: `deploy_done`/
  `build_done` → open the project + the success result dialog (Theme C) bound to
  the `job_id`; `deploy_failed`/`build_failed` → open the project + the unified
  error dialog (Theme C) with the error + Send-to-AI ready. If the app was
  killed, cold-start route to the project then auto-open the dialog from the
  stored `background_jobs` row + `/result`.
- **Acceptance:** unit/widget tests per kind — `deploy_done` push routes to the
  success dialog with the right url/time; `deploy_failed` routes to the error
  dialog with Send-to-AI; cold-start path resolves from drift + `/result`.

### B5 (dart): Foreground in-app banner when a background job finishes
- If the app is foregrounded when a job completes, show the in-app
  `foreground_push_presenter` banner ("Your site is live" / "Build failed —
  fix?") that on-tap opens the same dialog. (Reuse the existing presenter.)
- **Acceptance:** widget test — completing a foreground background job shows the
  presenter banner whose tap opens the correct dialog.

---

## 4. THEME C — One unified result/error dialog (no double dialogs)

**Problem (user #2a, #3a):** Today a build failure shows an in-sheet Close card
FIRST, then a SEPARATE error+Send-to-AI dialog. And success splits "time + close"
from "open now". The user wants ONE dialog each.

### C1 (dart): Single failure dialog (replace the two-step)
- When a build fails, the sheet should transition DIRECTLY to the informative
  error dialog (error summary + stage + hint + log tail expander + **Send to
  AI** + Close) WITHOUT the intermediate Close-only `_failureBody`. Either: (a)
  render the error content inline in the sheet's failure state and drop the
  second AlertDialog, OR (b) skip the in-sheet failure card and immediately show
  `showApkErrorDialog`/`showWebErrorDialog`. Pick (a) for fewest moving parts;
  keep keys `apk-error-dialog`/`web-error-dialog`, `apk-send-to-ai-button`.
- Rename the AI button label to **"Fix with AI"** (icon stays
  `Icons.auto_fix_high`) per the user; keep the widget key stable.
- Infra/operator error kinds (`kApkInfraErrorKinds`/`kWebInfraErrorKinds`,
  incl. `needs_container_mode`) stay NON-AI-fixable (show a plain explanation,
  no Send-to-AI) — unchanged gate.
- **Acceptance:** widget tests — a fixable failure shows EXACTLY ONE dialog with
  the error + "Fix with AI" (no intermediate close-only card); an infra failure
  shows one dialog with no AI button; the seed handoff still fires on tap.

### C2 (dart): Single success dialog
- On success show ONE dialog containing: the headline **time-to-build-and-
  publish** (use the client stopwatch AND, when present, the server
  `totalServerMs`/per-stage `timingsMs` from §1.2 — show "Built + published in
  Xs"), the live URL, **Open** (Theme D launches it), **View live** (same),
  **Run in background** is N/A here (job already done), and a Close. No separate
  "open now" second step.
- For APK success: time-to-build + Install/Open (download+install) in one
  dialog.
- **Acceptance:** widget tests — web success dialog shows the build time + Open
  + live URL in ONE dialog; APK success shows time + install affordance in ONE
  dialog.

---

## 5. THEME D — "Open & Install" actually opens (PWA install fires)

**Problem (user #2b):** "Open & Install" only copies the URL to clipboard. The
PWA manifest + apple-touch-icon plumbing is ALREADY built server-side (§1.4), so
the only missing piece is actually opening the URL in the external browser, where
Chrome's native "Install app" prompt fires and the home-screen icon becomes the
site favicon.

### D1 (deps + dart): Promote the opener to a real launch
- Add `url_launcher` to `pockethands/pubspec.yaml` (latest stable; use the
  package manager, do not hand-pick a version).
- Replace `defaultWebSiteOpener` (`web_opener.dart:33`) so it
  `launchUrl(uri, mode: LaunchMode.externalApplication)` (external browser so
  Chrome's PWA install prompt can fire). On launch failure, fall back to the
  existing clipboard-copy + SnackBar (keep the provider seam
  `webSiteOpenerProvider` so tests inject a fake recorder).
- Keep `showAddToHomeScreenCoach` as the explanatory fallback (favicon preview +
  per-platform A2HS steps) — Android copy stays "Open & Install", iOS "Open in
  Safari".
- iOS: open in Safari (external) so the Share → Add to Home Screen flow works;
  do NOT attempt programmatic install on iOS (not possible — see
  `docs/POCKETHANDS_IOS_INSTALL_RESEARCH_PRD_2026-06-07.md`).
- **Acceptance:** widget test — tapping "Open & Install" invokes the opener with
  the exact live URL + `externalApplication` mode (via injected fake); on opener
  failure the clipboard fallback + SnackBar fire. `flutter analyze` clean with
  the new dep.

### D2 (dart): Wire the success dialog Open buttons through D1
- The Theme C success dialog "Open" / "View live" both route through
  `webSiteOpenerProvider` so they actually launch. The A2HS coach is reachable
  from a secondary "How to add to home screen" link.
- **Acceptance:** widget test — success-dialog Open invokes the launching
  opener.

---

## 6. THEME E — Deploy speed: instrument + cache + warm pool + incremental

**Problem (user #2c):** 650s deploy is too slow. Do EVERYTHING now (operator
confirmed): instrument per-stage timings, add a persistent package-manager
cache, a warm builder pool, and lockfile-hash incremental build caching. Report
REAL before/after numbers. The bottleneck is almost certainly per-deploy
`npm/pnpm/yarn install` + a cold framework build inside a fresh disposable
container with no cache (see `docs/test-reports/2026-06-07-web-deploy-e2e/builder.md`
— the builder image is `web-builder:v1`, Node 22 + pnpm/yarn + .NET 8).

> NOTE on the WARM SANDBOX PATTERN: there is an existing warm-pool concept for
> chat sandboxes — `pockethands/docs/WARM_SANDBOX_POOL.md`. Reuse its design
> language/lifecycle ideas where sensible for the builder warm pool, but the
> builder pool is a SEPARATE pool (build containers, not chat sandboxes).

### E1 (server): Per-stage timing instrumentation end-to-end
- In `web_deploy.py`/`web_build_flow.py` (and `apk_build.py`) record wall-clock
  for each stage: `clone`, `detect`, `install` (pm install), `build`,
  `publish`. Persist into the existing `timingsMs` map AND log a single
  structured line per deploy (`DEPLOY_TIMINGS repo=… slug=… clone=… install=…
  build=… publish=… total=…`) so we can read it from `journalctl_tail` host
  diagnostics.
- Surface the per-stage breakdown in the result JSON (already partially there)
  AND in the success dialog (Theme C2) as an expandable "Build breakdown".
- **Acceptance:** pytest — a deploy populates all five stage timings; the
  structured log line is emitted; `WebDeployResult.timingsMs` round-trips each
  stage; the success dialog renders the breakdown.

### E2 (server + builds): Persistent package-manager cache volume
- Mount a persistent, per-package-manager cache into the build container:
  pnpm store (`PNPM_STORE_DIR`), npm cache (`npm_config_cache`), yarn cache,
  and (if .NET) NuGet `~/.nuget/packages`. Back it with a host volume shared
  across builds (read-write, but namespaced so a malicious repo can't poison
  another user — key the cache dir by package-manager, content-addressed stores
  are inherently safe; for npm/yarn use a per-USER cache dir to be safe).
- Document the volume + the `docker run -v` change in
  `pockethands/builds/web-builder/README.md` (and apk-builder if applicable).
  The actual image/compose change is an OVERLAY/build-config edit; the LIVE
  Docker rebuild is operator-run (§12) — the loop ships the config + tests, not
  the live rebuild.
- **Acceptance:** pytest/unit on the build-invocation builder — the deploy
  command includes the cache env + mounts; a unit test asserts the `docker run`
  argv contains the cache volume + env for each package manager; isolation note
  documented (per-user mutable caches).

### E3 (server): Warm builder pool
- Maintain a small pool of pre-warmed build containers (image already pulled,
  base layers hot, cache volume attached) so a deploy doesn't pay cold container
  start + cold cache. Reuse the lifecycle ideas from `WARM_SANDBOX_POOL.md`
  (min-idle, max, TTL, reap). A deploy grabs a warm container; the pool refills
  in the background.
- Config via env (`POCKETHANDS_WEB_BUILDER_POOL_MIN`, `_MAX`, `_TTL_SEC`).
- **Acceptance:** pytest — pool acquire returns a warm container when available
  + falls back to cold-start when empty; pool refills after acquire; reaper
  evicts idle-past-TTL; concurrency-safe (no double-hand-out).

### E4 (server): Lockfile-hash incremental build cache
- Compute a cache key from `(repo, module_dir, lockfile hash, builder image
  tag)`. If a prior build's `node_modules`/build artifacts for that exact key
  exist, reuse them (skip `install` and/or reuse the warm dep tree). Invalidate
  on lockfile change.
- Keep correctness first: only reuse when the lockfile hash matches EXACTLY;
  never reuse across repos/users.
- **Acceptance:** pytest — same lockfile hash → install stage skipped/short-
  circuited; changed lockfile → full install; cache key never collides across
  users/repos (isolation test).

### E5 (verification): Report REAL before/after numbers
- After E1–E4, run a real deploy of a representative repo twice (cold, then
  warm) and record the per-stage + total timings in a test report
  `docs/test-reports/<date>-deploy-speed/` with the structured log lines. Be
  HONEST: if a stage can't be sped up in-loop (needs the operator's live
  rebuild), say so and give the one-liner to verify post-rebuild.
- **Acceptance:** the report exists with before/after totals + per-stage deltas;
  honest about operator-blocked legs.

---

## 7. THEME F — Branch + slug + model + app-bar UX

### F0 — Shared per-project default branch (the source of truth)
There is ONE shared per-project default branch (the same value the chat branch
chip / auto-push reads from Notify settings `auto_push.default_branch`). Install,
the chat chip, and the AI-fix handoff all READ and WRITE this single value. When
no default is set, fall back to the branch that was LAST COMMITTED on (most
recent commit's branch) — derive server-side; if that can't be determined, fall
back to the repo's default branch (`HEAD`).

### F1 (server): Fix the `/git/branches/search` 422
- `git_router.py` `search_branches` (210–296): make `query` default to `''`
  (list all when empty) and make `provider` default to `github` and
  `repository` REQUIRED but with a clear 400 (not 422) if truly absent. The
  REAL fix is the client (F2) always sending `repository`+`provider`, but the
  server should also degrade gracefully: empty `query` ⇒ return the first N
  branches; missing `provider` ⇒ assume `github`.
- **Acceptance:** pytest — empty `query` returns branches (no 422); missing
  `provider` defaults to github; missing `repository` returns a 400 with a clear
  message; existing valid calls unchanged.

### F2 (dart): Branch chip shows the REAL branch + always sends repo/provider
- `git_branches_service.search()` (`git_branches_service.dart:69–81`): ALWAYS
  send `repository` and `provider` (resolve them from the conversation's repo
  identity; if `repoFullName` is null, resolve it from the conversation's
  `selected_repository` before calling — do not send `''`). This kills the 422
  at the source.
- `ChatBranchChip` label (`chat_branch_chip.dart:124–128`): when no explicit
  override, resolve and show the ACTUAL current branch name (e.g. `dev`) instead
  of the literal word `current`. Resolve from the shared default (F0) → else the
  conversation's checked-out branch (server-derivable) → else show `current` ONLY
  as a last resort.
- **Acceptance:** widget tests — chip shows `dev` when the default/checked-out
  branch is dev; tapping never 422s (service always sends repo+provider); the
  picker lists branches; selecting one writes back the shared default (F0).

### F3 (dart): Clean up the branch picker sheet
- `_BranchPickerSheet` (`chat_branch_chip.dart:305–526`) is too busy. Simplify:
  keep the search-or-type field + "Use current branch" + the branch list with a
  check on the active branch; demote the long "Auto-push is OFF…" explainer to a
  single compact line (or a small info icon → tooltip). Remove redundant copy.
  Keep keys `chat-branch-search-field`, `chat-branch-use-current`,
  `chat-branch-error`.
- **Acceptance:** widget test — the sheet renders the simplified layout; search
  + select + free-text-type all still work; no 422 path reachable from a valid
  conversation.

### F4 (dart): Install-screen branch dropdown (defaults + write-back + handoff)
- Add a branch selector to the Install flow (in the build sheet header AND/or on
  the project detail sub-app-bar near the Install button; key
  `install-branch-dropdown`). It DEFAULTS to the shared per-project default
  branch (F0). Changing it: (a) builds from that branch (thread the existing
  `gitRef` plumbing — `InstallAppBarAction.gitRef` is already wired end-to-end,
  just unset today, §1.7/G), and (b) WRITES BACK the shared default (F0) so next
  install remembers it.
- The selected branch is passed to the AI-fix handoff: when a build fails and
  the user taps "Fix with AI", the NewChat is created on the SAME selected
  branch (preload the branch into the new-chat branch picker, which the user can
  still override — `showNewChatBranchPicker` already exists,
  `new_chat_screen.dart:698`). The seed prompt is already preloaded (§1.6).
- Make it OBVIOUS which branch is being installed from (label the dropdown with
  the branch name + a `call_split` icon).
- **Acceptance:** widget tests — dropdown defaults to the project default;
  changing it threads `gitRef` into the deploy/build call AND persists the
  shared default; on failure, "Fix with AI" creates the NewChat with the
  selected branch preloaded (overridable); detect/build use the selected ref.

### F5 (dart): Editable slug field with live availability (custom domain UX)
- On the WEB deploy sheet, add an editable slug field (key `web-slug-field`)
  pre-filled with the server's `slugSuggestion`. Debounced live check via
  `GET /api/v1/web/slug/check` → show available/taken + the suggested
  alternative; show the resulting full URL (`https://<slug>.<base>`) clearly.
- On deploy, pass the chosen slug as `slugOverride` (the plumbing exists —
  `onWebInstall` already accepts `slug: slugOverride ?? detect.slugSuggestion`,
  `install_app_bar_action.dart:367`). Server collision handling stays as-is
  (same user keeps their slug; reserved → 409; different owner → auto-suffix).
  Do NOT append userId to the public hostname (the registry already isolates by
  user dir; the public slug stays clean unless the user picks a taken one).
- **Acceptance:** widget tests — field pre-fills with the suggestion; typing a
  taken slug shows "taken" + suggestion via the check endpoint (faked); the full
  URL preview updates live; deploy passes the chosen slug as override.

### F6 (dart): Model chip shows the real model name + searchable, ticked sheet
- `ModelBadge` (`model_badge.dart:280`): show the real model name — substring
  after the LAST `/` of the profile's model string (e.g.
  `openai/cp/claude-opus-4-7` → `claude-opus-4-7`), truncated to fit; fall back
  to the profile name if no model string. Keep "Model" only while loading.
- `_ProfilesSheet` (318–533): add a search field (key `model-sheet-search`) that
  filters by profile name AND model string (helps users with many LLMs). KEEP
  the existing current-selection tick (`check_circle` + "Currently using") and
  the global-default star — make sure the tick is unmistakable.
- **Acceptance:** widget tests — chip shows `claude-opus-4-7` for that profile;
  the sheet search filters the list; the currently-selected profile is ticked;
  selecting switches the profile (existing endpoint).

### F7 (dart): Slim sub-app-bar (half-height secondary toolbar) — chat screen
- Add a slim secondary toolbar (≈ half a normal AppBar height) directly UNDER
  the main AppBar on the chat screen, via `AppBar.bottom: PreferredSize`
  (pattern §1.9). It hosts the branch chip (F2, now with a real name +
  optional text label) and the model chip (F6, now with the real model name) as
  NAMED pills — freeing the top AppBar for the conversation TITLE (less
  cluttered). Key `chat-subappbar`.
- The Autopilot roof banner (§1.8) must sit BELOW this sub-app-bar — adjust ONLY
  its vertical position (it currently mounts as the first body child); do NOT
  modify its internals (another worktree owns those). If the roof banner is
  active, the order top→down is: AppBar → sub-app-bar → roof banner →
  messages → composer.
- **Acceptance:** widget tests — the sub-app-bar renders the branch + model
  pills with text labels; the title is no longer clipped by the chips; with the
  roof banner active, the banner appears below the sub-app-bar (golden/position
  assertion); keyboard toggling doesn't break layout.

### F8 (dart): Slim sub-app-bar — project detail screen
- Same slim secondary toolbar on `project_detail_screen.dart` (key
  `project-subappbar`). Move Install/Open + the settings (sliders) action into
  NAMED buttons on this sub-app-bar so the top AppBar shows the full project
  name unclipped. The background-job indicator (B2) lives here too.
- **Acceptance:** widget tests — project name is fully visible (not ellipsized
  by actions); Install/Open + settings render as named buttons on the
  sub-app-bar; background-job indicator shows when a job runs.

---

## 8. THEME G — AI-fix handoff: skip the launcher page (user #3c)

**Problem:** "Fix with AI" pops `NewChatScreen` showing "Warming up your
sandbox…" and requires tapping "Open chat". Treat it like a normal chat: open
the ChatScreen IMMEDIATELY, show the warming progress at the TOP of the chat
page (as normal chats already do), preload the fix prompt into the composer, and
hold the first send until the sandbox is READY.

### G1 (dart): Auto-advance to ChatScreen, warm at the top
- When the AI-fix handoff (or any seeded NewChat from Send-to-AI) runs, skip the
  intermediate `_Launcher` "Open chat" tap: push/replace straight to
  `ChatScreen` with the warming state surfaced at the top of the chat (reuse the
  existing in-chat warm indicator). The seed prompt is preloaded into the
  composer (already happens, §1.6); the first send queues until READY (already
  happens via `NewChatHandoff.initialMessage` — confirm it still holds).
- This applies to the Fix-with-AI path specifically; confirm it doesn't regress
  the normal "create a new chat" UX (if the normal path intentionally shows the
  launcher, gate the auto-advance to the seeded/handoff case).
- **Acceptance:** widget tests — Fix-with-AI opens ChatScreen directly (no
  "Open chat" tap needed), warm progress shows at the top, the seed is in the
  composer, send is held until READY then fires; normal new-chat path unchanged.

---

## 9. The user's CSP / `supabaseUrl is required` error (user #2 question)

The error the user saw in the deployed portal:
```
content.js:33 Executing inline script violates ... Content Security Policy ...
index-Bsw65dME.js:226 Uncaught Error: supabaseUrl is required.
```
**Diagnosis (no code change required for this — it is NOT our bug):**
- `content.js` + the CSP `inline-speculation-rules` + `chrome-extension://…`
  comes from a BROWSER EXTENSION injecting into the page, not from our host or
  the app — it's noise.
- `supabaseUrl is required` is the **user's own app** failing at runtime because
  its build expected a `VITE_SUPABASE_URL` (or similar) env var that wasn't
  provided at build time. Our builder builds with the repo's committed config;
  it does not inject the user's secret env. This is expected for an app that
  needs runtime/build env vars.
- **What we COULD add later (out of scope here, note only):** a per-deploy
  "environment variables" field so the user can supply build-time env (like
  Vercel's env UI). Capture as a FUTURE PRD; do NOT build it in this loop.
- **Answer to "should I test a smaller no-auth site?":** yes — a static/no-auth
  site is the right smoke test for the deploy+PWA+Open path. The Supabase error
  is app-specific, not a platform failure.

---

## 10. Isolation & multi-user invariants (HARD)

Per AGENTS.md rule 3, per-user isolation is non-negotiable. Every server change
MUST be user-scoped and tested for isolation:
- `installed_targets` / `background_jobs` drift tables are ACCOUNT-scoped on
  device; account B never reads account A's rows.
- New notify kinds are keyed to the deploying user's `gck_` key only.
- The package-manager cache + incremental build cache MUST NOT leak artifacts
  across users/repos (content-addressed stores are safe; per-user dirs for
  mutable npm/yarn caches; cache key includes repo+user).
- `/web/sites`, `/web/slug/check`, `/git/branches/search` stay user-scoped.

---

## 11. Test strategy

- **Flutter:** widget/unit tests per deliverable (keys listed above). Full
  `flutter analyze` = "No issues found!". `flutter test` = no NEW failures vs
  baseline (~28 pre-existing flaky allowed, same baseline the sync-autopilot
  PRD uses).
- **Server (overlay .py):** pytest for every endpoint/behavior, including
  isolation tests. New overlays live under `.pockethands-patches/v0/` and are
  COMMITTED; the live Docker rebuild is operator-run (§12).
- **TS (if touched):** none expected in this PRD.
- Confirm prior shipped UX still holds: detect caching, the multi-target
  Install picker, the Autopilot roof banner (do not break the sync-autopilot
  worktree's contract), chat-bottom scroll, queued banner.

---

## 12. HARD GATES (read before each task)

1. **Do NOT rebuild anything in §1 GROUND TRUTH.** Extend, don't re-architect.
2. **Do NOT modify the Autopilot roof banner internals** — another worktree
   (`homer-20260611-093544-sync-autopilot`) owns `autopilot_roof_banner.dart`
   and the D4.x tasks. You may ONLY change its vertical POSITION (mount it below
   the new sub-app-bar). Coordinate by reading, not editing, its file.
3. **Overlay Python is authored in git under `.pockethands-patches/v0/…`** and
   baked at image build (runbook §2.5). The loop commits overlay + tests; the
   LIVE Docker rebuild + warm-pool/cache-volume wiring is OPERATOR-verified, NOT
   done in the loop. Mark such legs BLOCKED-ON-OPERATOR with the exact verify
   one-liner.
4. **Commit before any branch switch / queue advance** (AGENTS.md rule 5).
5. **`url_launcher`** is a NEW dependency — add via the package manager, run
   `flutter pub get`, keep `flutter analyze` clean. This is the ONE intentional
   exception to "no new deps".
6. **Isolation tests are mandatory** for every server change (§10).
7. Per-deliverable: green analyze + tests BEFORE checking the box.

---

## 13. Out of scope (FUTURE PRDs — do not build now)

- Per-deploy build-time ENV VAR injection (the Supabase fix) — §9.
- iOS native install (ad-hoc/TestFlight) — see
  `docs/POCKETHANDS_IOS_INSTALL_RESEARCH_PRD_2026-06-07.md`.
- Merging Autopilot status INTO the sub-app-bar (kept as a separate banner row
  below it per the operator's decision).

---

## 14. Tracker task list (ordered; loop checks the FIRST unchecked box)

> Each task is independently verifiable (tests + lint green per task). Read
> §1 GROUND TRUTH + §12 HARD GATES before each.

<!-- TASKS_START -->
- [ ] A1 (dart): drift `installed_targets` table (account-scoped) + additive migration; upsert/read/expire; unit tests incl. isolation + legacy-DB migrate + expired-not-live. (PRD §2.A1)
- [ ] A2 (dart): button hydrates from drift FIRST then revalidates; remove sole reliance on in-session optimistic provider; widget tests (Open present on first frame from drift; flips to Install on expired revalidate; apk mirror). (PRD §2.A2)
- [ ] A3 (dart): drift row ⇒ repo treated installable immediately (detect never HIDES a known button); widget tests known vs unknown repo. (PRD §2.A3)
- [ ] B3 (server): emit FCM `deploy_done/deploy_failed/build_done/build_failed` from deploy/build terminal state (best-effort, never block job); extend notify kinds; pytest incl. failing-POST-no-throw + isolation. (PRD §3.B3)
- [ ] B1 (dart): "Run in background" button on web + apk sheets; `backgroundJobsProvider` + drift `background_jobs` persistence; widget test. (PRD §3.B1)
- [ ] B2 (dart): app-bar background-job indicator; tap re-opens sheet bound to job id + resumes SSE / fetches /result; widget test. (PRD §3.B2)
- [ ] B4 (dart): `_onPush` routing for the 4 new kinds → success/error dialog bound to job_id; cold-start resolves from drift + /result; unit/widget tests per kind. (PRD §3.B4)
- [ ] B5 (dart): foreground presenter banner on background-job completion → opens the dialog; widget test. (PRD §3.B5)
- [ ] C1 (dart): single failure dialog (drop the intermediate Close-only card); rename AI button "Fix with AI"; infra kinds stay non-AI; widget tests (one dialog, seed still fires). (PRD §4.C1)
- [ ] C2 (dart): single success dialog with build time (client + server timings) + Open + View live; apk variant; widget tests. (PRD §4.C2)
- [ ] D1 (deps+dart): add `url_launcher`; promote `defaultWebSiteOpener` to external launch w/ clipboard fallback; keep provider seam + A2HS coach; widget test + clean analyze. (PRD §5.D1)
- [ ] D2 (dart): success-dialog Open/View-live route through the launching opener; widget test. (PRD §5.D2)
- [ ] E1 (server): per-stage timing instrumentation (clone/detect/install/build/publish) + structured log line + result JSON + dialog breakdown; pytest. (PRD §6.E1)
- [ ] E2 (server+builds): persistent pm cache volume (pnpm store / npm / yarn / nuget), per-user mutable caches; README; unit asserts docker argv has cache mounts+env; operator does live rebuild. (PRD §6.E2)
- [ ] E3 (server): warm builder pool (min/max/ttl/reap, concurrency-safe); pytest acquire/refill/reap/fallback. (PRD §6.E3)
- [ ] E4 (server): lockfile-hash incremental build cache (exact-match reuse, never cross user/repo); pytest skip-on-match + isolation. (PRD §6.E4)
- [ ] E5 (verify): real cold+warm deploy timings report under docs/test-reports/<date>-deploy-speed/ with before/after + honest operator-blocked notes. (PRD §6.E5)
- [ ] F1 (server): fix `/git/branches/search` 422 (empty query lists; default provider github; missing repository ⇒ clear 400); pytest. (PRD §7.F1)
- [ ] F2 (dart): branch service always sends repository+provider; chip shows REAL branch not "current"; selecting writes shared default; widget tests (no 422, shows `dev`). (PRD §7.F0/F2)
- [ ] F3 (dart): simplify `_BranchPickerSheet` (compact auto-push line, keep search/use-current/list+check); widget test. (PRD §7.F3)
- [ ] F4 (dart): install-screen branch dropdown — defaults to project default, threads `gitRef`, writes back shared default, feeds Fix-with-AI handoff branch; widget tests. (PRD §7.F4)
- [ ] F5 (dart): editable web slug field w/ live `/web/slug/check` + full-URL preview + `slugOverride` on deploy; widget tests. (PRD §7.F5)
- [ ] F6 (dart): ModelBadge shows real model name (after last `/`); add search to switch sheet; keep current-tick + default-star; widget tests. (PRD §7.F6)
- [ ] F7 (dart): chat-screen slim sub-app-bar (PreferredSize) hosting named branch+model pills; roof banner repositioned BELOW it (position-only); widget/golden tests + keyboard-safety. (PRD §7.F7)
- [ ] F8 (dart): project-detail slim sub-app-bar hosting named Install/Open + settings + background-job indicator; full project name unclipped; widget tests. (PRD §7.F8)
- [ ] G1 (dart): Fix-with-AI handoff opens ChatScreen immediately (skip launcher), warm at top, seed preloaded, send held until READY; gate to seeded/handoff case; widget tests + normal-new-chat regression. (PRD §8.G1)
- [ ] FINAL: full `flutter analyze` (No issues found!) + `flutter test` (no NEW failures vs baseline) + server pytest all green. Confirm detect-cache, multi-target picker, roof-banner contract (sync-autopilot worktree), chat-bottom, queued banner all intact. Overlay .py committed; live Docker rebuild + warm-pool/cache-volume = operator-verified (NOT in loop). Write docs/GOCODE_INSTALL_DEPLOY_APPBAR_SUMMARY.md. (PRD §11, §12)
<!-- TASKS_END -->

