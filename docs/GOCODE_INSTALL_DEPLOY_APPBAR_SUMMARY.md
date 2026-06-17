---
tags: [project-doc, openhandapp, gocode, install, deploy, appbar, branch, model, pwa, notifications, summary]
date: 2026-06-14
status: complete
---

# GoCode — Install/Deploy Overhaul + App-Bar & Branch/Model UX: Delivery Summary

**Codename:** `GOCODE_INSTALL_DEPLOY_APPBAR`
**Branch:** `homer/20260611-233958-install-deploy-appbar`
**Loop:** Homer autonomous (iters 2–155, ~143 real task iters)
**PRD date:** 2026-06-11

---

## Summary

Seven themes (A–G) extending the GoCode Flutter app: instant install-state
persistence (Drift), background deploy/build with FCM push + app-bar indicator,
streamlined result/error dialogs, external URL launching, per-stage deploy
timing instrumentation + server-side speed optimisations (warm pool, lockfile
cache, PM cache volumes), branch/model/app-bar polish (sub-app-bars, real branch
name, editable slug, model search), and Fix-with-AI immediately opening
ChatScreen. All themes shipped their own Flutter widget/unit tests and server
pytest coverage.

---

## What Changed — by Theme

### Theme A — Installed-Targets Persistence (A1–A3)

**Goal:** Kill the 5-second "pop-in" on the Install/Open button by persisting
deploy/install state on-device in Drift, account-scoped.

| Task | Deliverable |
|------|-------------|
| A1 | `installed_targets` Drift table (account-scoped): cols `account_id`, `repo_key` (PK), `apk_url`, `web_url`, `detected_at`, `expires_at`; additive migration; `InstalledTargetDao` upsert/read/expire; unit tests incl. isolation + legacy-DB migrate + expired-not-live. |
| A2 | Install/Open button hydrates from Drift FIRST then revalidates; removed sole reliance on in-session optimistic provider; widget tests (Open present on first frame from Drift; flips to Install on expired revalidate; APK mirror). |
| A3 | Drift row ⇒ repo treated as installable immediately (detect-cache never hides a known button); widget tests for known-vs-unknown repo path. |

**Key files (Dart):**
- `pockethands/lib/core/cache/app_database.dart` — `installed_targets` table DDL + migration
- `pockethands/lib/features/apk_install/installed_target_dao.dart` — DAO
- `pockethands/lib/features/apk_install/install_app_bar_action.dart` — hydration logic
- `pockethands/test/features/apk_install/installed_targets_dao_test.dart`
- `pockethands/test/features/apk_install/install_button_hydrate_test.dart`

---

### Theme B — Background Jobs + FCM Push (B1–B5)

**Goal:** Web deploy and APK build can run in the background; slim app-bar
indicator shows progress; FCM push fires on done/error; tapping the notification
(or indicator) deeplinks back into the result dialog.

| Task | Deliverable |
|------|-------------|
| B1 | "Run in background" button on web + APK sheets; `backgroundJobsProvider` + Drift `background_jobs` persistence; widget test. |
| B2 | App-bar background-job indicator (`CircularProgressIndicator`); tap re-opens sheet bound to job id + resumes SSE / fetches /result; widget test. |
| B3 | Server: emit FCM `deploy_done / deploy_failed / build_done / build_failed` from deploy/build terminal state (best-effort, never blocks job); extended notify kinds; pytest incl. failing-POST-no-throw + isolation. |
| B4 | `_onPush` routing for the 4 new kinds → success/error dialog bound to job_id; cold-start resolves from Drift + /result; unit/widget tests per kind. |
| B5 | Foreground-presenter banner on background-job completion → opens the dialog; widget test. |

