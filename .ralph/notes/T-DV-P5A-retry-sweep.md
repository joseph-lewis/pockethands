# T-DV-P5A retry — de-risk grep-sweep (iter-018, 2026-05-29)

Per Joseph's human answer to Q-20260528T142743Z (APPROVE bounded v22 fix, de-risk
grep-sweep FIRST). Goal: catch any *second* hidden missing-COPY before the rebuild,
so v22 doesn't crash prod a second time.

## Method

On WSL, grepped every `from openhands.{server,app_server}.X import` in the overlay
boot path (`app_server/app.py`, `ralph_runner_profile.py`, and the 6 new/modified
server modules) and cross-checked each module against:
  (base v21 image modules)  ∪  (the CORRECTED Dockerfile.v22 COPY set:
   auth, mcp_catalog, mcp_community, mcp_opt_ins, sentinel_sync, settings + app.py
   + ralph_runner_profile.py).

## Findings

### 1. `openhands.server.mcp_community` — REAL boot landmine (the attempt-1 crash). FIXED.
- `app.py:138-139` imports `admin_router` / `user_router` from it at module top-level.
- Absent from base v21; the original Dockerfile.v22 (21 COPY lines) omitted it.
- The CORRECTED PRD §4 spec adds block `B2. mcp_community/` (2 COPY + 1 RUN) → 23 COPY
  lines. This iter regenerates Dockerfile.v22 from the corrected spec. RESOLVED.

### 2. `openhands.server.billing` — shipped overlay module, NOT a boot dependency. OUT OF SCOPE.
- The overlay ships a full `openhands/server/billing/` (9 files: storage.py, stripe_webhook.py,
  routes_admin/user.py, config.py, models.py, schemas.py, __init__.py, README.md).
- Absent from base v21; NOT in the Dockerfile.v22 COPY set; NOT in T-DV-P1B's expected
  server-subdirs list. → The PRD author intentionally omits billing from v22.
- **Why it does NOT crash boot:** `app.py` does NOT import billing. The ONLY references to
  `openhands.server.billing` outside the module itself are in `mcp_community/config.py:83,90`
  — and both are **guarded late-imports inside `try: ... except: pass` blocks inside functions**
  (community-submit entitlement check via Stripe), so mcp_community degrades gracefully when
  billing is absent. No module-level import of billing exists on the boot path.
- **Decision:** do NOT add a billing COPY block (would exceed PRD §4 scope + Joseph's specific
  mcp_community-only approval). billing stays a dormant, out-of-scope overlay module for v22.

### 3. app_server flags (config, middleware, static, version, agent_settings_part2) — FALSE POSITIVES.
- Base v21 ships these as `.py` FILES (`config.py`, `middleware.py`, `static.py`, `version.py`,
  `agent_settings_part2.py`). The sweep's exact-line verdict logic missed the `.py` suffix, and
  the regex `[a-z_]+` truncated `agent_settings_part2` → `agent_settings_part` at the digit.
  All present in base. Not missing.

## Verdict

**CLEAN for boot** — the only true boot-relevant missing module (mcp_community) is covered by the
corrected PRD §4 spec. billing is intentionally dormant/out-of-scope and not a boot import.

## Hard gate

The mandatory in-container import smoke (Phase 3.3) is the definitive boot-safety check and runs
BEFORE any production restart:
  `docker run --rm pockethands-openhands:e3d9abf-patches-v22 \
     python -c 'from openhands.app_server.app import app; print("imports OK")'`
This executes ALL top-level transitive imports of the boot path. If billing (or anything) is
actually needed at boot, it fails here WITHOUT touching production, and this analysis is revisited.
If it passes, billing's absence is empirically confirmed harmless and the v22 restart proceeds.
