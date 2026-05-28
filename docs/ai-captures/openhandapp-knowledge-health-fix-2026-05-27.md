---
title: OpenHandApp — Knowledge Store Health Fix
date: 2026-05-27
project: OpenHandApp / PocketHands
tags: [ai-capture, pockethands, knowledge-health, mempalace, obsidian, ralph]
prd: POCKETHANDS_KNOWLEDGE_HEALTH_FIX
ships_as: openhands-app image v21
obsidian_target: Inbox/AI-Captures/openhandapp-knowledge-health-fix-2026-05-27.md
note: >
  Committed fallback. The Obsidian local REST API was unreachable during Ralph
  iter-010 (T-KH-X1), so this AI-capture was written to the repo for durability.
  Re-publish verbatim to the Obsidian vault path above when the service is back
  (see the FOLLOW-UP tracker line in .ralph/tracker.md).
---

# OpenHandApp — Knowledge Store Health Fix (2026-05-27)

Captured by Ralph iter-010 (task T-KH-X1). Server + Flutter code complete; the
WSL deploy (T-KH-S7) and live emulator verification (T-KH-F3) remain pending
live access — and are additionally **blocked** on an un-owned server wiring step
(see the future-Ralph tip below).

## The user-visible symptom

The Flutter app's **Settings → Knowledge Store Health** screen showed **both**
cards — Obsidian and MemPalace — as **RED** ("unreachable" / "no data") even
though the Docker containers (`oh-mcp-obsidian`, `oh-mcp-mempalace`) were running
healthy and the data existed on disk. The screen was *telling the truth*: the
server's `/api/v1/admin/knowledge-health` probe was misconfigured and couldn't
see the data. It's a **UX-trust** bug, not an outage — the screen is purely
informational; no chat/agent/OAuth flow depends on it (which is why it went
unnoticed until the E2E sweep).

## Bug-trace (PRD §0.1, observed 2026-05-27 08:55 NZST on oh.jeltechsolutions.com)

1. Flutter `GET /api/v1/admin/knowledge-health` (Bearer JWT).
2. Server `_gather_obsidian()` stat'd `/mnt/c/.../Obsidian/JoeDefault` — **not
   mounted** inside the container → size 0, last-write None; then probed
   `host.docker.internal:27124` for Obsidian.app — **connection refused** (the
   Mac runs Obsidian, not the Windows/WSL host) → `reachable: false` →
   Flutter renders RED "unreachable".
3. Server `_gather_mempalace()` opened
   `…/mempalace-data/knowledge_graph.sqlite3` — a **36 KB April-26 stub** (no
   `drawers` table). `SELECT COUNT(*) FROM drawers` →
   `OperationalError: no such table: drawers` → Flutter renders RED "no data".
4. The **real** DB sat right next to it: `chroma.sqlite3`, ~23 MB, modified
   2026-05-26 — the current upstream **Chroma**-backed schema.

## The three root-cause bugs

1. **Wrong DB filename.** Code read the legacy `knowledge_graph.sqlite3` stub;
   the live data is in `chroma.sqlite3`.
2. **Obsidian vault not server-visible (by design).** Mac-local vault, never
   bind-mounted; the in-container HTTP probe to Obsidian.app could never succeed.
   Keeping it local is a *feature* (privacy; nothing to exfiltrate if the server
   is pwned).
3. **Two MemPalace schemas coexist.** Legacy single-file (`drawers` table) vs.
   current Chroma (`embeddings`/`collections`/`chroma_*`). Phase-G code only knew
   the legacy schema; the upstream Chroma migration orphaned the old stub.

## The fix shape

- **Fix #1 (server):** `_resolve_mempalace_db()` (lru_cached, SIGHUP-invalidated)
  + `_detect_mempalace_schema()` auto-detect across an ordered candidate list
  (`chroma.sqlite3` → `knowledge_graph.sqlite3` → `mempalace.db`), read-only
  (`mode=ro`, `timeout=2`), classified by table set. `OH_MEMPALACE_DB_PATH`
  override is honoured only if it exists *and* passes the schema check (a broken
  explicit setting was the original sin), else WARN + fall back.
- **Fix #2 (server):** `OH_OBSIDIAN_MODE=local_only` (new default) returns a
  static, privacy-preserving summary with `reachable: true` and **no** probe.
  `server_mounted` keeps legacy behaviour; `mac_tailscale_probe` is reserved
  (raises `NotImplementedError` → 503). Legacy `OH_OBSIDIAN_VAULT_PATH` without a
  mode → `server_mounted` + one-time WARN.
- **Contract:** `schema_version: 2` stamped on every response; route handler
  re-raises `HTTPException` (preserving the 401) and degrades any other error to
  a **503** (never 500).
- **Flutter:** v2 response model (all legacy fields nullable; tolerant of missing
  keys + unknown enum values; reads v2 mempalace keys with v1 fallback);
  chip-color matrix (local-only → green, unknown schema → yellow not red,
  age ladder for chroma/legacy); info-icon dialogs; Refresh sends
  `Cache-Control: no-store`.
- **Deploy:** 4 new optional env keys documented in `openhands-app.env.example`,
  threaded through the systemd `docker run` block, applied idempotently by
  `apply_knowledge_health_env.sh` (never echoes secrets). Ships as image `v21`.

## ⚠️ Future-Ralph tip (read this first if Knowledge Health is red)

> **If you see the Knowledge Health screen red, check `_resolve_mempalace_db()`
> first — the MemPalace DB-filename auto-detect is the most common failure mode.**
> The real DB is `chroma.sqlite3` (~23 MB), not the orphaned
> `knowledge_graph.sqlite3` stub.

**Also — the known open gap that blocks the deploy:** the auto-detect helpers are
implemented + unit-tested, but **`_gather_mempalace()` was never wired to call
them.** It still uses the old `_mempalace_db_path()` + `SELECT COUNT(*) FROM
drawers` and emits the **v1** mempalace shape (`total_drawers`,
`mining_warning`). PRD §3.A.4 specifies the wiring but **no §7 task owns it**
(iter-004 deferred it: refactoring it would break the 50 existing endpoint tests
that assert v1 key names). Consequence: a deployed v21 server still emits v1, so
T-KH-S7's smoke test (`schema_detected="chroma"`, `drawer_count>0`) fails and
T-KH-F3's live card won't show the intended green-with-count state. The Flutter
client is forward-compatible (it tolerates v1, nothing crashes) — but the
MemPalace side isn't "fixed" end-to-end until the server emits v2.

**Next step:** add a server task that wires `_gather_mempalace()` →
`_resolve_mempalace_db()` and emits the v2 keys (per PRD §1.1/§1.4), updating the
affected existing tests, and sequence it **before** T-KH-S7. Until then T-KH-S7
and T-KH-F3 stay blocked.

## References
- Repo doc: `docs/KNOWLEDGE_HEALTH_FIX.md`
- PRD: `.ralph/prd.md` (POCKETHANDS_KNOWLEDGE_HEALTH_FIX)
- Sentinel holistic review: runId `xk3ntiqde91j40wxcvgm2xl5` (pass, 0 findings)
- E2E sweep report: `docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md`
