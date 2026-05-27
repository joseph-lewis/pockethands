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