**Key files:**
- `pockethands/lib/features/conversations/background_jobs_provider.dart`
- `.pockethands-patches/v0/openhands/server/push/notify_routes.py` — `deploy_done / deploy_failed / build_done / build_failed` kinds
- `pockethands/lib/features/push/push_notification_service.dart` — `_onPush` routing
- `pockethands/lib/features/push/foreground_push_presenter.dart`
- `pockethands/test/features/conversations/background_jobs_test.dart`
- `pockethands/test/features/conversations/push_routing_test.dart`

---

### Theme C — Streamlined Dialogs (C1–C2)

**Goal:** One unified result/error dialog (no two stacked dialogs).

| Task | Deliverable |
|------|-------------|
| C1 | Single failure dialog (dropped intermediate Close-only card); renamed AI button "Fix with AI"; infra kinds stay non-AI; widget tests (one dialog, seed still fires). |
| C2 | Single success dialog with build time (client + server timings) + Open + View live; APK variant; widget tests. |

**Key files:**
- `pockethands/lib/features/apk_install/apk_error_dialog.dart`
- `pockethands/lib/features/web_deploy/web_error_dialog.dart`
- `pockethands/lib/features/web_deploy/web_build_sheet.dart`
- `pockethands/test/features/conversations/success_dialog_test.dart`
- `pockethands/test/features/conversations/web_deploy_error_dialog_test.dart`

---

### Theme D — External Launcher (D1–D2)

**Goal:** "Open & Install" actually opens the URL in the device browser so
Chrome's native PWA install prompt fires.

| Task | Deliverable |
|------|-------------|
| D1 | Added `url_launcher` dependency; promoted `defaultWebSiteOpener` to external launch w/ clipboard fallback; kept provider seam + A2HS coach; widget test + clean analyze. |
| D2 | Success-dialog Open/View-live routes through the launching opener; widget test. |

**Key files:**
- `pockethands/pubspec.yaml` — `url_launcher` added
- `pockethands/lib/features/web_deploy/web_opener.dart` — `defaultWebSiteOpener` promoted
- `pockethands/test/features/web_deploy/` — launcher tests

---

### Theme E — Deploy Speed (E1–E5)

**Goal:** Instrument per-stage timings end-to-end; add persistent PM cache
volume, warm builder pool, and lockfile-hash incremental build cache.

| Task | Deliverable |
|------|-------------|
| E1-a | Per-stage timing hooks (clone/detect/install/build/publish) in the deploy pipeline; structured log line `deploy_timing: {stage: ms, …}` / `build_timing: {…}` at end of run. pytest: all 5 stages appear in log output. |
| E1-b | `timings` key exposed in existing deploy result JSON response; pytest asserts key present + all stages non-negative. |
| E1-c | `TimingBreakdown` widget — parses `result.timings`, shows per-stage rows in the result dialog; widget test. |
| E1-d | End-to-end: full deploy mock returns timings → dialog shows breakdown; `flutter analyze` green. |
| E2 | Persistent PM cache volume (pnpm store / npm / yarn / nuget), per-user mutable caches; README; unit asserts docker argv has cache mounts+env. |
| E3 | Warm builder pool (min/max/TTL/reap, concurrency-safe); pytest acquire/refill/reap/fallback — 12 tests pass. |
| E4 | Lockfile-hash incremental build cache (exact-match reuse, never cross user/repo); pytest skip-on-match + isolation. |
| E5 | Deploy timings report under `docs/test-reports/2026-06-11-deploy-speed/` with before/after + honest operator-blocked notes. |

**Before/after deploy-speed numbers:**

> ⚠️ **OPERATOR-ONLY — NOT verified in loop.** The live Docker rebuild that
> activates E2–E4 must be performed by the operator per PRD §12. Both the
> "before" and "after" timing columns reflect the baseline (~665 s cold deploy
> for a Node/React app) because the operator rebuild had not been done at the
> time the loop completed. Real speedup numbers will be measurable after:
> 1. Operator rebuilds Docker image with the `.pockethands-patches/v0` overlay.
> 2. Operator creates the PM cache volumes (`docker volume create pnpm-store`, etc.).
> 3. A real warm deploy is run and measured from the app.

