# Knowledge Store Health Fix

> **PRD:** `.ralph/prd.md` (POCKETHANDS_KNOWLEDGE_HEALTH_FIX) — "PocketHands — Knowledge Store Health Fix".
> **Ships as:** OpenHands app image `v21`.
> **Status:** server + Flutter code complete; deploy (T-KH-S7) and live emulator verification (T-KH-F3) pending live WSL access.
> **Diagnosed:** 2026-05-27 ~08:55 NZST during the E2E QA sweep (see `docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md` and `.ralph/iterations/iter-020/agent.log`).

## What this fixes

The **Settings → Knowledge Store Health** screen in the Flutter app showed **both** stores
(Obsidian + MemPalace) as **RED** ("unreachable" / "no data"), even though the underlying
data and containers were healthy. The screen was telling the truth — the *server-side*
`/api/v1/admin/knowledge-health` probe was misconfigured and could not see the data that
exists on disk. This is a **UX-trust** bug, not a functional outage: the Knowledge Store
Health screen is informational only; no chat / agent / OAuth flow depends on it.

## The three root-cause bugs

1. **Wrong MemPalace DB filename.** The server read
   `…/mempalace-data/knowledge_graph.sqlite3` — an April-26 empty *stub* (36 KB, no
   `drawers` table). The **real** DB is `chroma.sqlite3` (~23 MB, the current upstream
   Chroma-backed schema). `SELECT COUNT(*) FROM drawers` raised
   `OperationalError: no such table: drawers` → card rendered RED "no data".
2. **Obsidian vault not in the container.** The server stat'd a Mac path
   (`/mnt/c/Users/MVRAdmin/Documents/Obsidian/JoeDefault`) that isn't bind-mounted inside
   the container, and probed `host.docker.internal:27124` for Obsidian.app (which runs on
   the Mac, not the Windows/WSL host) → connection refused → card rendered RED
   "unreachable". The vault is **intentionally local to the Mac** (privacy; nothing for an
   attacker to exfiltrate if the server is compromised).
3. **Two MemPalace schemas in the wild.** Legacy (`knowledge_graph.sqlite3`, custom
   `drawers` table) vs. current upstream (`chroma.sqlite3`, Chroma collections). Phase-G
   code was written against the legacy schema; the upstream migration to Chroma orphaned
   the old stub. The probe had no way to tell which schema was on disk.

## The fix shape

### Server overlay — `.pockethands-patches/v0/openhands/server/knowledge_health/router.py`

- **Fix #1 — DB filename + schema auto-detect.** New `MEMPALACE_DB_CANDIDATES`
  (`chroma.sqlite3` → `knowledge_graph.sqlite3` → `mempalace.db`, ordered),
  `_detect_mempalace_schema()` (opens **read-only** `file:…?mode=ro`, `timeout=2`,
  classifies by table set: `embeddings`/`collections`/`chroma_*` → `chroma`; `drawers` →
  `legacy`; else `unknown`), and `_resolve_mempalace_db()` (`@lru_cache(maxsize=1)`):
  `OH_MEMPALACE_DB_PATH` override (used only if the file exists **and** passes the
  schema-marker check, else WARN + fall back to auto-detect) → first matching candidate →
  legacy default + `'unknown'`. Cache invalidated on `SIGHUP` via a module-import-time,
  idempotent, handler-chaining `_register_sighup_handler()`.
- **Fix #2 — Obsidian `local_only` mode.** New `OH_OBSIDIAN_MODE`
  (`local_only` default | `server_mounted` | `mac_tailscale_probe`). `local_only` returns
  a static privacy-preserving summary with `reachable: true` and **no** filesystem/HTTP
  probe. `server_mounted` keeps today's stat-the-vault behaviour. `mac_tailscale_probe`
  raises `NotImplementedError` (guards the contract; surfaced as 503). Back-compat: a
  legacy `OH_OBSIDIAN_VAULT_PATH` set with no explicit mode resolves to `server_mounted` +
  a one-time WARN (PRD §8.6).
- **Response contract `schema_version: 2` + graceful 503.** The route handler stamps
  `schema_version` on every response and wraps the body in `try/except` that **re-raises
  `HTTPException`** (so the 401 from `_require_user_id` is preserved) and degrades any
  other exception to a **503** `{schema_version, error: "knowledge_health_unavailable",
  detail}` — never a 500.

### Deploy surface (server)

- `server/secrets/openhands-app.env.example` — documents the 4 new **optional** keys
  (`OH_OBSIDIAN_MODE`, `OH_OBSIDIAN_VAULT_PATH`, `OH_MEMPALACE_DB_PATH`,
  `OH_MEMPALACE_PALACE_PATH`); no real secrets.
