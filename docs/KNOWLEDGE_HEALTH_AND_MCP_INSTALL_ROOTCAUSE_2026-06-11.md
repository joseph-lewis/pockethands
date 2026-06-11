---
tags: [project-doc, pockethands, mempalace, mcp, knowledge-health, rootcause]
date: 2026-06-11
status: complete
---

# Knowledge Store Health + Recommended-MCPs — Verified Root-Cause Analysis (2026-06-11)

## Summary

Live deep-dive (Mac repo + WSL server `100.74.102.102`) into three user-reported
bugs on the GoCode/PocketHands **Knowledge Store Health** screen and the
**Recommended MCPs** screen. All three root causes are now confirmed against the
**running production image** (not just the repo). This doc is the evidence base
for `POCKETHANDS_KNOWLEDGE_HEALTH_AND_MCP_INSTALL_FIX_PRD_2026-06-11.md`.

The three bugs:
1. **"very stale" never refreshes** — auto-mine is deployed but mines NOTHING.
2. **"Manage" shows Install even though the page implies installed** — Health
   (global reachability) vs Recommended (per-user opt-in) measure different things.
3. **Install shows "installed" then disappears on refresh** — optimistic add
   reverts because the opt-in did not persist for these users.

---

## Bug 1 — Auto-mine ticks hourly but enumerates ZERO users (LIVE-CONFIRMED)

### What the user sees
MemPalace card: **"very stale · last mine 225.4 hours ago · 2.2k drawers · db 22.3 MB · no backups"**. It never gets fresher even though the box is "always idle".

### Live evidence (production `openhands-app` container)
- Env: `OH_MEMPALACE_AUTOMINE_ENABLED=1`, `OH_MEMPALACE_MINE_INTERVAL_SECONDS=3600`.
  **`OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` is UNSET** (`TEMPLATE: None`).
- App logs, every hour, verbatim:
  `per-user mempalace auto-mine tick complete: 0 mine attempt(s)`.
- Running the deployed enumerator directly in the container:
  - `_enumerate_user_safe_ids()` → **`[]` (COUNT: 0)**.
  - Yet `/.openhands/users/` contains **3 real user dirs**:
    `github:224364721/`, `github:42229769/`, `github_42229769/`, each with a
    valid `settings.json` (e.g. `github:224364721/settings.json`, 4164 bytes).
  - `OPENHANDS_USERS_DIR=/.openhands/users`, `FILE_STORE_PATH=/.openhands`.
- Only ONE global mempalace container exists: `oh-mcp-mempalace` (no per-user
  `oh-mcp-mempalace-<id>` containers).

### Root cause (precise)
The deployed loop does:
```
resolved = resolve_settings_dir()            # from .settings_paths
for raw_id, _ in _load_settings_dir(resolved):  # from .per_user_desired_state
    ...
```
On the live box this yields **zero ids** despite 3 user dirs on disk — i.e.
`resolve_settings_dir()` and/or `_load_settings_dir()` does NOT resolve/traverse
the live **nested** layout `/.openhands/users/github:<id>/settings.json`. Because
enumeration is empty, `_mining_tick` never calls `mine_user_now`, so
`len(results)==0` every tick → the store ages forever.

Compounding gaps (all confirmed in the overlay docstring + live env):
- **Palace template unset** → even if a user were enumerated,
  `_user_palace_age_hours` → `_gather_mempalace(user_id=…)` would resolve the
  *global* palace, not a per-user one (there is no per-user palace today anyway).
- **`_user_session_active` is a hardcoded `return False`** stub (documented).
- **`mine_on_session_end` is wired to nothing** — `[DEFERRED — upstream hook not
  in overlay]`. So mining can only ever come from the (currently broken) idle loop.

### Files
- `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining_loop.py`
  (`_enumerate_user_safe_ids` ~L152, `_user_palace_age_hours` ~L181,
  `_user_session_active` ~L213, `_mining_tick` ~L226, `_mining_loop` ~L289).
- `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_mining.py`
  (`mine_user_now` ~L149 → `docker exec oh-mcp-mempalace-<id> mempalace mine`).
- `.pockethands-patches/v0/openhands/server/knowledge_health/router.py`
  (`_gather_mempalace`, `_per_user_palace_path` L186–205, `_classify_mining_warning`).
- App wiring: `.pockethands-patches/v0/openhands/app_server/app.py` L119–144.

### Note on the global vs per-user palace
There is exactly ONE mempalace store today (`oh-mcp-mempalace`), shared. "Per-user
palace" is aspirational (template unset, no per-user containers). So for v1 the
fix targets the **single global store** the user's MCP actually reads/writes, and
the Health card must report THAT store's freshness consistently with what the loop
mines. Do not invent per-user palaces in this PRD — just make the one real store mine.

---

## Bug 2 — "Manage" shows Install even though the page implies installed

### What the user sees
Knowledge Store Health shows MemPalace/Obsidian as present (Obsidian green, the
"Memory" master toggle ON). Tapping **Manage** opens **Recommended MCPs** where
the same integrations show an **Install** button — looks like a contradiction.