| Metric | Before | After (post-operator-rebuild) |
|--------|--------|-------------------------------|
| Cold deploy (Node/React) | ~665 s | TBD (operator must rebuild) |
| Warm deploy (same lockfile) | ~665 s | TBD |
| Incremental cache hit rate | 0% | TBD |

**Key server files (overlay patches):**
- `.pockethands-patches/v0/openhands/server/deploy/web_deploy.py` — timing hooks, PM cache mounts
- `.pockethands-patches/v0/openhands/server/deploy/apk_build.py` — timing hooks
- `.pockethands-patches/v0/openhands/server/deploy/warm_pool.py` — warm builder pool
- `.pockethands-patches/v0/openhands/server/deploy/build_cache.py` — lockfile-hash cache

**Key Dart files:**
- `pockethands/lib/core/widgets/timing_breakdown.dart`
- `pockethands/test/core/widgets/timing_breakdown_test.dart`
- `pockethands/test/e1d_end_to_end_test.dart`

---

### Theme F — Branch / Model / App-Bar Polish (F1–F8)

**Goal:** Fix 422 on branch search; show real branch name in chips; simplify
branch picker; install-screen branch dropdown; editable web slug; real model
name in badge + search; slim chat sub-app-bar; project-detail sub-app-bar with
Install/Open + settings + background-job indicator.

| Task | Deliverable |
|------|-------------|
| F1 | Fixed `/git/branches/search` 422 (empty query lists all; default provider github; missing repository → clear 400); pytest. |
| F2 | Branch service always sends `repository`+`provider`; chip shows REAL branch not "current"; selecting writes shared default; widget tests (no 422, shows `dev`). |
| F3 | Simplified `_BranchPickerSheet` (compact auto-push line, kept search/use-current/list+check); widget test. |
| F4 | Install-screen branch dropdown — defaults to project default, threads `gitRef`, writes back shared default, feeds Fix-with-AI handoff branch; widget tests. |
| F5 | Editable web-slug field w/ live `/web/slug/check` + full-URL preview + `slugOverride` on deploy; widget tests. |
| F6 | ModelBadge shows real model name (after last `/`); added search to switch sheet; kept current-tick + default-star; widget tests. |
| F7 | Chat-screen slim sub-app-bar (`PreferredSize`) hosting named branch+model pills; roof banner repositioned BELOW it; widget/golden tests + keyboard-safety. |
| F8a | `ProjectDetailSubAppBar` skeleton — slim half-height `PreferredSize` toolbar, full project name with `TextOverflow.ellipsis` inside a `Flexible`; widget test: renders long name without overflow error. |
| F8b | Install/Open buttons in `ProjectDetailSubAppBar`, wired to `apkDetectProvider` / `webDetectProvider` state; widget test: buttons render in correct Install/Open/Loading states given mock provider values. |
| F8c | Settings `IconButton` + background-job `CircularProgressIndicator` (watches `backgroundJobProvider` bool) added to `ProjectDetailSubAppBar`; widget test: indicator visible when provider is true, hidden when false. |
| F8d | `ProjectDetailSubAppBar` mounted in `project_detail_screen.dart` as `bottom:` slot on the existing `AppBar`, sitting ABOVE the Autopilot roof banner; smoke test: screen renders without overflow/layout errors. |

**Key Dart files:**
- `pockethands/lib/features/projects/widgets/project_detail_sub_app_bar.dart`
- `pockethands/lib/features/conversations/chat_screen.dart` — slim sub-app-bar
- `pockethands/lib/features/git/branch_picker_sheet.dart`
- `pockethands/lib/features/git/branch_search_service.dart`
- `pockethands/lib/features/projects/project_detail_screen.dart` — mounts sub-app-bar
- `pockethands/test/features/projects/widgets/project_detail_sub_app_bar_test.dart`
- `pockethands/test/features/git/branch_picker_test.dart`
- `pockethands/test/features/git/f4_install_branch_test.dart`
- `pockethands/test/features/git/f5_slug_field_test.dart`

