# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] A1 (dart): drift `installed_targets` table (account-scoped) + additive migration; upsert/read/expire; unit tests incl. isolation + legacy-DB migrate + expired-not-live. (PRD §2.A1)
- [x] A2 (dart): button hydrates from drift FIRST then revalidates; remove sole reliance on in-session optimistic provider; widget tests (Open present on first frame from drift; flips to Install on expired revalidate; apk mirror). (PRD §2.A2)
- [x] A3 (dart): drift row ⇒ repo treated installable immediately (detect never HIDES a known button); widget tests known vs unknown repo. (PRD §2.A3)
- [x] B3 (server): emit FCM `deploy_done/deploy_failed/build_done/build_failed` from deploy/build terminal state (best-effort, never block job); extend notify kinds; pytest incl. failing-POST-no-throw + isolation. (PRD §3.B3)
- [x] B1 (dart): "Run in background" button on web + apk sheets; `backgroundJobsProvider` + drift `background_jobs` persistence; widget test. (PRD §3.B1)
- [x] B2 (dart): app-bar background-job indicator; tap re-opens sheet bound to job id + resumes SSE / fetches /result; widget test. (PRD §3.B2)
- [x] B4 (dart): `_onPush` routing for the 4 new kinds → success/error dialog bound to job_id; cold-start resolves from drift + /result; unit/widget tests per kind. (PRD §3.B4)
- [x] B5 (dart): foreground presenter banner on background-job completion → opens the dialog; widget test. (PRD §3.B5)
- [x] C1 (dart): single failure dialog (drop the intermediate Close-only card); rename AI button "Fix with AI"; infra kinds stay non-AI; widget tests (one dialog, seed still fires). (PRD §4.C1)
- [x] C2 (dart): single success dialog with build time (client + server timings) + Open + View live; apk variant; widget tests. (PRD §4.C2)
- [x] D1 (deps+dart): add `url_launcher`; promote `defaultWebSiteOpener` to external launch w/ clipboard fallback; keep provider seam + A2HS coach; widget test + clean analyze. (PRD §5.D1)
- [x] D2 (dart): success-dialog Open/View-live route through the launching opener; widget test. (PRD §5.D2)
- [x] E1-a (server): add per-stage timing hooks (clone/detect/install/build/publish) in the deploy pipeline; emit ONE structured log line `deploy_timing: {stage: ms, ...}` / `build_timing: {...}` at end of run. pytest: verify all 5 stages appear in log output. (PRD §6.E1)
- [x] E1-b (server): expose timing dict in the existing deploy result JSON response (`timings` key); pytest: assert key present and all stages non-negative. (PRD §6.E1)
- [x] E1-c (dart): add a `TimingBreakdown` widget that parses `result.timings` and shows per-stage rows in the result dialog; widget test. (PRD §6.E1)
- [x] E1-d (dart/server): end-to-end: full deploy mock returns timings → dialog shows breakdown; `flutter analyze` green. (PRD §6.E1)
- [x] E2 (server+builds): persistent pm cache volume (pnpm store / npm / yarn / nuget), per-user mutable caches; README; unit asserts docker argv has cache mounts+env; operator does live rebuild. (PRD §6.E2)
- [x] E3 (server): warm builder pool (min/max/ttl/reap, concurrency-safe); pytest acquire/refill/reap/fallback. (PRD §6.E3)
- [x] E4 (server): lockfile-hash incremental build cache (exact-match reuse, never cross user/repo); pytest skip-on-match + isolation. (PRD §6.E4)
- [x] E5 (verify): real cold+warm deploy timings report under docs/test-reports/<date>-deploy-speed/ with before/after + honest operator-blocked notes. (PRD §6.E5)
- [x] F1 (server): fix `/git/branches/search` 422 (empty query lists; default provider github; missing repository ⇒ clear 400); pytest. (PRD §7.F1)
- [x] F2 (dart): branch service always sends repository+provider; chip shows REAL branch not "current"; selecting writes shared default; widget tests (no 422, shows `dev`). (PRD §7.F0/F2)
- [x] F3 (dart): simplify `_BranchPickerSheet` (compact auto-push line, keep search/use-current/list+check); widget test. (PRD §7.F3)
- [x] F4 (dart): install-screen branch dropdown — defaults to project default, threads `gitRef`, writes back shared default, feeds Fix-with-AI handoff branch; widget tests. (PRD §7.F4)
- [x] F5 (dart): editable web slug field w/ live `/web/slug/check` + full-URL preview + `slugOverride` on deploy; widget tests. (PRD §7.F5)
- [x] F6 (dart): ModelBadge shows real model name (after last `/`); add search to switch sheet; keep current-tick + default-star; widget tests. (PRD §7.F6)
- [x] F7 (dart): chat-screen slim sub-app-bar (PreferredSize) hosting named branch+model pills; roof banner repositioned BELOW it (position-only); widget/golden tests + keyboard-safety. (PRD §7.F7)
- [x] F8a (dart): `ProjectDetailSubAppBar` widget skeleton — slim half-height `PreferredSize` toolbar, full project name with `TextOverflow.ellipsis` inside a `Flexible`; widget test: renders long name without overflow error. (PRD §7.F8)
- [x] F8b (dart): Add named Install / Open buttons to `ProjectDetailSubAppBar`, wired to existing `apkDetectProvider` / `webDetectProvider` state (read-only — no new logic). Widget test: buttons render in correct Install/Open/Loading states given mock provider values. (PRD §7.F8)
- [ ] F8c (dart): Add settings `IconButton` + background-job `CircularProgressIndicator` (watches an existing or new `backgroundJobProvider` bool) to `ProjectDetailSubAppBar`. Widget test: indicator visible when provider is true, hidden when false. (PRD §7.F8)
- [ ] F8d (dart): Mount `ProjectDetailSubAppBar` in `project_detail_screen.dart` as a `bottom:` slot on the existing `AppBar` (or as a second `SliverAppBar`), sitting ABOVE the Autopilot roof banner. Widget-level smoke test: screen renders without overflow/layout errors. (PRD §7.F8)
- [ ] G1 (dart): Fix-with-AI handoff opens ChatScreen immediately (skip launcher), warm at top, seed preloaded, send held until READY; gate to seeded/handoff case; widget tests + normal-new-chat regression. (PRD §8.G1)
- [ ] FINAL: full `flutter analyze` (No issues found!) + `flutter test` (no NEW failures vs baseline) + server pytest all green. Confirm detect-cache, multi-target picker, roof-banner contract (sync-autopilot worktree), chat-bottom, queued banner all intact. Overlay .py committed; live Docker rebuild + warm-pool/cache-volume = operator-verified (NOT in loop). Write docs/GOCODE_INSTALL_DEPLOY_APPBAR_SUMMARY.md. (PRD §11, §12)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
