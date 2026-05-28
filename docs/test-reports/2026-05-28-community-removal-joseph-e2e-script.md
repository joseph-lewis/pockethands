# Community Catalog removal + Recommended MCPs — Joseph E2E script

> **Status: `[DEFERRED — Joseph runs E2E]`** — per the standing E2E policy, Ralph does
> NOT install the APK on an emulator, drive ADB taps, or sign into GitHub OAuth. This is
> the manual walkthrough Joseph runs **after** the Flutter PR for
> `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md` merges (and **before** flipping
> `kRecommendedMcpsEnabled` → `true`, which is gated on the isolation PRD's Phase 4).
>
> **PRD:** `.ralph/prd.md` (POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED)
> **Branch:** `ralph/20260528-033956` (T-RC-1 … T-RC-10)
> **Build verified by Ralph:** `flutter analyze` clean (this PRD's scope), `flutter test`
> green on all touched files (72 tests across 7 files), `flutter build apk --debug` ✓.

---

## Preconditions

- A debug or release build of the `ralph/20260528-033956` branch installed on a device/emulator.
- Two test accounts available: one **admin** (GitHub login that the OpenHands server treats
  as an MCP-catalog admin — `GET /api/admin/mcp_state.json` → 200) and one **non-admin**.
- `kRecommendedMcpsEnabled` is still `false` (default — see
  `pockethands/lib/features/settings/mcp/recommended_flag.dart`). Do NOT flip it for this run;
  the script verifies the flag-off behaviour.

---

## Checklist

### 1. Settings hub — tile placement + admin gating (AC-4, AC-8)

Sign in as the **non-admin** account → open Settings.

- [ ] **"My MCP servers"** tile is present and sits at the **top** of the AI & Agents section
      (above "Agent Config Sync"), with the `Icons.extension_outlined` glyph.
- [ ] **"Server resources (admin)"** tile is **hidden** (the old "MCP Catalog" tile must NOT
      appear for a non-admin).

Now sign out and sign in as the **admin** account → open Settings.

- [ ] **"Server resources (admin)"** tile **appears** (with `Icons.dns_outlined`).
- [ ] Tapping it opens the operational view; the AppBar reads **"Server resources (admin)"** and
      a subtitle notes it is *"Visible to administrators only."* No "Community Catalog" tile
      exists anywhere on this screen.

### 2. My MCP servers — empty state + flag-gated Recommended action (AC-4, AC-5, AC-7)

As a fresh account with **no MCP servers**, tap **"My MCP servers"**.

- [ ] AppBar title reads **"My MCP servers"**.
- [ ] Empty state shows **"No MCP servers yet"** + the isolation-privacy subtitle + a primary
      **"Add MCP server"** `FilledButton`.
- [ ] The **"Browse recommended"** AppBar star action is **HIDDEN** (because
      `kRecommendedMcpsEnabled = false` by default). It must NOT render — not merely be disabled.

### 3. Add an MCP via the existing CRUD flow (AC-4, regression)

- [ ] Tap **"Add MCP server"** → editor opens.
- [ ] Fill name + command + args, optionally env vars; tap **"Test connection"** →
      a SnackBar reads *"Test connection coming soon — placeholder result: OK"* (stub, T-RC-7).
- [ ] Save → the new server appears in the list.

### 4. Recommended MCPs — admin deep-link with flag off (AC-6, AC-9)

With the flag still `false`, navigate directly to **`/settings/mcp/recommended`** (deep-link /
debug nav — non-admins have no UI affordance to reach it while the flag is off, which is intended).

- [ ] Screen renders with AppBar title **"Recommended MCPs"** and the intro blurb about curated
      presets running in your isolated container.
- [ ] The **6** catalog presets render (sentinel, obsidian, mempalace, dbmcp, playwright,
      marionette) — each with an **"Install"** (`FilledButton`) when not installed, or
      **"Uninstall"** (`OutlinedButton`) when installed.
- [ ] The **dbmcp** row shows subtitle *"Requires per-project setup"* and its Install button
      routes to `/settings/dbmcp-projects` (not a direct opt-in POST).
- [ ] (Optional, only after Phase 4 lands + flag flipped) Tapping Install on, e.g., the sentinel
      row fires `POST /api/users/me/mcp_opt_ins/sentinel` and shows the
      *"Installing sentinel — your isolated container will be ready in ~30s"* SnackBar.

### 5. Community Catalog is gone (AC-1, AC-2, AC-3)

- [ ] Deep-link **`/settings/mcp-community`** (and `/submit`, `/submissions/:id`, `/admin`,
      `/admin/:id`) → routes do NOT resolve (go_router falls through to its not-found page).
- [ ] No "Community Catalog" copy appears anywhere in the app.
- [ ] **Server side (after Joseph applies `docs/COMMUNITY_CATALOG_REMOVAL_WSL_PATCH.md` on WSL):**
      `curl -sS -o /dev/null -w '%{http_code}' https://oh.jeltechsolutions.com/api/users/me/mcp-community/submissions`
      returns **404**.

---

## Notes

- AC-1's "route is gone" guarantee is also enforced automatically at build time: the route-name
  constants were deleted (any survivor is a `dart analyze` error) and
  `test/mcp_community_routes_gone_test.dart` asserts no `mcp-community` path survives in the live
  GoRouter table.
- The server-side deletion (overlay dir + `app.py` router lines + optional `DROP TABLE`) is a
  **human-owner action** documented in `docs/COMMUNITY_CATALOG_REMOVAL_WSL_PATCH.md` — Ralph does
  not edit backend Python on the Mac (AGENTS.md rule 1).
- Do not flip `kRecommendedMcpsEnabled` to `true` until the isolation PRD's Phase 4 (per-user
  reconciler, `OH_PER_USER_RECONCILER_ENABLED=1`) is verified live; otherwise "Install" still
  creates shared containers (PRD §4.2).
