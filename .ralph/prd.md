# PocketHands — Knowledge Store Health Fix

> **Status:** Draft for Ralph (queued 2026-05-27).
> **Scope:** The `Knowledge Store Health` screen in the Flutter app currently shows **both** stores (Obsidian + MemPalace) as RED ("unreachable" / "no data"). The Docker containers `oh-mcp-obsidian` and `oh-mcp-mempalace` ARE running healthy on WSL — the screen is telling the truth: the server-side `/api/v1/admin/knowledge-health` endpoint is misconfigured and cannot see the data that exists on disk. This PRD fixes three concrete bugs (a wrong default DB filename, a missing vault bind-mount, a useless reachability probe), introduces sensible env-var overrides on the systemd unit, updates Flutter copy so the screen explains what it's checking, ships an idempotent migration that auto-detects the right MemPalace DB filename, and deploys as image `v21`.
> **Origin:** Diagnosed 2026-05-27 ~08:55 NZST during the E2E QA sweep (PRD §4.17 Knowledge Health screen review). Root-cause trace lives in `.ralph/iterations/iter-020/agent.log` and is summarised in §0.1 below. Three distinct bugs compound into one user-visible "both red" failure mode.
> **Out of scope:**
>   - Wholesale redesign of the `Knowledge Store Health` screen UX (current card layout stays; we only update copy + add tooltips).
>   - Adding NEW knowledge backends (no new MCP servers).
>   - Mac→WSL automatic Obsidian vault sync (decided against in §1.3 — we drop the in-container vault probe entirely and tell the user Obsidian is local-only on the Mac). A future PRD can introduce launchd-based sync IF the user later asks for it.
>   - Mining new MemPalace drawers (the existing nightly `mempalace mine` cron on the Mac keeps doing its job — this PRD only fixes the SERVER's view of the resulting DB).
>   - Touching the `oh-mcp-obsidian` or `oh-mcp-mempalace` MCP server containers themselves — those are upstream MCP servers we don't fork. This PRD only changes the OpenHands-app server's health-CHECK code that probes them.
> **Working directory for all patches:** `.pockethands-patches/v0/openhands/server/knowledge_health/` on the Mac repo (per AGENTS.md rule 1 — NEVER edit live `/openhands/...` Python on Mac. The patch overlay already exists from PocketHands Phase G — Ralph extends it). All changes land as overlay patches that the WSL rebuild flow bakes into image `v21`.
> **Test directory:** `.pockethands-patches/v0/tests/knowledge_health/` (already exists, 283 lines, 50 tests passing). New tests get appended — do NOT delete or rename existing tests.
> **Flutter touch points:** `pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart` + `knowledge_health_service.dart`. Copy changes only — no widget tree restructure.

---

## §0 — What "done" looks like

When this PRD is fully merged + image `v21` is deployed to WSL + the user taps **Refresh** on the Knowledge Health screen:

1. **MemPalace card is GREEN.** It shows the real drawer count (~hundreds, from the 23MB `chroma.sqlite3` already mined into the user's `joseph-lewis` wing), the real DB size (~23 MB), and a recent `last_added` timestamp (≤36h from the last successful `mempalace mine` cron tick).
2. **Obsidian card is GREEN-but-informational** — explicitly says "local to your Mac (not server-mounted)" and shows a useful summary: Mac vault path + a note that the server cannot reach it, with a tooltip explaining why this is by-design (privacy, no server-side copy of your notes). The "unreachable" red badge is GONE.
3. **The screen never shows "DB unreadable: no such table: drawers" again** — the auto-detect logic in `_mempalace_db_path()` (§3 Fix #1) finds the correct DB filename regardless of which schema variant the upstream MemPalace shipped.
4. **`openhands-app.env` has 4 new keys** (`OH_OBSIDIAN_MODE`, `OH_MEMPALACE_DB_PATH`, `OH_MEMPALACE_PALACE_PATH`, `OH_OBSIDIAN_VAULT_PATH`) documented in `server/secrets/openhands-app.env.example`. The systemd unit threads them through to the container.
5. **All existing knowledge_health tests still pass** (50 tests, no skips, no warnings) AND 8 new tests cover the auto-detect, the new "local-only Obsidian" mode, and the env-var-override matrix.
6. **No regression on `/api/v1/admin/host-diagnostics/run?command=df_h`** and the other 8 host-diagnostics commands — they remain reachable and untouched. This PRD does NOT modify `host_diagnostics/` at all.

### §0.1 — The bug-trace that motivated this PRD

Live failure observed 2026-05-27 08:55 NZST on `oh.jeltechsolutions.com`:

```
1. User opens Flutter app → Settings → Knowledge Store Health
2. Flutter calls GET /api/v1/admin/knowledge-health with Bearer JWT
3. Server (image v20) runs _gather_obsidian():
   - vault = Path('/mnt/c/Users/MVRAdmin/Documents/Obsidian/JoeDefault')
   - vault.is_dir() is FALSE inside the container — that mount doesn't exist
   - vault_size_mb stays 0.0, last_write_iso stays None
   - _check_obsidian_reachable('https://host.docker.internal:27124/health'):
     - host.docker.internal resolves to Windows host
     - Windows does NOT run Obsidian.app — connection refused
     - returns False
   - → response: {"vault_path": "...", "vault_size_mb": 0.0,
                  "obsidian_app_reachable": false, ...}
   - Flutter renders: RED · "unreachable" · "vault: < 0.1 MB · last write unknown"
4. Server runs _gather_mempalace():
   - db_path = Path('/home/claude/openhands-mcp/mempalace-data/knowledge_graph.sqlite3')
   - file IS visible inside container (mount /home/claude/openhands-mcp:/home/claude/openhands-mcp)
   - file size = 36864 bytes — but it's an APRIL 26 STUB, schema is empty
   - sqlite3.connect('file:...?mode=ro', uri=True) succeeds
   - SELECT COUNT(*) FROM drawers → OperationalError: no such table: drawers
   - exception path returns: {"drawer_count": 0, "db_size_mb": 0.0,
                              "warning": "very stale: mempalace DB unreadable
                              (no such table: drawers) — check Mac launchd job"}
   - Flutter renders: RED · "no data" · "0 drawers · db < 0.1 MB"
5. User sees both cards red and asks: "Is this right?"
```

The actual data on disk inside the same mount:

```
$ ls -la /home/claude/openhands-mcp/mempalace-data/
-rw-r--rw-  knowledge_graph.sqlite3   36864 bytes   2026-04-26 12:09   ← empty stub (what code reads)
-rw-r--rw-  chroma.sqlite3         23355392 bytes   2026-05-26 17:00   ← THE REAL DB (23MB, contains drawers table)
```

Two MemPalace schemas exist in the wild:
- **Legacy** (pre-2026-04-26): one DB file `knowledge_graph.sqlite3`, custom schema with a `drawers` table.
- **Current** (the one upstream now ships, what's running here): Chroma-backed `chroma.sqlite3`, drawers stored in Chroma collections, plus per-wing subdirectories with their own `chroma.sqlite3` snapshots.

The Phase G code was written against the legacy schema and the upstream MemPalace migration to Chroma orphaned the old stub file. Fix #1 (§3) auto-detects which schema is on disk.

### §0.2 — Why neither store currently affects normal app function

The Knowledge Store Health screen is **informational only**. None of the chat / agent / OAuth flows depend on it. So the bug is a UX trust issue ("the user is told both stores are broken when they aren't"), NOT a functional outage. This is why it didn't surface earlier — the E2E sweep was the first time anyone looked.

---

## §1 — Contract (set in stone)

### 1.1 — Auto-detected MemPalace DB path (Fix #1)

- The function `_mempalace_db_path()` in `.pockethands-patches/v0/openhands/server/knowledge_health/router.py` gets a NEW resolution order:
  1. If env var `OH_MEMPALACE_DB_PATH` is set AND points to an existing file → use it verbatim (operator override; never auto-detect over an explicit setting).
  2. Otherwise look inside `_mempalace_palace_path()` for candidate files **in this order**:
     - `chroma.sqlite3` (current upstream schema)
     - `knowledge_graph.sqlite3` (legacy schema)
     - `mempalace.db` (Phase F-era name, kept for backwards compat with two known historical deployments)
  3. **First candidate that exists AND opens cleanly in `sqlite3.connect(..., uri=True, mode=ro)` AND has at least ONE of the known schema markers** (a `drawers` table OR a Chroma `collections` table OR a row in `sqlite_master` whose name starts with `chroma_`) wins.
  4. If none of the candidates pass step 3 → return the legacy default (so the response shape stays stable; the "warning" field describes which candidates were tried and why they were rejected).
- **Operator override behavior:** if `OH_MEMPALACE_DB_PATH` IS set but the file does NOT exist OR fails the schema-marker check, log a `WARNING` and FALL BACK to auto-detect. Never silently use a broken explicit setting — that produced today's bug.
- **Caching:** the resolution runs ONCE per process boot (lazy module-level cache); subsequent requests are O(1). The cache is invalidated only on `SIGHUP` (so an operator can hot-reload after `docker exec openhands-app kill -HUP 1`).
- **Probe correctness for current schema (Chroma):** when `chroma.sqlite3` wins, the drawer count is computed by `SELECT COUNT(*) FROM embeddings` (one row per ingested fragment) UNION'd with a per-wing scan that counts files in immediate subdirectories of the palace path that match `<uuid>` or `<uuid>.drift-*` (these are the per-wing snapshot dirs created by `mempalace mine`). The combined number is what the Flutter screen displays — gives users the intuition "how much have I mined into this server".
- **Probe correctness for legacy schema (knowledge_graph.sqlite3):** unchanged from today — `SELECT COUNT(*) FROM drawers`. Tests verify both code paths.

### 1.2 — `last_added_iso` semantics

- For Chroma: `SELECT MAX(metadata_value) FROM embedding_metadata WHERE key='added_at'` if that key exists; otherwise the mtime of the most recently modified per-wing snapshot dir (Path.iterdir → max stat().st_mtime). Documented in the test as a fallback ladder.
- For legacy: today's existing logic (`SELECT MAX(added_at) FROM drawers` with both numeric + ISO-string parsing via the existing `_parse_added_at()` helper — KEEP that helper; it's still useful for the legacy code path).

### 1.3 — Obsidian: "local-only" mode (Fix #2)

- New env var `OH_OBSIDIAN_MODE`, accepts `local_only` (default for WSL deploys) | `server_mounted` (legacy behavior) | `mac_tailscale_probe` (future / not implemented in this PRD — listed in the enum so adding it later doesn't require touching the contract).
- **`local_only` (default behavior post-this-PRD):**
  - `_gather_obsidian()` returns a response with `mode: "local_only"`, `reachable: true` (NOT a false probe — we explicitly say "not applicable, by design"), `summary: "Obsidian vault lives on your Mac (not on the OpenHands server). Use the Mac launchd job + obsidian-sync to keep your local copy fresh; the server intentionally does not mirror it."`. `vault_size_mb` and `last_write_iso` are OMITTED from the response (NULL fields in JSON, Flutter renders them as "—" rather than "0 MB" or "unknown").
  - The Obsidian.app local-REST probe is SKIPPED. No HTTP request is made. The 2-second timeout / `host.docker.internal:27124` baggage goes away.
- **`server_mounted`:**
  - Behaviour exactly as today's `_gather_obsidian()` — keeps the old code path for any operator who DID mount their vault into the container. The systemd unit MAY add a bind mount `-v <host_path>:/obsidian/vault:ro` and set `OH_OBSIDIAN_MODE=server_mounted` + `OH_OBSIDIAN_VAULT_PATH=/obsidian/vault/<vault_name>` to opt into this mode.
- **Mode resolution:** read `OH_OBSIDIAN_MODE` at module load. If unset → `local_only`. If set to an unknown value → log WARNING, fall back to `local_only`. Tests cover all three modes (one is "not implemented; raises NotImplementedError if explicitly selected" — guards future-us from regressing the contract).

### 1.4 — JSON response shape (versioned, backwards-compatible)

The top-level response adds a `schema_version: 2` key. Flutter's existing parser tolerates extra keys (verified by running `flutter test test/features/settings/knowledge_health/` after stubbing v2 — see T-KH-F2 below). The full new shape:

```json
{
  "schema_version": 2,
  "checked_iso": "2026-05-27T09:00:00Z",
  "obsidian": {
    "mode": "local_only",
    "reachable": true,
    "summary": "Obsidian vault lives on your Mac (not on the OpenHands server)...",
    "vault_path": null,
    "vault_size_mb": null,
    "last_write_iso": null,
    "obsidian_app_reachable": null,
    "backup_count": null,
    "newest_backup_iso": null
  },
  "mempalace": {
    "schema_detected": "chroma" | "legacy" | "unknown",
    "db_path": "/home/claude/openhands-mcp/mempalace-data/chroma.sqlite3",
    "db_size_mb": 22.3,
    "drawer_count": 1457,
    "wing_count": 4,
    "last_added_iso": "2026-05-27T03:00:00Z",
    "age_hours": 6.0,
    "warning": null
  }
}
```

- `schema_version: 2` is the contract bump. Older builds of Flutter (which expect v1) MUST still parse v2 without crashing — verified in test T-KH-F2. New keys in v2: `schema_version` (top-level), `mode` + `reachable` + `summary` (obsidian), `schema_detected` + `wing_count` (mempalace). All v1 keys remain present in v2; absent values become `null` rather than being dropped from the JSON.

### 1.5 — Flutter copy (Fix #3)

Update `knowledge_health_screen.dart` so the empty/local-only states render helpful copy instead of alarming red. Specifically:

- When `obsidian.mode == "local_only"`: card chip is GREEN with text "local-only"; primary text = `obsidian.summary`; secondary text = `"This is intentional — your vault never leaves your Mac."`; an `info` icon next to the chip opens a 2-paragraph dialog explaining the design.
- When `mempalace.schema_detected == "unknown"` AND `mempalace.warning != null`: chip is YELLOW (not RED) with text "needs attention"; show the warning verbatim; include a tooltip "How to fix" that says `"On the Mac, run: mempalace mine <project> --wing <project-name-lowercased>. The server will pick up the new DB on its next health-check."`.
- When `mempalace.schema_detected == "chroma"` AND `age_hours < 36`: chip is GREEN.
- When `mempalace.schema_detected == "chroma"` AND `36 <= age_hours <= 168`: chip is YELLOW.
- When `mempalace.schema_detected == "chroma"` AND `age_hours > 168`: chip is RED.
- The "Refresh" button at the bottom of the screen MUST send `Cache-Control: no-store` so the next probe is fresh (today the server doesn't set Cache-Control on this endpoint but a proxy might cache; defensive).

### 1.6 — No new env-required secrets

All four new env vars (`OH_OBSIDIAN_MODE`, `OH_MEMPALACE_DB_PATH`, `OH_MEMPALACE_PALACE_PATH`, `OH_OBSIDIAN_VAULT_PATH`) are OPTIONAL — defaults preserve the new contract (`local_only` mode + auto-detect DB). Existing deploys upgrade transparently.

---

## §2 — Hard isolation invariants (don't break these)

1. **MemPalace data stays SHARED across users (today's behavior).** The DB is a single file mounted from `/home/claude/openhands-mcp/mempalace-data/` and ALL users of this OpenHands instance see the same drawer count. This is intentional — the data was mined from the operator's projects, not from any one OpenHands user's chats. Test T-KH-S5 confirms two simulated users see identical counts.
2. **Obsidian data stays per-Mac-user (today's behavior).** The `local_only` mode explicitly DOES NOT expose anything from the server — `summary` is a static string, no file content. Test T-KH-S6 confirms no PII or filesystem content ever appears in the JSON response in `local_only` mode.
3. **`/api/v1/admin/knowledge-health` requires UserAuth (today's behavior).** Even though the data is shared, the endpoint still requires a logged-in user. Test T-KH-S7 confirms 401 for missing/invalid Bearer JWT.
4. **No file writes from this endpoint, ever.** `mode=ro` URI is mandatory on every sqlite3 connection. Test T-KH-S8 attempts a write through the read-only handle and confirms `OperationalError: attempt to write a readonly database`.
5. **The hot-reload `SIGHUP` cache invalidation only invalidates the path-resolution cache.** No request state, JWT cache, or user data is touched. Test T-KH-S9 sends SIGHUP mid-request and confirms the in-flight response completes normally.

---
## §3 — Server-side patch work (the actual file-by-file changes)

> All paths in this section are **relative to the Mac repo root** (`/Users/bigsms/src/Projects/OpenHandApp/`). Ralph edits the patch-overlay copies; the WSL rebuild flow (§4) copies them into the image. NEVER edit anything under `/openhands/...` directly — those are the upstream files and our overlay shadows them at build time.

### 3.A — `.pockethands-patches/v0/openhands/server/knowledge_health/router.py`

Modify the EXISTING file (do not create a new module). Required structural changes:

1. **Replace the constant block (lines 56–68 today):**
   - Remove `DEFAULT_OBSIDIAN_HEALTH_URL` (the probe goes away in `local_only` mode).
   - Add `DEFAULT_OBSIDIAN_MODE = 'local_only'`.
   - Add `DEFAULT_OBSIDIAN_LOCAL_ONLY_SUMMARY = "Obsidian vault lives on your Mac..."` (the full string from §1.3).
   - Keep `DEFAULT_VAULT_PATH`, `DEFAULT_BACKUP_DIR` — they're still used in `server_mounted` mode.
   - Add `MEMPALACE_DB_CANDIDATES = ('chroma.sqlite3', 'knowledge_graph.sqlite3', 'mempalace.db')` — ordered tuple, NOT a set (order matters).
   - Add `MEMPALACE_SCHEMA_MARKERS_CHROMA = ('embeddings', 'collections')` and `MEMPALACE_SCHEMA_MARKERS_LEGACY = ('drawers',)` (tables that must exist to identify the schema).
   - Add `KNOWLEDGE_HEALTH_RESPONSE_SCHEMA_VERSION = 2`.

2. **Add 4 new helper functions** (below `_mempalace_palace_path()`):
   - `_obsidian_mode() -> Literal['local_only', 'server_mounted', 'mac_tailscale_probe']`. Reads `OH_OBSIDIAN_MODE` with fallback to `local_only`. Logs WARNING on unknown values.
   - `_detect_mempalace_schema(db_path: Path) -> tuple[str, set[str]]`. Returns `(schema_kind, table_names)` where `schema_kind ∈ {'chroma', 'legacy', 'unknown'}`. Opens read-only with `sqlite3.connect(f'file:{db_path}?mode=ro', uri=True, timeout=2)`, runs `SELECT name FROM sqlite_master WHERE type='table'`, classifies based on the markers. Catches `sqlite3.Error` and `OSError` and returns `('unknown', set())`.
   - `_resolve_mempalace_db() -> tuple[Path, str]`. Returns `(db_path, schema_kind)`. Implements the full Fix #1 resolution order from §1.1. Module-level `@lru_cache(maxsize=1)` — memoise the first call's result.
   - `_invalidate_resolution_cache() -> None`. Calls `_resolve_mempalace_db.cache_clear()`. Wired to SIGHUP via a `signal.signal(signal.SIGHUP, ...)` registered at module import time. Test T-KH-S9 covers this.

3. **Refactor `_gather_obsidian()` to branch on mode** (the existing function stays as the `server_mounted` arm):
   ```python
   def _gather_obsidian() -> dict[str, Any]:
       mode = _obsidian_mode()
       if mode == 'local_only':
           return {
               'mode': 'local_only',
               'reachable': True,
               'summary': DEFAULT_OBSIDIAN_LOCAL_ONLY_SUMMARY,
               'vault_path': None,
               'vault_size_mb': None,
               'last_write_iso': None,
               'obsidian_app_reachable': None,
               'backup_count': None,
               'newest_backup_iso': None,
           }
       if mode == 'mac_tailscale_probe':
           # explicit "not implemented yet" — guards future-us
           raise NotImplementedError(
               'OH_OBSIDIAN_MODE=mac_tailscale_probe is reserved for a future PRD'
           )
       # mode == 'server_mounted' — today's existing logic, unchanged
       return _gather_obsidian_server_mounted()
   ```
   The existing body of `_gather_obsidian()` moves verbatim into `_gather_obsidian_server_mounted()` (rename, no logic change). All 7 keys it currently returns get a `'mode': 'server_mounted'` key added on the way out (so the response shape is consistent across modes).

4. **Refactor `_gather_mempalace()` to use auto-detect:**
   - Call `db_path, schema = _resolve_mempalace_db()`.
   - Branch on `schema`:
     - `'chroma'` → new code path: count via `SELECT COUNT(*) FROM embeddings` + wing dir scan; compute `last_added_iso` via the new Chroma fallback ladder.
     - `'legacy'` → today's existing logic (the `_parse_added_at()` helper still applies).
     - `'unknown'` → return `{schema_detected: 'unknown', drawer_count: 0, db_size_mb: 0.0, warning: "no MemPalace DB found at <palace_path>. Tried: <candidate list>. Run mempalace mine ..."}`. The candidate list is the names tried by `_resolve_mempalace_db()` (informational; not a security leak — they're well-known filenames).
   - Always include `schema_detected`, `db_path` (as the resolved string, useful for ops), `wing_count`, `last_added_iso`, `age_hours`, `warning` in the dict.

5. **Wrap the route handler** (the existing `@knowledge_health_router.get('')` function — keep its name and signature):
   - Add `'schema_version': KNOWLEDGE_HEALTH_RESPONSE_SCHEMA_VERSION` to the top-level dict.
   - Wrap the whole body in a try/except that catches everything except `HTTPException` and returns a `503` with `{"schema_version": 2, "error": "knowledge_health_unavailable", "detail": "<str(exc)>"}`. NEVER 500 — this endpoint must degrade gracefully (per the existing docstring).

6. **DO NOT change `_require_user_id()`** — auth is unchanged.

### 3.B — `.pockethands-patches/v0/openhands/server/knowledge_health/__init__.py`

Append `knowledge_health_router` to `__all__` if it isn't already there. Leave the module's existing exports intact.

### 3.C — `.pockethands-patches/v0/tests/knowledge_health/test_knowledge_health.py`

Append (do NOT replace) 8 new tests at the bottom of the file:

- **T-KH-T1** `test_mempalace_db_auto_detect_chroma`: tmpdir with a Chroma-shaped sqlite3 file (one `embeddings` table); `_resolve_mempalace_db()` returns `(path, 'chroma')`.
- **T-KH-T2** `test_mempalace_db_auto_detect_legacy`: tmpdir with a `drawers`-table file; resolution returns `(path, 'legacy')`.
- **T-KH-T3** `test_mempalace_db_auto_detect_none`: tmpdir with NO db files; resolution returns the legacy default path + `'unknown'`; warning string lists all 3 candidates.
- **T-KH-T4** `test_mempalace_db_explicit_override_takes_precedence`: set `OH_MEMPALACE_DB_PATH=/tmp/explicit.db` (with a real Chroma-shaped file); the auto-detect is bypassed and we get the explicit path back.
- **T-KH-T5** `test_mempalace_db_explicit_override_falls_back_if_broken`: set `OH_MEMPALACE_DB_PATH` to a non-existent file; we WARN-log and fall back to auto-detect on the palace path; caplog captures the WARNING.
- **T-KH-T6** `test_obsidian_local_only_mode_default`: clear all `OH_OBSIDIAN_*` env vars; `_gather_obsidian()` returns `{mode: 'local_only', reachable: True, ...}`; verify NO HTTP request is made (mock `urllib.request.urlopen` and assert `not_called`).
- **T-KH-T7** `test_obsidian_server_mounted_mode_preserves_legacy_behavior`: set `OH_OBSIDIAN_MODE=server_mounted` + a tmpdir as vault; verify the response has the full v1 shape + `mode: 'server_mounted'`.
- **T-KH-T8** `test_sighup_invalidates_resolution_cache`: call `_resolve_mempalace_db()` (hits cache), `os.kill(os.getpid(), signal.SIGHUP)`, then change the env var, call again — confirm the new value is honored.

All 8 tests MUST be added to the existing `test_knowledge_health.py` (not a new file). The existing 50 tests stay byte-identical. Total post-PRD: 58 tests. `pytest .pockethands-patches/v0/tests/knowledge_health/ -v` returns `58 passed`.

### 3.D — `.pockethands-patches/v0/tests/knowledge_health/conftest.py`

If new fixtures are needed (e.g. a tmpdir-creator that drops a real sqlite3 file with the right schema), add them to the EXISTING conftest. Do NOT create a new conftest. Reuse the existing `tmp_path` pytest fixture wherever possible.

---
## §4 — WSL deploy + systemd config (the rebuild flow)

### 4.A — Update `server/secrets/openhands-app.env.example`

Append (do NOT modify existing entries) the 4 new optional keys with comments:

```bash
# ----- knowledge-store-health (added 2026-05-27, PRD POCKETHANDS_KNOWLEDGE_HEALTH_FIX) -----
# All four are OPTIONAL. Defaults are sensible for the WSL deploy.
#
# OH_OBSIDIAN_MODE: 'local_only' (default) | 'server_mounted' | 'mac_tailscale_probe'
#   local_only — the server does NOT see your Obsidian vault (recommended for Mac-only
#                Obsidian use; the screen shows a green "local-only" badge).
#   server_mounted — the server stats a bind-mounted vault inside the container; requires
#                    a -v <host_vault>:/obsidian/vault:ro on the docker run.
OH_OBSIDIAN_MODE=local_only
#
# OH_OBSIDIAN_VAULT_PATH: in-container path to the Obsidian vault root. Only used when
#   OH_OBSIDIAN_MODE=server_mounted. Defaults to /mnt/c/Users/MVRAdmin/Documents/Obsidian/JoeDefault
#   (which is NOT mounted by default — must add the -v bind mount as well).
OH_OBSIDIAN_VAULT_PATH=
#
# OH_MEMPALACE_DB_PATH: explicit path to the MemPalace SQLite DB. When unset, the server
#   auto-detects (preferred): looks in OH_MEMPALACE_PALACE_PATH for chroma.sqlite3 first,
#   then knowledge_graph.sqlite3, then mempalace.db. Set this ONLY if your DB lives outside
#   the palace dir.
OH_MEMPALACE_DB_PATH=
#
# OH_MEMPALACE_PALACE_PATH: directory containing the MemPalace DB + per-wing snapshot dirs.
#   Defaults to /home/claude/openhands-mcp/mempalace-data (the bind mount from the systemd unit).
OH_MEMPALACE_PALACE_PATH=
```

### 4.B — Update the live `~/openhands-app.env` on WSL (idempotent script)

Ralph writes `.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh` (NEW file). Idempotent — safe to run multiple times. Logic:

1. SSH into WSL using the same `sshpass + ssh + wsl -d Ubuntu-24.04 --user claude --` chain documented in AGENTS.md.
2. Read the existing `/home/claude/openhands-app.env`.
3. For each of the 4 new keys: if absent, append it with the documented default (or empty if no default); if present but empty AND no operator override is desired, leave it alone.
4. Verify the file is still mode `0600` owned by `claude:claude`.
5. NEVER print the contents of the file to stdout (it has secrets). Print only the keys added.
6. Exit 0 on success, 1 with a clear error on any failure.

The script MUST be safe to run from Ralph's automation. Test T-KH-D2 covers it (mocks the SSH layer).

### 4.C — Update the systemd unit `server/systemd/openhands-app.service.template`

Add 4 lines to the `ExecStart=/usr/bin/docker run ...` block, threading the new env vars through. The order is alphabetical — slot them in so:

```
-e OH_MEMPALACE_DB_PATH=${OH_MEMPALACE_DB_PATH} \
-e OH_MEMPALACE_PALACE_PATH=${OH_MEMPALACE_PALACE_PATH} \
-e OH_OBSIDIAN_MODE=${OH_OBSIDIAN_MODE} \
-e OH_OBSIDIAN_VAULT_PATH=${OH_OBSIDIAN_VAULT_PATH} \
```

The systemd template is at `pockethands/server/systemd/openhands-app.service.template` (Ralph greps to confirm). After editing, the operator (or Ralph's deploy step T-KH-S2) MUST: `systemctl --user daemon-reload && systemctl --user restart openhands-app`.

### 4.D — Image build context: NO Dockerfile change needed

The patch overlay flow (existing `build_pockethands_image.sh` on the Mac, or the WSL equivalent) copies `.pockethands-patches/v0/openhands/server/knowledge_health/router.py` into the image at `/app/openhands/server/knowledge_health/router.py` AT BUILD TIME. No Dockerfile modification required — the overlay copy step already exists for the existing knowledge_health files.

### 4.E — Image tag bump: `v20` → `v21`

The PRD ships as image `v21`. Tag format follows the established convention: `pockethands-openhands:<git-sha-short>-v21`. The systemd `Environment=POCKETHANDS_IMAGE=...` line is updated by Ralph to point at the new tag (or the operator updates `/home/claude/openhands-app.env`'s `POCKETHANDS_IMAGE` key — both work).

### 4.F — No DB migrations, no state file changes

This PRD does NOT touch `~/.openhands/oauth_state/`, `~/.openhands/users/`, or any persistent state on disk. The auto-detect logic is pure read-only against existing files. Container restart is a no-op for any data — only the code changes.

---

## §5 — Flutter changes

### 5.A — `pockethands/lib/features/settings/knowledge_health/knowledge_health_service.dart`

1. **Bump the response model to schema_version 2.** The existing `KnowledgeHealthResponse` (or whatever it's called — Ralph greps) gains:
   - `int? schemaVersion` (nullable to tolerate older builds without their stored response).
   - `obsidian` block gains `String? mode`, `bool? reachable`, `String? summary`. All nullable for forward-compat.
   - `mempalace` block gains `String? schemaDetected`, `int? wingCount`. All nullable.
   - `vaultPath`, `vaultSizeMb`, `lastWriteIso`, etc. become NULLABLE (today they may be non-nullable — Ralph confirms with `dart analyze`).
2. **The JSON parser** (likely a fromJson factory) tolerates missing keys and unknown enum values:
   - Unknown `mode` strings fall through to a `KnowledgeHealthObsidianMode.unknown` enum variant (so a future server can add modes without crashing old clients).
   - `schemaVersion` defaults to `1` if absent (back-compat with v20 server).
3. NO change to the HTTP call shape: it's still `GET /api/v1/admin/knowledge-health` with Bearer JWT. The "Refresh" button now sets `Cache-Control: no-store` on the request header (one-line addition).

### 5.B — `pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart`

1. **Replace the hard-coded "RED" status logic** (today it's `vaultSizeMb < 0.1 ? red : green` or similar — Ralph greps) with a function `_chipColorForObsidian(obsidian)` that:
   - `mode == 'local_only'` → green chip with text "local-only".
   - `mode == 'server_mounted'` → existing red/yellow/green ladder based on `lastWriteIso` age.
   - `mode == 'unknown'` → yellow with text "needs attention".
2. **Replace the hard-coded RED logic for MemPalace** with `_chipColorForMempalace(mp)`:
   - `schemaDetected == 'unknown'` → yellow (NOT red — the data might exist; the server just couldn't find it).
   - `schemaDetected ∈ {'chroma', 'legacy'} && ageHours < 36` → green.
   - `36 <= ageHours <= 168` → yellow.
   - `ageHours > 168` → red.
3. **Add an `info` icon next to each card title** — opens a `SimpleDialog` with a 2-paragraph explanation. Strings live in a new `knowledge_health_strings.dart` (so localisation can pick them up later).
4. **NO widget tree restructure.** The cards stay where they are; only colors, text, and the new info dialog are added.

### 5.C — `pockethands/test/features/settings/knowledge_health/knowledge_health_screen_test.dart`

Append 4 new widget tests (do NOT replace existing tests):

- **T-KH-F1** `test_obsidian_local_only_renders_green_chip`: pump a v2 response with `obsidian.mode = 'local_only'`; expect a green chip with "local-only" text.
- **T-KH-F2** `test_v1_response_still_parses_without_crash`: pump a v1-shape response (no `schema_version`, no `mode`); expect the screen to render without throwing (mempalace stays its old logic; obsidian falls into the legacy `server_mounted`-equivalent branch).
- **T-KH-F3** `test_mempalace_unknown_schema_renders_yellow_with_tooltip`: pump a v2 response with `mempalace.schema_detected = 'unknown'`; expect yellow chip + tooltip text matching the documented copy.
- **T-KH-F4** `test_info_dialog_opens`: tap the info icon; expect a dialog with the documented 2-paragraph text.

`flutter test test/features/settings/knowledge_health/` must return `4 passed` (plus any existing tests, which must still pass). Total: existing-count + 4.

---
## §6 — Acceptance criteria (the §8 §8 checklist Ralph uses)

For Ralph: these are the exact items that need to be checked off in `tracker.md`. Each maps 1:1 to a task in §7. Order is the order of execution.

1. `_resolve_mempalace_db()` auto-detect implemented + 8 new pytest tests all pass.
2. `_gather_obsidian()` refactored with mode branching; `local_only` is default.
3. Response wrapper adds `schema_version: 2` + 503 fallback for unexpected exceptions.
4. `openhands-app.env.example` documents the 4 new keys.
5. Live `openhands-app.env` on WSL has the 4 new keys appended (via the idempotent script in §4.B).
6. Systemd unit threads the 4 new env vars through `docker run`.
7. Image `v21` built on WSL; `POCKETHANDS_IMAGE` updated; `systemctl --user restart openhands-app` succeeds.
8. Smoke test: `curl -H "Authorization: Bearer <jwt>" https://oh.jeltechsolutions.com/api/v1/admin/knowledge-health` returns 200 with `schema_version=2`, `obsidian.mode="local_only"`, `mempalace.schema_detected="chroma"`, `mempalace.drawer_count > 0`.
9. Flutter `knowledge_health_service.dart` parses v2 + tolerates v1.
10. Flutter `knowledge_health_screen.dart` renders correct chip colors per the matrix in §5.B.
11. 4 new Flutter widget tests pass (`flutter test test/features/settings/knowledge_health/`).
12. `dart analyze` clean across the touched Flutter files.
13. Sentinel review of the full diff returns `silentSuccess: true` OR all findings dismissed-with-reason / addressed.
14. Obsidian AI-Capture written at `Inbox/AI-Captures/openhandapp-knowledge-health-fix-2026-05-27.md` per the project-docs-generation rule.
15. Live verification: human (or Ralph via Marionette on the Mac emulator from the previous E2E run) opens the Knowledge Health screen → both cards are GREEN (or green-informational for Obsidian). Screenshot saved at `docs/test-reports/screenshots/2026-05-27-knowledge-health-after-v21.png`.

---

## §7 — Task breakdown (Ralph tracker)

Tasks are sized small (≤30 min target per iter on the Claude Max budget). Each has a single deliverable + a sentinel-reviewable diff.

### T-KH-S1 — Auto-detect MemPalace DB filename + schema (server)

- **File:** `.pockethands-patches/v0/openhands/server/knowledge_health/router.py`
- **Add:** `MEMPALACE_DB_CANDIDATES`, `MEMPALACE_SCHEMA_MARKERS_*`, `_detect_mempalace_schema()`, `_resolve_mempalace_db()` (cached), `_invalidate_resolution_cache()`. Wire SIGHUP handler at module-import time (idempotent guard so re-import in tests doesn't double-register).
- **Tests:** T-KH-T1, T-KH-T2, T-KH-T3, T-KH-T4, T-KH-T5, T-KH-T8 (6 of the 8 new tests). Must pass `pytest .pockethands-patches/v0/tests/knowledge_health/ -v -k "auto_detect or sighup"`.
- **No deploy yet** — server change is local only.

### T-KH-S2 — Refactor `_gather_obsidian()` with mode branching (server)

- **File:** same as T-KH-S1.
- **Add:** `_obsidian_mode()`, `DEFAULT_OBSIDIAN_MODE`, `DEFAULT_OBSIDIAN_LOCAL_ONLY_SUMMARY`. Rename current body to `_gather_obsidian_server_mounted()`; new dispatcher `_gather_obsidian()` branches on `_obsidian_mode()`.
- **Tests:** T-KH-T6, T-KH-T7 (the remaining 2 new tests). Total new tests now: 8/8 pass.
- **Important:** make sure the `mac_tailscale_probe` arm raises `NotImplementedError` — caught by the route-handler wrapper from T-KH-S3 and returned as 503 with a clear message (tested).

### T-KH-S3 — Response wrapper: schema_version + 503 fallback (server)

- **File:** same.
- **Add:** `KNOWLEDGE_HEALTH_RESPONSE_SCHEMA_VERSION = 2`; wrap the route handler in a try/except that catches everything (except `HTTPException`) and returns 503 with `{"schema_version": 2, "error": "knowledge_health_unavailable", "detail": ...}`.
- **Add:** `mempalace.warning` field is populated with the candidate list when schema is `'unknown'`.
- **Test:** add T-KH-T9 (NOT in §3.C list above — Ralph adds this as a 9th test): `test_route_handler_503_on_unexpected_exception` — monkeypatch `_gather_mempalace()` to raise, hit the endpoint via FastAPI's `TestClient`, expect 503 + the documented payload.
- **No deploy yet.**

### T-KH-S4 — Document new env vars in `openhands-app.env.example` (server)

- **File:** `server/secrets/openhands-app.env.example` (Ralph greps for the right path — it should be under `pockethands/server/secrets/` or similar).
- **Append:** the 4 commented block from §4.A. Use bash heredoc style; no inline secrets.
- **Test:** none new (it's documentation). Existing tests must still pass.

### T-KH-S5 — Update systemd unit template (server)

- **File:** `pockethands/server/systemd/openhands-app.service.template` (Ralph greps — could also be at `server/systemd/openhands-app.service`).
- **Add:** the 4 new `-e OH_*=${OH_*}` lines, alphabetically slotted into the existing `docker run` block per §4.C.
- **Test:** none new. Ralph runs `systemd-analyze --user verify <path>` on the rendered file (will need to copy template→render with empty env subs) to verify it's still valid systemd syntax.

### T-KH-S6 — Idempotent env-update script (server, NEW)

- **File:** `.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh` (NEW). Plus a unit test in `.pockethands-patches/v0/tests/scripts/test_apply_knowledge_health_env.sh` (bats-style if bats is installed; otherwise a plain `set -e` shell script that exits non-zero on failure).
- **Logic:** described in §4.B.
- **Test (T-KH-D1):** dry-run the script against a fixture env file; confirm the 4 new keys appear with the right defaults; second run is a no-op (no duplicate keys); script exits 0.

### T-KH-S7 — Build image `v21` + deploy + smoke test (server, FINAL deploy step)

- **What:** SSH into WSL, run the existing image-build flow with the updated overlays, retag as `v21`, update `POCKETHANDS_IMAGE` in `~/openhands-app.env`, restart the systemd unit, verify it comes up healthy.
- **Smoke test (T-KH-D2):**
  - `docker exec openhands-app curl -sS -H "Authorization: Bearer <jwt>" http://127.0.0.1:3000/api/v1/admin/knowledge-health` returns 200 + `schema_version=2` + `mempalace.schema_detected="chroma"` + `mempalace.drawer_count > 0`.
  - From the Mac: `curl https://oh.jeltechsolutions.com/api/v1/admin/knowledge-health` with a real JWT returns the same shape.
  - `journalctl --user -u openhands-app -n 50` shows no ERROR/WARNING entries related to knowledge_health beyond the normal startup logs.
- **Rollback:** if smoke fails, the systemd unit's previous `POCKETHANDS_IMAGE=...:v20` is the rollback target. Documented in the iter notes.

### T-KH-F1 — Flutter response model: v2 + tolerant v1 (client)

- **File:** `pockethands/lib/features/settings/knowledge_health/knowledge_health_service.dart`.
- **Add:** new fields per §5.A; make legacy fields nullable; tolerate missing keys and unknown enum values.
- **Tests:** T-KH-F2 (existing v1 parses without crash).
- **Run:** `dart analyze` must be clean; existing service unit tests (if any) must still pass.

### T-KH-F2 — Flutter screen: chip-color matrix + info dialog (client)

- **File:** `pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart`.
- **Add:** `_chipColorForObsidian()`, `_chipColorForMempalace()` per §5.B; info icon + dialog with documented copy.
- **Tests:** T-KH-F1, T-KH-F3, T-KH-F4 (3 new widget tests).
- **Run:** `flutter test test/features/settings/knowledge_health/` returns all green (existing + 4 new).
- **Run:** `flutter analyze` clean.

### T-KH-F3 — Live verification on emulator (client, smoke)

- **What:** Ralph attaches to the running Android emulator via Marionette (per the E2E PRD playbook), navigates to Settings → Knowledge Store Health, taps Refresh, captures a screenshot, confirms BOTH cards render their new (correct) state.
- **Pass criteria:** Obsidian = green "local-only"; MemPalace = green with drawer count > 0.
- **Evidence:** save screenshot to `docs/test-reports/screenshots/2026-05-27-knowledge-health-after-v21.png` AND append a short "verified" note to `.ralph/iterations/iter-NN/verification.md`.

### T-KH-X1 — Sentinel review + Obsidian AI-Capture (cross-cutting)

- **Sentinel:** call `sentinel_review` with the full diff (server overlay + Flutter + systemd + env-example). Auto-mode will probably pick `thorough` because of the breadth. Address any findings; re-review caps at 2.
- **AI-Capture:** write `Inbox/AI-Captures/openhandapp-knowledge-health-fix-2026-05-27.md` per the knowledge-and-memory rule. Include: bug-trace summary from §0.1, the 3 root-cause bugs, the fix shape, a tip for future Ralph runs ("if you see Knowledge Health red, check `_resolve_mempalace_db()` first — the filename auto-detect is the most common failure mode").
- **`/docs` summary:** also write `docs/KNOWLEDGE_HEALTH_FIX.md` per the project-docs-generation rule (linked to this PRD).

---
## §8 — Risks, edge cases, and known unknowns

### 8.1 — What if the user is on a v20 Flutter client and we ship a v21 server?

The v2 JSON response shape adds optional keys (with NULL values for fields v1 didn't have). v20 Flutter ignores unknown keys (verified during the OAuth Hardening PRD's similar shape bump). NO version-fence is needed — both directions are tolerant. Test T-KH-F2 enforces this contract.

### 8.2 — What if the auto-detect picks the WRONG schema?

Two failure modes to think about:

- **Both files exist with valid schemas.** This means an operator ran legacy MemPalace first, then upgraded to Chroma without deleting the old DB. The resolution order prefers `chroma.sqlite3` (the current upstream), which is what we want. If they explicitly want legacy: set `OH_MEMPALACE_DB_PATH` to override.
- **One file is corrupt.** `_detect_mempalace_schema()` catches `sqlite3.Error` + `OSError` and returns `'unknown'` — `_resolve_mempalace_db()` skips this candidate and tries the next. So corruption in `chroma.sqlite3` falls through to `knowledge_graph.sqlite3` cleanly. The warning string in the response lists which candidates were skipped — operator can investigate.

### 8.3 — What if `mempalace mine` is mid-write when we open the DB?

We use `mode=ro` URI + `timeout=2` on `sqlite3.connect`. If the writer holds the lock for >2s we get a `sqlite3.OperationalError: database is locked` — caught, returned as `schema_detected='unknown'` with warning `"db locked at <ts>, retry"`. The next health-check (or the user tapping Refresh) succeeds when the writer is done.

### 8.4 — `SIGHUP` interaction with other parts of the server

OpenHands' upstream FastAPI app doesn't register a SIGHUP handler today (Ralph greps to confirm). Adding one for our cache-invalidation is safe: signal handlers in Python are additive (Python's signal module replaces handlers, but we only register a wrapper that calls `_resolve_mempalace_db.cache_clear()` and then re-raises the old handler if there was one — chain-of-handlers pattern). Test T-KH-T8 verifies a no-op when SIGHUP arrives during a request (the handler runs after the request completes, not mid-handler).

### 8.5 — Filesystem race between `_detect_mempalace_schema()` and `_gather_mempalace()`

Both functions stat the DB file. Between the two stats, a file could vanish (e.g., MemPalace upgrades). `_gather_mempalace()` opens the file via `sqlite3.connect` which itself raises `OperationalError: unable to open database file` if the path is now invalid — caught, returned as `schema_detected='unknown'`. No crashes, no 500s.

### 8.6 — Backwards-compat for an operator who DID configure server-mounted Obsidian

If somebody already set `OH_OBSIDIAN_MODE=server_mounted` (or has the legacy `OH_OBSIDIAN_VAULT_PATH` set and the live vault mounted), this PRD's defaults (`local_only`) would CHANGE their behavior. To avoid this, the migration path is:

- If `OH_OBSIDIAN_VAULT_PATH` is set AND `OH_OBSIDIAN_MODE` is UNSET, log a one-time WARN at startup ("legacy server_mounted config detected — set OH_OBSIDIAN_MODE=server_mounted explicitly to silence this warning, or unset OH_OBSIDIAN_VAULT_PATH for the new local_only default") AND treat the mode as `server_mounted` (preserve current behavior).

Add test T-KH-T10: `test_legacy_vault_path_implies_server_mounted` — `OH_OBSIDIAN_VAULT_PATH=/tmp/foo` + no `OH_OBSIDIAN_MODE` → resolves to `server_mounted` + logs the WARN.

### 8.7 — What if WSL host paths drift?

The defaults assume the existing WSL layout (`/home/claude/openhands-mcp/mempalace-data/`). If an operator moves data elsewhere, they set the env vars and it just works. The defaults are documented as "current WSL deploy specific" in the `.env.example`.

### 8.8 — Test isolation: don't bleed env vars across tests

The new tests touch process env (`OH_MEMPALACE_DB_PATH`, etc.). Use `pytest`'s `monkeypatch.setenv` + `monkeypatch.delenv` (NOT direct `os.environ` mutation) so the env is reset between tests. The existing conftest already uses this pattern — keep consistent.

### 8.9 — What if Ralph's auto-detect logic itself has a bug?

The route-handler wrapper returns 503 (NOT 500) on any unexpected exception. Tests T-KH-T9 + the existing graceful-degradation tests guard this. The Flutter side renders 503 as a yellow "needs attention" with the error message — not a crash.

---

## §9 — Out-of-scope fence (Ralph: respect this)

Ralph MUST NOT do any of the following without raising a `meta-fence-check` question first (per `loop_body.md` §13):

1. **Do NOT modify `oh-mcp-mempalace` or `oh-mcp-obsidian` container images / Dockerfiles.** Those are upstream MCP servers. We only change the OpenHands-app code that PROBES them.
2. **Do NOT introduce a new mining cron / launchd job.** That's a separate PRD if the user wants it.
3. **Do NOT change MemPalace's on-disk format.** We're a read-only consumer.
4. **Do NOT delete `knowledge_graph.sqlite3` from the WSL host.** Even though it's an empty stub today, deleting it changes behavior on rollback to v20. The auto-detect already handles its presence correctly.
5. **Do NOT modify `host_diagnostics/` code.** That's a separate subsystem and out of scope.
6. **Do NOT relax any auth on `/api/v1/admin/knowledge-health`.** Bearer JWT stays required.
7. **Do NOT touch refresh tokens, OAuth state, or per-user dirs.** Those are OAuth_HARDENING territory — already shipped, hands off.
8. **Do NOT update upstream dependencies** (no `pip install`, no `flutter pub upgrade`). Stay on whatever pyproject / pubspec lockfile is committed.

If Ralph encounters something that requires crossing one of these fences (e.g., the auto-detect needs a feature only in a newer sqlite3 version — extremely unlikely), raise a `meta_fence_override_requested` question per the protocol and wait for the oracle's approval BEFORE proceeding.

---

## §10 — Closing notes

- **Why we're not auto-syncing the Mac vault to WSL.** Two reasons: (1) privacy — Obsidian holds personal notes you may not want on a server; (2) keeping the server stateless re:Obsidian means there's nothing for an attacker who pwns the server to exfiltrate from your knowledge base. The `local_only` mode is a feature, not a workaround.
- **Why not use the upstream MCP servers' own health endpoints?** The MCP servers (`oh-mcp-obsidian`, `oh-mcp-mempalace`) speak stdio MCP, not HTTP. They don't expose `/health` endpoints (verified by the diagnostic curl in iter-020 — both returned "Could not connect to server" on ports 8081 / 8082). To probe their health, we'd have to speak MCP, which is more complex than reading the underlying SQLite directly. The DB-read approach is simpler, faster, and equally truthful.
- **Future PRD candidates** (don't queue them now, just noting):
  - `POCKETHANDS_MAC_OBSIDIAN_SYNC.md` — if the user later wants a Mac→WSL rsync job + the `server_mounted` mode by default.
  - `POCKETHANDS_MCP_NATIVE_HEALTH_PROBES.md` — speak real MCP to each server for proper liveness probes.
  - `POCKETHANDS_KNOWLEDGE_HEALTH_DASHBOARD.md` — expand the screen into a per-wing breakdown ("animail-flutter-1: 47 drawers; zutapp: 312 drawers; ...").
- **Estimated total iters for Ralph:** 9 tasks (T-KH-S1 through T-KH-S7 + T-KH-F1 through T-KH-F3 + T-KH-X1) → ~9–12 iters depending on whether any require chunking. Sentinel review may add 1–2 follow-up iters if findings need addressing. Realistic budget: 12–15 iters, ~3 hours wall time at the current Claude Max budget.
- **Success metric:** at the end of this PRD, the user opens the Flutter app, taps Settings → Knowledge Store Health, sees TWO GREEN cards (or one green + one green-informational for Obsidian), and never sees the spurious "DB unreadable" / "Obsidian unreachable" red badges again.

---

## §11 — References

- The bug-trace inputs are in `.ralph/iterations/iter-020/agent.log` (E2E sweep run 2026-05-27).
- Live router source: `/app/openhands/server/knowledge_health/router.py` inside `openhands-app` container.
- Mac overlay source: `.pockethands-patches/v0/openhands/server/knowledge_health/router.py`.
- Tests: `.pockethands-patches/v0/tests/knowledge_health/test_knowledge_health.py` (283 lines, 50 tests today).
- Flutter screen: `pockethands/lib/features/settings/knowledge_health/knowledge_health_screen.dart`.
- Deploy runbook: `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md` (Mac-only, never commit).
- AGENTS.md hard rules: §1 (no Mac backend edits), §2 (no secrets), §3 (per-user isolation), §6 (Ralph queue state machine).
- Prior art / style reference: `docs/POCKETHANDS_OAUTH_HARDENING.md` (this PRD copies its structure).