- `server/systemd/openhands-app.service.template` — committed **reference** template
  threading the 4 `-e OH_*=${OH_*}` lines (alphabetical) into the `docker run` block. The
  *live* unit lives only on the WSL host and is never committed.
- `.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh` — idempotent
  env-file updater (append-if-absent, preserves operator overrides, enforces `0600` +
  `claude:claude`, **never echoes file contents**, injectable `SSH_RUNNER` transport for
  unit testing).

### Flutter client

- `knowledge_health_service.dart` — response model bumped to v2: `schemaVersion`
  (defaults to `1` when absent), Obsidian `mode`/`reachable`/`summary`, MemPalace
  `schemaDetected`/`wingCount`; legacy fields made nullable; parser tolerant of missing
  keys and unknown `mode` strings (→ `KnowledgeHealthObsidianMode.unknown`); reads renamed
  v2 mempalace keys (`drawer_count`, `last_added_iso`, `age_hours`, `warning`) alongside
  their v1 names. Refresh sends `Cache-Control: no-store`.
- `knowledge_health_screen.dart` — `_chipColorForObsidian()` / `_chipColorForMempalace()`
  implement the §5.B chip-color matrix (local-only → green; unknown schema → yellow, not
  red; chroma/legacy age ladder <36h green / 36–168h yellow / >168h red); info-icon
  `SimpleDialog`s; no widget-tree restructure.
- `knowledge_health_strings.dart` — extracted user-facing copy (localisation seam).

## Test status

- pytest `.pockethands-patches/v0/tests/knowledge_health/` — 58 tests (50 existing + 8
  new, plus the 503/candidate-list extras) pass on the deployed image (fastapi is absent
  on the Mac, so prior iters exercised the real router via a stub harness + `--co`).
- `flutter test test/features/settings/knowledge_health/` → 10 passed; `flutter analyze`
  clean.
- Sentinel holistic review (iter-010, T-KH-X1): verdict **pass**, confidence 1.0, 0
  findings (runId `xk3ntiqde91j40wxcvgm2xl5`).

## Known open item — `_gather_mempalace()` v2 wiring (gates T-KH-S7 / T-KH-F3)

The auto-detect helpers (`_resolve_mempalace_db()` / `_detect_mempalace_schema()`) are
implemented and unit-tested, **but `_gather_mempalace()` was not refactored to call them**
— it still uses the old `_mempalace_db_path()` + `SELECT COUNT(*) FROM drawers` and emits
the **v1** mempalace shape (`total_drawers`, `mining_warning`). PRD §3.A.4 specifies this
wiring, but **no §7 tracker task owns it** (iter-004 deferred it as out-of-scope and
test-breaking — the 50 existing endpoint tests assert the v1 key names).

**Consequence:** a freshly deployed `v21` server would still emit the v1 mempalace shape,
so the Flutter MemPalace card renders via its v1 legacy ladder (`schemaDetected == null`),
and the §0 success criterion (`mempalace.schema_detected="chroma"`, `drawer_count>0`)
would **not** be met — meaning **T-KH-S7's smoke test would fail** and **T-KH-F3's live
verification** would not show the intended green-with-drawer-count card. The Flutter client
is forward-compatible (it tolerates v1), so nothing crashes — the screen is simply not yet
"fixed" end-to-end on the MemPalace side until the server emits v2.

**Recommended next step (for a future iter / oracle question):** add a server task that
wires `_gather_mempalace()` to `_resolve_mempalace_db()` and emits the v2 mempalace keys
(`schema_detected`, `drawer_count`, `wing_count`, `last_added_iso`, `age_hours`,
`warning`) per PRD §1.1/§1.4, updating the affected existing tests — and sequence it
**before** T-KH-S7. Until then T-KH-S7 and T-KH-F3 are blocked.

## Out-of-scope fence (PRD §9 — do not cross without a meta-fence question)

Do **not**: modify the upstream `oh-mcp-mempalace`/`oh-mcp-obsidian` containers; add a new
mining cron; change MemPalace's on-disk format; delete `knowledge_graph.sqlite3` from the
host; touch `host_diagnostics/`; relax auth on `/api/v1/admin/knowledge-health`; touch
OAuth state / per-user dirs; or upgrade dependencies.

## References

- PRD: `.ralph/prd.md` (POCKETHANDS_KNOWLEDGE_HEALTH_FIX)
- Prior art / structure: `docs/POCKETHANDS_OAUTH_HARDENING.md`
- Bug-trace inputs: `.ralph/iterations/iter-020/agent.log` (E2E sweep, 2026-05-27)
- Live router: `/app/openhands/server/knowledge_health/router.py` (in `openhands-app`)
- Overlay source: `.pockethands-patches/v0/openhands/server/knowledge_health/router.py`