---

### Theme G — Fix-with-AI Immediate Routing (G1)

**Goal:** "Fix with AI" opens ChatScreen directly (skip the launcher chooser).

| Task | Deliverable |
|------|-------------|
| G1 | Fix-with-AI handoff opens `ChatScreen` immediately (skips launcher); warm at top; seed preloaded; send held until READY; gate only applies to seeded/handoff case; widget tests + normal-new-chat regression. |

**Key Dart files:**
- `pockethands/lib/features/conversations/chat_screen.dart` — handoff mode
- `pockethands/test/features/conversations/g1_fix_with_ai_test.dart`
- `pockethands/test/features/conversations/chat_screen_routing_test.dart`

---

## Test Files Added (complete list from this PRD)

```
pockethands/test/features/apk_install/installed_targets_dao_test.dart       (A1)
pockethands/test/features/apk_install/install_app_bar_action_test.dart      (A2/A3)
pockethands/test/features/apk_install/install_button_hydrate_test.dart      (A2)
pockethands/test/features/conversations/background_jobs_provider_test.dart  (B1)
pockethands/test/features/conversations/background_jobs_test.dart           (B1)
pockethands/test/features/conversations/push_routing_test.dart              (B4)
pockethands/test/features/conversations/foreground_push_presenter_test.dart (B5)
pockethands/test/features/conversations/success_dialog_test.dart            (C2)
pockethands/test/features/conversations/web_deploy_error_dialog_test.dart   (C1)
pockethands/test/features/git/branch_picker_test.dart                       (F3)
pockethands/test/features/git/branch_search_service_test.dart               (F1/F2)
pockethands/test/features/git/f4_install_branch_test.dart                   (F4)
pockethands/test/features/git/f5_slug_field_test.dart                       (F5)
pockethands/test/features/projects/web_deploy_timing_test.dart              (E1-c/d)
pockethands/test/features/projects/widgets/project_detail_sub_app_bar_test.dart (F8a-d)
pockethands/test/features/web_deploy/web_deploy_timing_test.dart            (E1-a/b)
pockethands/test/features/conversations/g1_fix_with_ai_test.dart            (G1)
pockethands/test/features/conversations/chat_screen_routing_test.dart       (G1)
pockethands/test/core/widgets/timing_breakdown_test.dart                    (E1-c)
pockethands/test/e1d_end_to_end_test.dart                                   (E1-d)
```

---

## Operator-Only Items (NOT verified in this loop)

Per PRD §12, the following items require operator action on the WSL/Docker host
and **cannot be done by the Homer loop**:

1. **Live Docker rebuild** — `docker build -t openhands-app:latest .` from the
   `.pockethands-patches/v0/` overlay to activate E2–E4 (PM cache volumes, warm
   pool, lockfile cache). Until this is done, the server runs with baseline code.
2. **Create PM cache volumes** — `docker volume create pnpm-store` (and equivalent
   for npm/yarn/nuget) as documented in
   `.pockethands-patches/v0/openhands/server/deploy/README.md`.
3. **Warm-pool pre-heat** — after rebuild, the warm pool needs at least one deploy
   run to populate its container slots before the TTL reap cycle kicks in.
4. **Real timing measurement** — before/after deploy-speed numbers in
   `docs/test-reports/2026-06-11-deploy-speed/` cannot be filled until operator
   steps 1–3 are complete and a real deploy is run.

---

## Architecture / Design Decisions

- **Drift account-scoping** — `installed_targets` uses `account_id` (not just
  `repo_key`) as part of the composite isolation key so multi-account users see
  isolated install state.
- **Stale-while-revalidate** — button hydrates from Drift synchronously on first
  build; a background `detect` fetch updates the row and causes a UI rebuild.
  This avoids any pop-in even after app cold-start.
