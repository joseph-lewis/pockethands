# Community Catalog Removal — WSL Server Patch Runbook

> **Audience:** Joseph (human owner), applied **manually on the WSL host** after the
> Flutter side of `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md` (Phases A–E) merges.
>
> **Why this is a runbook and not a Ralph commit:** Per `AGENTS.md` **Hard-and-fast rule 1**
> ("Never edit backend Python files on the Mac" — Ralph's git-stash-pop cycle has destroyed
> files in the past), all backend Python deletion happens on WSL only. This file is the exact,
> copy-pasteable set of steps. Ralph wrote it (T-RC-9, Phase F) but does **not** execute it.
>
> **Prerequisites:** Phases A–E shipped; the Flutter app no longer calls any
> `/api/users/me/mcp-community/*` or `/api/v1/admin/mcp-community/*` endpoint (verified by
> `dart analyze` clean + grep showing zero `mcp_community` imports in `pockethands/lib/`).

---

## §1 — What gets removed (server side)

The Community Catalog backend lives entirely in the patch overlay tree (it is layered onto the
upstream OpenHands image at build/deploy time):

| Path (repo-relative) | What it is |
| --- | --- |
| `.pockethands-patches/v0/openhands/server/mcp_community/` | The whole subsystem: `routes_user.py`, `routes_admin.py`, `storage.py`, `community_validator.py`, `catalog_writer.py`, `models.py`, `schemas.py`, `config.py`, `__init__.py`, `README.md` |
| `.pockethands-patches/v0/tests/mcp_community/` | Its test suite (`test_routes_user.py`, `test_routes_admin.py`, `test_storage.py`, `test_catalog_writer.py`, `test_community_validator.py`, `test_isolation.py`, `test_tier_gate.py`, `conftest.py`, `__init__.py`) |
| Two `include_router` lines (plus the import + wiring helper) in `.pockethands-patches/v0/openhands/app_server/app.py` | Mounts the routers onto the FastAPI app |

The routers being unmounted:
- `user_router` — prefix `/api/users/me/mcp-community` (submit / list / detail / withdraw)
- `admin_router` — prefix `/api/v1/admin/mcp-community` (approve / reject queue)

**NOT removed by this runbook (left intentionally):**
- The catalog YAMLs `pockethands/mcp-catalog/*.yml` (still the source for `kGlobalMcpCatalog` / Recommended list — see PRD §0.3).
- The SQLite table `community_mcp_submissions` (see §4 — leave it; it just stops being read).
- The Phase-4 per-user reconciler block in `app.py` (lines ~154–169, gated by
  `OH_PER_USER_RECONCILER_ENABLED`). **Do NOT touch it** — it is unrelated and still needed.

---

## §2 — Step 1: delete the overlay + test directories

Run on WSL, in the repo checkout used to build the server image (adjust the repo path to wherever
the patch overlay tree lives on the WSL box):

```bash
cd "$POCKETHANDS_REPO"   # the WSL clone holding .pockethands-patches/

rm -rf .pockethands-patches/v0/openhands/server/mcp_community/
rm -rf .pockethands-patches/v0/tests/mcp_community/

# Verify they are gone:
ls .pockethands-patches/v0/openhands/server/ | grep -c mcp_community   # expect 0
ls .pockethands-patches/v0/tests/           | grep -c mcp_community     # expect 0
```

---

## §3 — Step 2: unmount the routers in `app.py`

Edit `.pockethands-patches/v0/openhands/app_server/app.py`. Remove the **entire** community
block — the descriptive comment, both imports, the `attach_pockethands_routers` helper, and its
call. As of this writing that is **lines 131–152** (a contiguous block). Delete this verbatim:

```python
# PocketHands Community MCP catalog — user submission + admin review surface
# (community-catalog PRD §0–§13). `user_router` mounts
# /api/users/me/mcp-community/submissions{,/{id}} (submit / list / detail /
# withdraw, strictly per-user-scoped). `admin_router` mounts
# /api/v1/admin/mcp-community/submissions{,/{id}/{approve,reject}} (gated by
# OH_ADMIN_USER_SAFE_IDS). Submitter tier gate uses OH_MCP_COMMUNITY_SUBMITTERS
# (empty=closed beta, "*"=open beta, otherwise=comma-separated allowlist).
from openhands.server.mcp_community import admin_router as community_admin_router
from openhands.server.mcp_community import user_router as community_user_router


def attach_pockethands_routers(app: FastAPI) -> None:
    """Mount the PocketHands community MCP catalog routers on `app`.

    Kept as a single named entry point so the patches-side wiring is easy to
    grep for and so tests can attach the routers onto a fresh FastAPI() without
    importing the full app module (see community-catalog PRD §3)."""
    app.include_router(community_user_router)
    app.include_router(community_admin_router)


attach_pockethands_routers(app)
```

**Leave the block immediately below it intact** — the Phase-4 reconciler
(`# PocketHands MCP_PRIVACY_AND_ISOLATION Phase 4 …` guarded by
`os.getenv('OH_PER_USER_RECONCILER_ENABLED', '0') == '1'`). That is a different feature.

After the edit, sanity-grep — both should print `0`:

```bash
grep -c "mcp_community"            .pockethands-patches/v0/openhands/app_server/app.py
grep -c "attach_pockethands_routers" .pockethands-patches/v0/openhands/app_server/app.py
```

> **Line-number caveat:** if upstream/other patches shifted the file, do **not** trust 131–152
> blindly — grep `mcp_community` to find the block and delete from its leading comment through the
> `attach_pockethands_routers(app)` call. The reconciler `if os.getenv(...)` block must survive.

---

## §4 — Step 3: database (alembic = no-op)

**No migration is required.** The Community Catalog used a standalone SQLite file
(`config.DEFAULT_DB_PATH = /data/openhands/mcp_community/submissions.db`, overridable via
`OH_MCP_COMMUNITY_DB_PATH`), with a single table `community_mcp_submissions`. It is **not** part of
the OpenHands alembic chain, so there is nothing to upgrade/downgrade.

Leave the file in place — once the routers are unmounted nothing reads it. Drop it at leisure if you
want the disk back:

```bash
# OPTIONAL — only if you want to reclaim the file. Safe: nothing reads it post-deploy.
sqlite3 /data/openhands/mcp_community/submissions.db 'DROP TABLE IF EXISTS community_mcp_submissions;'
# or just: rm -f /data/openhands/mcp_community/submissions.db
```

> **Pre-delete sanity check (PRD §4.1).** Submit New never worked in production, so the table is
> expected empty. Confirm before deleting if you care:
> `sqlite3 /data/openhands/mcp_community/submissions.db 'SELECT COUNT(*) FROM community_mcp_submissions;'`
> — expect `0`. If non-zero, stop and decide what to do with the rows first.

---

## §5 — Step 4: rebuild, redeploy, smoke-test

Rebuild the server image / restart the service the usual way (see
`/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`), then verify the routes are gone.
The smoke test MUST return **404**:

```bash
curl -sS -o /dev/null -w '%{http_code}\n' \
  https://oh.jeltechsolutions.com/api/users/me/mcp-community/submissions
# expect: 404

curl -sS -o /dev/null -w '%{http_code}\n' \
  https://oh.jeltechsolutions.com/api/v1/admin/mcp-community/submissions
# expect: 404 (was 200/401 before — now the route does not exist)
```

If either returns 200 (the SPA catch-all serving the React shell) or 401/403 (router still
mounted), the patch did not apply — re-check §2/§3 and that the rebuilt image is the one actually
running.

---

## §6 — Rollback

The deletion is reversible via `git revert` on the WSL repo (restores the overlay dir, the test
dir, and the `app.py` wiring), followed by a rebuild + redeploy. The SQLite table, if you DROPped
it in §4, is gone — but it held zero production rows, so there is nothing to restore.
