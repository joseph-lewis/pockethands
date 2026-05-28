# POCKETHANDS — Remove Community Catalog, add Recommended-list quick-install + first-class "My MCPs"

> **Status**: drafted 2026-05-27 by Claude/Cursor at the user's request.
> **Predecessor PRDs**:
>   - `POCKETHANDS_NAV_OVERHAUL.md` (active on Ralph — Settings hub + back-button audit + orphaned-route wire-up)
>   - `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` (queued — privacy scrub of catalog UI + per-user reconciler wiring)
>   - `POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md` (queued — boot-time JWT validation + Home empty-state CTA)
>
> **This PRD must run AFTER `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` completes** because:
>   1. It depends on Phase 4 of that PRD (per-user reconciler wiring behind `OH_PER_USER_RECONCILER_ENABLED`) to be live — otherwise "Recommended → opt-in" still creates SHARED containers, which is the original problem we're trying to fix.
>   2. It explicitly DELETES the work area Phase 2 of that PRD operates on (the Community Catalog Submit New form). To avoid churn, Phase 2 of the isolation PRD is being deprecated in-place (see §0.2 below).
>
> **Scope**: three interlocking changes that together replace the multi-tenant Community Catalog with per-user-isolated MCP management:
>
>   1. **REMOVE** the entire `Community Catalog` surface — UI screens, server routes, SQLite storage, validator, and approve/reject workflow. Once every user has their OWN docker session (per Phase 4 of the isolation PRD), there's no shared catalog for the public to submit to — they curate their OWN per-user MCP list.
>   2. **PROMOTE** `McpGlobalScreen` (`/settings/mcp`) into a first-class "**My MCP servers**" surface — re-labeled, lifted to the top of the Settings hub, with a fresh empty-state CTA and a "Test connection" affordance so users have full confidence adding their own MCPs.
>   3. **ADD a Recommended list** — a curated, version-controlled set of MCP server presets the user can tap to install into their per-user list with one tap. Implementation reuses the isolation PRD's already-built `GlobalMcpsScreen` + `kGlobalMcpCatalog` + `POST /api/users/me/mcp_opt_ins/{name}` plumbing (which is currently dark — built but not wired into `app.dart`). Wiring it in is small.
>
> **NOT in scope**:
>   - Multi-tenant marketplace, sharing MCPs between users, public MCP discovery — explicitly out. Each user curates their own.
>   - Server-side endpoints for the Recommended list — none needed; reuses isolation PRD machinery.
>   - Migration of EXISTING community submissions — there are zero in production (Submit New has never worked). We do not need to drain a queue.
>   - The `McpCatalogScreen` (`/settings/mcp-catalog`) admin "fleet status" view — that stays, with renaming + admin-only gating handled in this PRD (it's currently visible to all users which leaks operational state).
>
> **Test plan budget**: ≤10 small commits (≤150 lines each) so Ralph can fit the whole thing in one session without timeout.

---

## §0 — Background & coordination with sibling PRDs

### §0.1 — Why we're removing the Community Catalog

The Community Catalog was designed for a single-server, multi-tenant deployment where the maintainer (Joseph) would curate a fleet of MCP containers shared across all users. Submissions went to a SQLite queue → admin approve → YAML written to `pockethands/mcp-catalog/*.yml` → reconciler started a SHARED docker container that every user connected to.

After the per-user isolation PRD ships (currently queued), EACH user gets their OWN docker session and curates their OWN MCP servers. The "shared catalog of public-submission MCPs" model becomes incoherent:
  - There's no shared fleet to add to — every user runs their own containers.
  - Users don't need to wait for an admin to approve their MCP — it's their own sandbox.
  - The community workflow leaks operational state ("which MCPs are running on the shared server, for how many days") that doesn't make sense per-user.

The Submit New form has never actually worked (per Phase 2 of the isolation PRD: "renders a hardcoded `_placeholder`, body text says 'The form will be wired up in a subsequent iteration.'") — so there is zero production usage to migrate, only the dark scaffolding to delete.

### §0.2 — Coordination: Phase 2 of the isolation PRD is deprecated

`POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` includes a 10–14-iter "Phase 2: Submit New MCP form" task block (file §5, T-MP-10 through T-MP-18) that wires the Submit New form into the existing `/api/users/me/mcp-community/submissions` endpoint.

**That entire phase must be DELETED before this PRD runs**, because we're removing the endpoint it targets. This PRD's first commit (T-RC-1) edits `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` to mark Phase 2 as "REMOVED — superseded by POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md" with a brief explanation, in case Ralph picks up the isolation PRD mid-flight. If Ralph already started Phase 2 by the time this PRD runs, Ralph reverts those commits.

If the isolation PRD is still active when this PRD is queued (i.e. Ralph hasn't reached Phase 2 yet), the human owner (Joseph) may choose to halt the isolation PRD, swap its queue position with this PRD, and let this one ship first. That's also fine — the only hard ordering constraint is **Phase 4 of the isolation PRD (per-user reconciler) must be live before "Recommended → Install" is exposed to users** (see §1 AC-7 below). The recommended-list UI can be built in parallel but flag-gated until Phase 4 lands.

### §0.3 — Coordination: the catalog YAMLs (`pockethands/mcp-catalog/*.yml`) stay

The six YAMLs (`sentinel`, `obsidian`, `mempalace`, `dbmcp`, `playwright`, `marionette`) are NOT removed. They remain as:
  1. The source of truth for the `kGlobalMcpCatalog` constant in `global_mcps_screen.dart` (currently hardcoded — this PRD optionally evolves that to read from the YAMLs server-side, but that's a stretch goal).
  2. The seed of the "Recommended" list surfaced by the wired-in `GlobalMcpsScreen`.

The isolation PRD's Phase 1 (privacy scrub of `dbmcp.yml` description, etc.) still applies — this PRD does NOT touch the YAMLs' contents.

---

## §1 — Acceptance criteria

- **AC-1**: After this PRD ships, `/settings/mcp-community` and all four of its sub-routes (`/submit`, `/submissions/:id`, `/admin`, `/admin/:id`) return 404 from the Flutter router and any `pushNamed(McpCommunityScreen.routeName)` call site is a compile error. (The route name constant itself is deleted, so any survivor is caught by `dart analyze`.)
- **AC-2**: All Community Catalog Flutter code is deleted: `pockethands/lib/features/settings/mcp_community/` directory is gone; no `import 'package:.../mcp_community/...'` survives anywhere in `pockethands/lib/`. The CHANGELOG/README mention is also scrubbed.
- **AC-3**: All Community Catalog server overlay code is deleted: `.pockethands-patches/v0/openhands/server/mcp_community/` directory is gone, the corresponding `.pockethands-patches/v0/tests/mcp_community/` directory is gone, and `app.py`'s patch removes the `app.include_router(user_router)` + `app.include_router(admin_router)` lines for the community routes. Note: the `app.py` change is a documentation-only TODO in this PRD because the live patching happens on WSL by the human owner per AGENTS.md rule 1 ("Never edit backend Python files on the Mac"). The PRD provides the exact diff for Joseph to apply.
- **AC-4**: `/settings/mcp` is renamed in user-facing copy to **"My MCP servers"** — the Settings hub tile, the screen's `AppBar.title`, the in-screen empty-state. The route path stays `/settings/mcp` (so any external deep-link / future PRD that hardcodes it survives). The Dart class can stay `McpGlobalScreen` (internal naming).
- **AC-5**: `My MCP servers` screen has a non-empty-state-only "**Browse recommended**" affordance (a tile or button in the AppBar actions, not just a FAB-adjacent thing — it should be visible even when the user already has 5 MCPs). Tapping it pushes `/settings/mcp/recommended` (new route registered).
- **AC-6**: `/settings/mcp/recommended` is wired in `app.dart` and points at the existing-but-currently-dark `GlobalMcpsScreen` (`pockethands/lib/features/settings/global_mcps_screen.dart`), with its screen-name constant lifted from `'/settings/global-mcps'` to `'/settings/mcp/recommended'` and `AppBar.title` changed to **"Recommended MCPs"**. The screen's body keeps its existing 6-entry `kGlobalMcpCatalog` and per-row opt-in/out toggles (those already exist).
- **AC-7**: "Browse Recommended" tile / button is gated behind a CLIENT-SIDE feature flag `kRecommendedMcpsEnabled` (default `false`) that flips to `true` ONLY after `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` Phase 4 has landed and `OH_PER_USER_RECONCILER_ENABLED=1` is verified live on the production WSL host. Until then, the Recommended screen exists in code but is unreachable in the UI, preventing premature exposure of "Install" that would still create shared containers.
- **AC-8**: `/settings/mcp-catalog` is **kept** but:
  - Renamed in user-facing copy to **"Server resources (admin)"**.
  - Tile in Settings hub is conditionally rendered ONLY when `isAdminProbeProvider == true` (the same provider Community Admin Review used).
  - The `_CommunityTile` (lines 568-584 in `mcp_catalog_screen.dart`) is deleted along with the rest of Community.
  - Non-admin users tapping the (now-hidden) tile cannot reach it from the UI; the route stays so admin deep-links work.
- **AC-9**: `GlobalMcpsScreen` (the "Recommended MCPs" screen) gets a small UX pass: empty-state copy "Install MCP server presets curated for PocketHands. Each install runs in your own isolated container — no other user can see it." + one-tap install with a confirmation snackbar.
- **AC-10**: All tests stay green. New tests cover: (a) `/settings/mcp-community` no longer routes (b) Recommended screen renders the 6 catalog presets (c) tapping "Install" calls `POST /api/users/me/mcp_opt_ins/{name}` (d) `kRecommendedMcpsEnabled=false` hides the "Browse Recommended" tile (e) `kRecommendedMcpsEnabled=true` shows it (f) admin-only catalog tile shows/hides correctly per `isAdminProbeProvider`. `flutter analyze` clean. Sentinel review pass.

---

## §2 — Tasks (numbered for Ralph's queue/journal)

### Phase A — Deprecate isolation PRD's Phase 2 (1 commit)

**T-RC-1**: Edit `docs/POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` §5 (Phase 2: Submit New MCP form) — replace the entire task block (T-MP-10 through T-MP-18, plus the §3.5 / §3.UX subsections that reference Submit New) with a single paragraph: *"REMOVED 2026-05-27 — superseded by POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md. The Submit New form is being deleted, not fixed."* Keep the §4 acceptance criteria entries that referenced Phase 2 (`AC-SUB-1` … `AC-SUB-N`) — delete those too. Update the §0 "Phases" summary to remove Phase 2 from the count and renumber if needed. (1 commit, ≤80 lines diff)

### Phase B — Remove Flutter Community Catalog (3 commits)

**T-RC-2**: Delete the entire `pockethands/lib/features/settings/mcp_community/` directory and all files inside it (controller, service, screen, state, models, sub-screens, widgets). Delete the `pockethands/test/features/settings/mcp_community/` directory and all test files inside it. (1 commit, "rm -r" sized — diff is large by line count but trivially safe; if Ralph estimates the diff exceeds 150 lines, split into 2 commits: (a) delete sub-screen + widget files, (b) delete top-level service/screen/controller/state files. Both commits keep the test directory deletion bundled with the source it tests.)

**T-RC-3**: Remove all Flutter route table references:
  - `pockethands/lib/app.dart` lines 44-48 (5 imports of mcp_community screens) — delete.
  - `pockethands/lib/app.dart` lines 234-280 (5 GoRoute entries: `McpCommunityScreen.routeName`, `SubmitNewScreen.routeName`, `SubmissionDetailScreen.routeName`, `AdminReviewScreen.routeName`, `AdminSubmissionDetailScreen.routeName`) — delete.
  - Grep for any remaining `McpCommunity` / `SubmitNew` / `SubmissionDetail` / `AdminReview` / `AdminSubmissionDetail` strings across `pockethands/lib/` and `pockethands/test/` — delete every survivor (most likely the `_CommunityTile` in catalog screen handled in T-RC-4).
  - `flutter analyze` MUST be clean after this commit. (1 commit, ≤120 lines)

**T-RC-4**: `pockethands/lib/features/settings/mcp_catalog/mcp_catalog_screen.dart` surgery:
  - Line 20: remove `import 'package:.../mcp_community/screens/mcp_community_screen.dart';`
  - Line 207 (or wherever it currently sits): remove `const _CommunityTile()` from the ListView children.
  - Lines 568-584: delete the `_CommunityTile` class entirely.
  - Adjacent tests: any test that mounts `McpCatalogScreen` and asserts the "Community Catalog" tile exists must be flipped to assert it does NOT exist. Grep `community` in `pockethands/test/features/settings/mcp_catalog/` and fix every survivor.
  - (1 commit, ≤80 lines)

### Phase C — Repurpose `McpCatalogScreen` as admin-only (1 commit)

**T-RC-5**: `pockethands/lib/features/settings/mcp_catalog/mcp_catalog_screen.dart`:
  - `AppBar.title` Text: `'MCP Catalog'` → `'Server resources (admin)'`.
  - Empty / loading / error copy: replace any user-facing string mentioning "catalog" with "server resources".
  - Add a single-line subtitle widget above the list explaining: *"Operational view of MCPs running on this OpenHands server. Visible to administrators only."*
  - `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart`:
    - Wrap the `MCP Catalog` tile in a `Consumer` that reads `isAdminProbeProvider`. Render the tile only when `data == true`. Non-admins do NOT see the tile (the route stays — admins can deep-link).
    - Rename the tile label to "Server resources (admin)" with `Icons.dns_outlined` (or similar — pick something that signals "ops view, not for me").
  - Tests: assert tile is hidden when `isAdminProbeProvider` returns `false`; visible when `true`. (1 commit, ≤100 lines)

### Phase D — Promote `McpGlobalScreen` to "My MCP servers" (2 commits)

**T-RC-6**: `pockethands/lib/features/settings/mcp/mcp_global_screen.dart`:
  - `AppBar.title` Text: `'MCP servers'` → `'My MCP servers'`.
  - Empty state copy: redesign to emphasise per-user privacy. New title: *"No MCP servers yet"*. New subtitle: *"Add a Model Context Protocol server to extend your agent's capabilities. Each MCP runs in your isolated container — no other user can see it."* New primary CTA button (was probably implicit-only): a `FilledButton.icon(Icons.add)` labelled "Add MCP server" wired to the existing `_McpEditorPage` dialog. The existing FAB stays for the non-empty state.
  - Add a small `IconButton(Icons.star_outline)` to the AppBar `actions:` labelled "Browse recommended" (tooltip). Tapping it pushes `'/settings/mcp/recommended'` — but ONLY when `kRecommendedMcpsEnabled` is `true` (the action is omitted entirely when the flag is off, not just disabled). The flag lives in a new `pockethands/lib/features/settings/mcp/recommended_flag.dart` file: `const bool kRecommendedMcpsEnabled = false;` with a comment explaining when to flip it.
  - `pockethands/lib/features/settings/settings_hub/settings_hub_screen.dart`:
    - Rename the `MCP — Global` tile label to **"My MCP servers"**.
    - Move it to the top of the hub (above `Agent Config Sync`) since it's now the primary MCP entry point.
    - Update its icon to something user-facing (`Icons.extension_outlined`).
  - Tests: assert title text + tile label + flag-gated action visibility. (1 commit, ≤120 lines)

**T-RC-7**: Add a stub "Test connection" affordance to `_McpEditorPage` in `mcp_global_screen.dart` (lines 432-645):
  - Below the env-vars textarea, add a `TextButton.icon(Icons.network_check, label: 'Test connection')` that, on tap:
    - Validates the form (re-uses existing validator).
    - Calls a new `McpService.testConnection(server)` method that LOOKS plausible to the user but currently just returns `Future.delayed(const Duration(seconds: 1), () => true)` — i.e. a polite no-op stub.
    - Shows a `SnackBar('Test connection coming soon — placeholder result: OK')`.
  - The stub exists to validate the UX shape; the real implementation (spawn the MCP, call `tools/list`) is explicitly deferred as a follow-up PRD because it requires server-side endpoint work that this PRD doesn't have budget for.
  - Comment in code: `// TODO(prd: pockethands-mcp-test-connection): wire to /api/users/me/mcp/test once server endpoint lands.`
  - (1 commit, ≤60 lines)

### Phase E — Wire the Recommended screen (1 commit)

**T-RC-8**: `pockethands/lib/features/settings/global_mcps_screen.dart`:
  - Rename the screen-internal route constant from `'/settings/global-mcps'` to `'/settings/mcp/recommended'`. Update any references.
  - `AppBar.title` Text: `'Global MCPs'` (or whatever it currently is) → `'Recommended MCPs'`.
  - Empty / intro copy revamp: short blurb above the list reading *"Curated MCP server presets for PocketHands. Tap Install to add one to your private list — it runs in your isolated container. Tap Uninstall to remove."* Keep the existing 6-entry `kGlobalMcpCatalog` and per-row install/uninstall toggle untouched.
  - Per-row CTA: when an MCP is NOT installed, render `FilledButton('Install')`. When installed, render `OutlinedButton('Uninstall')`. Tapping Install hits the existing `POST /api/users/me/mcp_opt_ins/{name}` flow (already wired); on success, show a snackbar *"Installing [name] — your isolated container will be ready in ~30s"*. Tapping Uninstall calls `DELETE /api/users/me/mcp_opt_ins/{name}` with a confirmation dialog.
  - DBMCP edge case: this MCP is per-user-per-project (Category B in the isolation PRD's terminology), so its row gets a `subtitle: 'Requires per-project setup'` and the Install button pushes `/settings/dbmcp-projects` (also currently dark — wire it in here as well in the same commit since it's the same conceptual unit).
  - Register the route in `pockethands/lib/app.dart`:
    ```dart
    GoRoute(
      path: '/settings/mcp/recommended',
      name: GlobalMcpsScreen.routeName, // updated constant
      builder: (_, __) => const GlobalMcpsScreen(),
    ),
    GoRoute(
      path: '/settings/dbmcp-projects',
      name: DbmcpProjectsScreen.routeName,
      builder: (_, __) => const DbmcpProjectsScreen(),
    ),
    ```
  - Tests: mount the screen, expect 6 list entries with correct CTAs; tap Install on a sentinel row, expect `POST /api/users/me/mcp_opt_ins/sentinel`; tap Uninstall on an already-opted-in row, expect the confirmation dialog. (1 commit, ≤140 lines)

### Phase F — Server-side cleanup (1 commit, plus documentation for human handoff)

**T-RC-9**: Server-side deletion of the Community Catalog backend. PER `AGENTS.md` RULE 1, Ralph does NOT edit backend Python files directly on the Mac. Instead, Ralph writes:
  - `docs/COMMUNITY_CATALOG_REMOVAL_WSL_PATCH.md` — a runbook for Joseph to apply on WSL. It contains:
    - The exact `rm -rf` commands to delete the server overlay dir + tests dir.
    - The exact `app.py` patch to remove `app.include_router(...)` lines for the community routers.
    - The exact alembic-no-op explanation (no migrations needed; SQLite table can stay or be `DROP`ped manually).
    - A `curl` smoke-test: `curl -sS -o /dev/null -w '%{http_code}' https://oh.jeltechsolutions.com/api/users/me/mcp-community/submissions` MUST return 404 after deploy.
  - The runbook is the ONLY server-side deliverable from this PRD. Joseph applies it manually after Ralph completes Phases A-E and the Flutter PR merges.
  - The community SQLite table (`community_mcp_submissions`) is left in place; it's an isolated file that will simply never be read again. Joseph can DROP it at leisure.
  - (1 commit, ≤140 lines for the runbook markdown)

### Phase G — Verification + Sentinel review (1 commit)

**T-RC-10**: Verification (per Joseph's standing E2E policy — Ralph: NO emulator install + walkthrough):
  - `flutter analyze` clean (no warnings about dead imports, missing classes, etc.).
  - `flutter test` — all tests pass; new tests for AC-1..AC-10 cover the changes.
  - `flutter build apk` succeeds (build-only — do NOT install on emulator).
  - **Write `docs/test-reports/<date>-community-removal-joseph-e2e-script.md`** — a checklist Joseph will run after Ralph ships:
    1. Settings hub → "My MCP servers" tile exists at top, "Server resources (admin)" tile is hidden for non-admin.
    2. Tap "My MCP servers" → empty state with primary "Add MCP server" CTA + "Browse recommended" AppBar action HIDDEN (because `kRecommendedMcpsEnabled=false` by default).
    3. Add an MCP via the existing CRUD flow → list shows it.
    4. Open `/settings/mcp/recommended` via deep-link → screen exists with the 6 catalog entries (admins can use this even with the flag off, since the route is registered).
    5. `/settings/mcp-community` deep-link → 404 (gone).
  - Mark this checklist `[DEFERRED — Joseph runs E2E]` in the tracker. Ralph does NOT execute it.
  - Sentinel review on the consolidated diff with `agentSummary` describing what was deleted vs added.
  - Update `docs/POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` with a forward-link: *"Note: Phase 2 of this PRD was superseded by POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md (shipped <date>, commit <hash>)."*
  - (1 commit, ≤80 lines)

---

## §3 — Design notes for Ralph

### §3.1 — Why `GlobalMcpsScreen` instead of a new "Recommended" screen?

The isolation PRD already builds `GlobalMcpsScreen` with the exact UX we need (curated list, per-row install/uninstall, hits `mcp_opt_ins` endpoints). It just isn't wired into `app.dart` yet. Building a parallel "Recommended" screen would mean two screens doing the same job. The simplest move is to repurpose `GlobalMcpsScreen` — rename the constants and route, refresh copy. Phase E does exactly this in ≤140 lines.

If Ralph reads this and the isolation PRD's Phase 4 has NOT yet shipped, the screen still works (it calls the opt-in endpoints), it just creates SHARED containers until Phase 4 flips the reconciler. That's exactly why AC-7 mandates `kRecommendedMcpsEnabled=false` by default — Joseph controls the rollout.

### §3.2 — Why keep `McpCatalogScreen` (admin-only) instead of folding it into a hypothetical `McpAdminScreen`?

`McpCatalogScreen` shows live container status (green/red dot per MCP, "Reload catalog" button, log viewer) — these are operationally important for the maintainer. Folding it into `McpAdminScreen` is in scope for a future PRD, but doing it here doubles the diff size. AC-8 is the cheaper move: rename + admin-gate the existing screen so it stops confusing non-admin users without rebuilding it.

### §3.3 — Why isn't the Recommended list READING the YAMLs server-side?

The 6 catalog YAMLs live on the server filesystem (`pockethands/mcp-catalog/*.yml`). The most elegant design would be `GET /api/v1/mcp/recommended` returning a sanitized JSON view of the catalog. But:
  1. This PRD's budget is ≤10 commits, all client-side except the runbook.
  2. The isolation PRD's Phase 1 already adds privacy stripping to the existing `/api/v1/admin/mcp-catalog` endpoint — if we want a server-side recommended list, a future PRD can add `GET /api/v1/mcp/recommended` that returns the SAME data Phase 1 strips, minus admin-only fields. That's clean to add later.
  3. For v1, hardcoding 6 entries in `kGlobalMcpCatalog` is fine. The list changes infrequently (Joseph adds an MCP maybe once a month). When it does change, both the YAML and the constant get updated in the same commit — minor maintenance cost, big simplification.

### §3.4 — What about the `dbmcp_projects_screen.dart` route?

That screen ALSO exists in the codebase but is unwired (route not in `app.dart`). Phase E (T-RC-8) wires it as part of the DBMCP per-row CTA flow. The isolation PRD also touches DBMCP per-project setup — if Ralph finds a conflict (e.g. the isolation PRD added different copy on the same screen), prefer the isolation PRD's copy (it ran first; this PRD is downstream) and only modify the route registration.

### §3.5 — Migration concern: existing users with mcp_config.servers entries

NONE of this PRD modifies existing users' `mcp_config.servers` entries. CRUD on those continues to work in `McpGlobalScreen` (now "My MCP servers") with the same payload shape (`name/command/args/env`). The Recommended list ADDS entries via `mcp_opt_ins` (which writes `{url, headers}` shape entries), but never deletes or replaces existing stdio entries. The two coexist in the same `agent_settings.mcp_config.servers` list.

**Caveat for Ralph**: `McpService.fromJson` (lines 85-113 of `mcp_service.dart`) is STRICT about the schema — it requires `command` to be a non-empty string and returns `null` for entries missing it. URL-style entries written by `mcp_opt_ins` will FAIL this parse and be silently dropped from the list shown in "My MCP servers". This is actually fine for v1 (URL-style recommended-installs only show up in the Recommended screen, not the My MCPs screen), but Ralph MUST add a comment to `McpService.fromJson` explaining this and add a regression test asserting URL-style entries are tolerated (not dropped, not crashed) when the list is mixed. A proper unified view ("show me ALL my MCPs whether stdio or URL") is explicitly OUT of scope; it's a follow-up PRD that needs server-side opt-in endpoints to expose what's currently installed in a way the client can render uniformly.

---

## §4 — Risks & rollback

### §4.1 — "What if a user actually has a pending community submission?"

`mcp_community/storage.py` shows zero submissions ever made it through the never-wired Submit New form in production. The SQLite table is empty in practice. Risk: zero.

If a real submission exists (Ralph checks the live server before T-RC-9 ships — `sshpass ... wsl ... sqlite3 <db_path> 'SELECT COUNT(*) FROM community_mcp_submissions;'`), it pauses and surfaces the count. Joseph decides.

### §4.2 — "What if the per-user reconciler isn't ready when this PRD ships?"

AC-7's `kRecommendedMcpsEnabled` flag handles this. The Recommended screen renders for admins via direct deep-link only; non-admin users see no "Browse Recommended" affordance and have to type `/settings/mcp/recommended` themselves. So Recommended-install creates shared containers (the pre-isolation behaviour) until Phase 4 of the isolation PRD ships AND Joseph flips the flag — at which point new installs are per-user-isolated.

### §4.3 — Rollback

Each phase is independent and reversible by `git revert`:
  - Phase A → revert restores Phase 2 of the isolation PRD.
  - Phase B → revert restores the entire `mcp_community/` directory.
  - Phase C → revert restores the `MCP Catalog` tile for non-admins.
  - Phase D → revert restores the old `MCP — Global` label and removes the Recommended button.
  - Phase E → revert removes the wired routes (the screens revert to being dark scaffolding).
  - Phase F → the runbook is documentation only — no rollback needed unless Joseph applied it on WSL, in which case the `git revert` on the WSL openhands repo restores the routers.
  - Phase G → revert removes the test report + Sentinel commit; doesn't affect functional state.

---

## §5 — Open questions Ralph should NOT block on

1. **Should "Browse Recommended" be an AppBar action or a top-of-list banner?** Default: AppBar `IconButton(Icons.star_outline)` per AC-5. If Ralph thinks a banner is better, it can switch — but must keep the same flag gating and route push. UX-audit-style judgement OK.
2. **Should the "My MCP servers" screen show installed-from-Recommended entries differently?** Default: NO for v1 — they show in the Recommended screen with "Installed" status, and don't show in "My MCP servers" at all because they're URL-style and `fromJson` drops them silently. See §3.5 caveat. The proper unified view is a follow-up PRD.
3. **Should we leave `McpCatalogScreen`'s "Reload catalog" button alone or hide it behind a more explicit confirmation?** Default: leave alone; it's admin-only post-Phase-C, and admins know what reload means.

If Ralph hits ambiguity not covered here, ask via the Mac oracle. Do not silently choose.

---

## §6 — Non-goals (explicit)

- Multi-tenant MCP marketplace, sharing MCPs between users, public discovery. Permanently out.
- A "test connection" implementation that actually spawns the MCP and calls `tools/list`. Stubbed in T-RC-7; real implementation deferred to a follow-up PRD.
- Reading the catalog YAMLs server-side as the source of the Recommended list. See §3.3 — possible follow-up.
- Migrating existing `mcp_opt_ins`-installed URL-style entries to display in "My MCP servers". See §3.5 — possible follow-up.
- Touching the catalog YAMLs' contents — that's the isolation PRD's Phase 1.
- Touching the per-user reconciler — that's the isolation PRD's Phase 4.

---

## §7 — Definitions / glossary

- **"My MCP servers"** — user-facing label for `McpGlobalScreen` at `/settings/mcp`. Lists the user's per-user `agent_settings.mcp_config.servers` entries. CRUD via `McpService.getServers` / `saveServers`. Each entry is `{name, command, args, env}` (stdio style).
- **"Recommended MCPs"** — user-facing label for `GlobalMcpsScreen` at `/settings/mcp/recommended` (route renamed in T-RC-8). Curated list of 6 presets. Install via `POST /api/users/me/mcp_opt_ins/{name}` (writes `{url, headers}` style entries into `mcp_config.servers` via the isolation PRD's `_server_entry()` helper). Per-row Install/Uninstall toggles.
- **"Server resources (admin)"** — admin-only label for `McpCatalogScreen` at `/settings/mcp-catalog`. Operational view of running containers + "Reload catalog" button. Hidden from non-admin users via the Settings hub `Consumer` wrapping.
- **`kRecommendedMcpsEnabled`** — Dart `const bool` in `recommended_flag.dart`. Default `false`. Flipped to `true` after the isolation PRD's Phase 4 ships and the human owner verifies per-user containers work on WSL.

---

End of PRD. ~10 commits, all client-side except a server runbook for Joseph in T-RC-9.