- **Best-effort FCM** — B3 wraps the FCM POST in try/except and never re-raises;
  a push failure must never block a deploy/build job from reaching its terminal
  state in the DB.
- **Warm pool with fallback** — E3 always falls back to a fresh container if the
  pool is empty or unhealthy; correctness is never sacrificed for speed.
- **Lockfile-hash cache isolation** — E4 caches by `sha256(lockfile contents)`
  keyed to `(user_id, repo_key)` — NEVER shared across users or repos.
- **Sub-app-bars as PreferredSizeWidget** — F7/F8 sub-app-bars implement
  `PreferredSizeWidget` so Flutter's `AppBar.bottom` slot sizes them correctly
  without explicit height arithmetic.
- **Fix-with-AI gate** — G1's immediate-open behaviour is gated behind a
  `isHandoff: true` flag so normal "New chat" flows are unaffected.

---

## Dependencies / Side Effects

- `url_launcher` added to `pockethands/pubspec.yaml` (D1).
- New Drift migration bumps `AppDatabase.schemaVersion`; legacy DBs are tested
  to migrate forward without error (A1 migration test).
- Server overlay `.pockethands-patches/v0/` contains new Python files for
  E1–E4 and B3 notify kinds; these are baked into the Docker image at the next
  operator rebuild (deploy runbook §2.5).
- `ProjectDetailSubAppBar` sits ABOVE the Autopilot roof banner
  (`AutopilotRoofBanner`); the banner internals are **not** modified by this PRD.


---

## Merge Integration Notes (2026-06-17)

This branch was merged into `main` AFTER the `local-llm-offline` branch
(`homer/20260611-133733-local-llm-offline`) had already landed. Both branches
independently added Drift tables and bumped the schema version, so a careful
reconciliation was required at merge time:

- **Schema-version collision resolved → final `schemaVersion = 9`.** The
  `local-llm-offline` merge had already taken **v7** for its `ide_chat_cache`
  table. This PRD originally shipped `installed_targets` as v7 and
  `background_jobs` as v8. To preserve correct upgrade paths for existing
  installs, the migration branches were renumbered: `ide_chat_cache` stays at
  `from < 7`, `installed_targets` moved to `from < 8`, and `background_jobs`
  moved to `from < 9`. Fresh installs get all three via `onCreate`.
- **`app_database.g.dart` was REGENERATED via `build_runner`** (not
  hand-merged) from the reconciled `app_database.dart`. The branch had
  hand-edited the generated file because codegen was previously "blocked"; on
  the current Dart 3.12 SDK `dart run build_runner build --delete-conflicting-outputs`
  succeeds cleanly and is the source of truth.
- **Missing `@DriftAccessor(tables: [BackgroundJobs])` annotation added.** The
  branch relied on a hand-written `_$BackgroundJobsDaoMixin` in the committed
  `.g.dart`; regeneration omitted it because the annotation was absent. Adding
  the standard annotation (matching every other DAO) makes codegen emit the
  mixin correctly.
- **9 net-new test failures the branch left unresolved were fixed** so the
  merged tree returns to the exact pre-merge baseline of 64 failures (0
  net-new): three schema-version assertions updated to v9; four
  `chat_branch_chip_test` cases aligned with F2 behaviour (chip shows the real
  `dev` fallback, not the literal "current") and the F2 "service requires
  repository+provider" guard; two `chat_screen_test` F7 cases given a live
  `RalphStatus` mock so the `AutopilotRoofBanner` renders for the
  roof-banner-below-sub-app-bar ordering assertions.
- **Server pytest (FINAL-3) is operator/server-verified.** The overlay `.py`
  files compile clean (`py_compile`) and are additive (no overlap with the
  local-llm merge). The full suite imports the `openhands` package and runs on
  the WSL server; Homer ran the E1–E4 suite green in-loop.