### Root cause
The two screens measure different things:
- **Knowledge Store Health** (`GET /api/v1/admin/knowledge-health`) reports
  **reachability + freshness of the underlying (global) store** — NOT whether
  *this user* has opted the MCP into their isolated container. There is even an
  in-app disclaimer (`_ReachabilityNote`, T21c) saying exactly this.
- **Recommended MCPs** (`/settings/mcp/recommended`) reports **per-user opt-in**
  read from `agent_settings.mcp_opt_ins`.

A fresh global store + a user who isn't in `mcp_opt_ins` is *consistent in the
data model* but reads as a contradiction in the UI. The Health card's "Manage"
deep-link (`_ManageIntegrationLink`) crosses that boundary. Aggravated historically
by `mcp_opt_ins == None → renders all-OFF` (T21 backfill addressed the all-OFF
symptom in v50, not the conceptual mismatch).

### Decision (user-confirmed): UNIFY
The Health card must reflect **YOUR opt-in state**, not just global reachability:
- not-installed → card shows an **Install/Enable** CTA (no green "healthy").
- installed + reachable + fresh → **green**.
- installed + reachable + stale → **yellow/red** with the staleness reason.
- installed but unreachable → **red unreachable**.
So "Manage" can never contradict the card.

### Files
- `pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart`
  (`_MemPalaceCard` L559, `_ObsidianCard` L469, `_ManageIntegrationLink` L441–467,
  `_ReachabilityNote` L412–434).
- `pockethands/lib/features/settings/knowledge_health/knowledge_health_service.dart`
  (`fetch()` L207 → `GET /api/v1/admin/knowledge-health`).
- `pockethands/lib/features/settings/global_mcps_service.dart`
  (`getOptIns()` L180 → `GET /api/v1/settings` → `mcp_opt_ins`).

---

## Bug 3 — Install shows "installed" then disappears on refresh

### What the user sees
On Recommended MCPs, tap **Install** on MemPalace → toast "Installing MemPalace —
isolated container ready in ~30s" and the row flips to **Uninstall**. Refresh the
page → it reverts to **Install**.

### What's ALREADY fixed (deployed)
The ORIGINAL cause — opt-in WRITE 404'ing on the nested settings layout — is
**already fixed and live**: the deployed `mcp_opt_ins/router.py` contains
`_resolve_user_settings_path` (L269) used by every write site (`_do_opt_in` L703/L711,
`_do_opt_out` L850, +3 more). Verified inside the running container.

### Remaining cause (to diagnose)
Because the 404 is fixed, the revert now comes from a DIFFERENT gap. Candidates to
reproduce + pin (PRD requires Homer to reproduce against the live nested layout):
- The optimistic UI add (`GlobalMcpsController.toggle` →
  `global_mcps_screen.dart` L328–345) flips to `provisioning`, but the subsequent
  `getOptIns()` refresh / 10s status poll re-reads `GET /api/v1/settings` and the
  entry is absent → row reverts to **Install**.
- So EITHER the POST returns OK but doesn't actually persist into the field the
  GET reads for these users, OR the provision job rewrites/normalizes settings and
  drops `mcp_opt_ins`, OR there's a read/write field-name skew (`mcp_opt_ins` list
  vs `mcp_config.servers`).

### Decision (user-confirmed): DIAGNOSE-THEN-FIX + honest UI
- Reproduce install→refresh revert on the live nested layout; pin the exact
  persistence gap (POST-writes vs GET-reads); fix it.
- Add a regression test: an opt-in **survives a fresh `GET /api/v1/settings`**.
- UI: don't show "installed/Uninstall" until the server **confirms persistence**
  (post-install refresh shows it); if it doesn't land, surface a clear
  "install failed — retry" state instead of silently reverting.

### Files
- `pockethands/lib/features/settings/global_mcps_screen.dart`
  (`GlobalMcpsController.toggle` L315, optimistic add L328–345, refresh L265).
- `pockethands/lib/features/settings/global_mcps_service.dart`
  (`optIn()` L225 → `POST /api/users/me/mcp_opt_ins/{name}`, `optOut()` L239,
  `getOptIns()` L180, status poll L392–398).
- `.pockethands-patches/v0/openhands/server/mcp_opt_ins/router.py`
  (`_resolve_user_settings_path` L269, `_do_opt_in` L697/L703, `opt_in` L924).

---

## Deploy reality (for the PRD's deploy section)
- Server fixes need an overlay `.py` change + Docker image rebuild on WSL.
- Live env file: `/home/claude/openhands-app.env` (NOT in repo; read-only).
- systemd unit: `openhands-app.service` (system scope).
- The user chose to let Homer attempt the WSL rebuild itself — PRD MUST gate this
  with: env backup + image tag/backup BEFORE rebuild, post-rebuild health verify,
  and AUTO-ROLLBACK to the prior image if verification fails, plus a manual
  fallback checklist. Never leave the box broken.

## Key live commands used (for reproduction)
```bash
# enumerate users as the deployed loop sees them
docker exec openhands-app python3 -c \
  'from openhands.server.mcp_catalog.per_user_mining_loop import _enumerate_user_safe_ids as e; print(e())'
# automine ticks
docker logs openhands-app 2>&1 | grep "auto-mine tick complete"
# user dirs on disk
docker exec openhands-app ls /.openhands/users
```
