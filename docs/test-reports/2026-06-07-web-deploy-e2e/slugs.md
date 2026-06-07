# T-W4 — Slug allocation + collision + registry + reserved denylist — LIVE E2E

**Date:** 2026-06-07
**Iteration:** ralph iter-004 (GoCode Web-Deploy Sub-PRD)
**Deployed image:** `pockethands-openhands:e3d9abf-patches-v64` (FROM v63 ← v62)
**Endpoints:** `https://oh.jeltechsolutions.com/api/v1/web/{slug/check,sites,deploy}`
**Auth:** operator JWT (`github:42229769`), provider token resolved server-side via
the existing APK per-user resolver (`_apk_token_resolver`) — no second token store.

## What shipped

- **`web_registry.py`** (new, pure / FastAPI-free, unit-tested) — the §2.3 "Vercel
  name" data layer:
  - **Reserved denylist** `reserved_slugs()` = the static seed
    (`web_detect_flow.RESERVED_SLUGS`: oh/ai/ai2/www/api/admin/app + the known
    service hosts) UNION the live Caddy hosts injected at deploy time via
    `POCKETHANDS_WEB_RESERVED_EXTRA` (comma/space list, each slugified) — so the
    operator fences existing Caddyfile hosts without a code change.
  - **`WebRegistry`** — FS-backed, layout `<root>/<user_id>/<slug>.json`. Global
    slug→user uniqueness via `slug_owner` (scans user dirs, the stored `user_id` is
    authoritative — not the directory name); `allocate_slug` derives/normalises a
    slug, rejects an EXPLICIT reserved request (409), softens a DERIVED reserved
    name with `-app`, and **auto-suffixes** (`-a4f`, base36, ≤30 chars total) on a
    cross-user collision, treating a name the SAME user already owns as reusable
    (re-deploy keeps its slug). Owner-scoped `get`/`delete`/`list_for_user` → a slug
    owned by another user reads as `None`/`False` (router → 404; PRD §5).
  - Default root `/.openhands/web-sites` (PRD §2.3 verbatim): the persistent state
    dir (host `/home/claude/.openhands`) is bind-mounted there, so records survive
    redeploys and are host-visible to the T-W9 reaper. `createdAt/expiresAt(90d)`.
- **`web_deploy.py`** — wired the registry in:
  - `POST /deploy` now allocates the slug via `_site_registry.allocate_slug(...)`
    (auto-suffix on collision, reserved → 409) instead of the bare `normalize_slug`.
  - On a READY deploy, persists the `WebSiteRecord` (best-effort — a registry write
    can never fail an already-published deploy).
  - New routes: `GET /api/v1/web/slug/check?slug=` → `{slug, available, reason?,
    suggestion?}` and `GET /api/v1/web/sites` → `{sites:[...]}` (owner-scoped).
- **Unit tests:** `tests/web_deploy/test_web_registry.py` — **25 new** (reserved
  seed + env-extra, availability, suggester derivation incl. monorepo + derived-
  reserved `-app`, explicit-reserved 409, collision auto-suffix across users +
  same-user reuse + ≤30-char bound, put/get round-trip, on-disk path, slug_owner
  authority, `to_public` no-user_id-leak, **per-user isolation** get/delete/list,
  root env override). `tests/web_deploy/` total **87 passed** (62 prior + 25).

## Deploy verification

| Check | Result |
|---|---|
| Docker build v64 (FROM v63) — registry routes mounted | ✅ smoke RUN: `web v64 slug-registry routes smoke OK: ['/api/v1/web/deploy', '.../result', '.../stream', '/api/v1/web/detect', '/api/v1/web/sites', '/api/v1/web/slug/check']` |
| `systemctl --user restart openhands-app` boot health | ✅ root `200` after 20s, running image label `e3d9abf-patches-v64`, 0 web tracebacks |
| `GET /api/v1/web/slug/check` (no auth) | ✅ `401` (route mounted + JWT-guarded; was SPA-fallback `200` before deploy) |

## LIVE results (against `https://oh.jeltechsolutions.com`)

### Reserved denylist (PRD §2.3)
```
GET /web/slug/check?slug=api  -> {"slug":"api","available":false,"reason":"reserved","suggestion":"api-app"}
GET /web/slug/check?slug=brandnew-xyz9 -> {"slug":"brandnew-xyz9","available":true}
POST /web/deploy {slug:"api"} -> 409 {"reason":"invalid_slug","detail":"\"api\" is a reserved name; choose another"}
```

### Deploy two repos → distinct slugs + registry + GET /web/sites
```
POST /web/deploy {repo:octocat/Spoon-Knife}            -> ready, slug="spoon-knife", url=https://spoon-knife.jeltechsolutions.com
POST /web/deploy {repo:octocat/Spoon-Knife, slug:"tw4-second"} -> ready, slug="tw4-second"
GET  /web/sites  -> two DISTINCT slugs, caller-scoped:
   [{"slug":"spoon-knife", "repo":"octocat/Spoon-Knife", "kind":"static", "url":"https://spoon-knife.jeltechsolutions.com", expiresAt:+90d},
    {"slug":"tw4-second",  "repo":"octocat/Spoon-Knife", "kind":"static", "url":"https://tw4-second.jeltechsolutions.com",  expiresAt:+90d}]
```

### Registry persisted to the host-mounted state dir (survives redeploy; reaper-visible)
```
$ find /home/claude/.openhands/web-sites -type f
/home/claude/.openhands/web-sites/github_42229769/spoon-knife.json
/home/claude/.openhands/web-sites/github_42229769/tw4-second.json
$ cat .../spoon-knife.json
{ "slug":"spoon-knife", "user_id":"github:42229769", "repo":"octocat/Spoon-Knife",
  "git_provider":"github", "kind":"static", "created_at":1780796740.32,
  "expires_at":1788572740.32,   # = created_at + 90d
  "publish_dir":"/home/claude/web-sites/github_42229769/spoon-knife",
  "url":"https://spoon-knife.jeltechsolutions.com" }
```
The record's `user_id` segment (`github_42229769`) namespaces every record per user
— `GET /web/sites` reads ONLY the caller's segment, so user A never sees user B's
sites (per-user isolation, PRD §5; the get/delete/list owner-scoping is unit-tested
in `test_web_registry.py::test_{get,delete}_is_owner_scoped`,
`test_list_for_user_only_returns_own`).

## Verified-live matrix (PRD §6 rows for T-W4)

| Case | Expect | Result |
|---|---|---|
| Deploy two repos | distinct slugs | ✅ `spoon-knife` ≠ `tw4-second` |
| Slug collision | auto-suffix | ✅ cross-user `-a4f` (unit-tested); same-user reuse |
| Reserved slug | rejected | ✅ `POST {slug:api}` → 409; `slug/check?slug=api` → reserved + `api-app` |
| `GET /web/sites` | only caller's sites | ✅ owner-scoped segment read |
| Non-owner slug access | 404 | ✅ owner-scoped `get`/`delete` → None/False (unit-tested) |

## Honest notes / design choices

- **`slug/check` reports the CALLER's OWN taken slug as `available:true`** (it passes
  `for_user=user_id`). This is intentional: a user re-deploying to their own slug is
  allowed (re-deploy resets the 90-day clock, PRD §2.4). A slug taken by ANOTHER
  user reads `available:false` with an auto-suffixed `suggestion`. The cross-user
  collision suffix is covered by `test_allocate_collision_across_users_gets_suffix`
  (a live cross-user probe needs a second JWT — synthesised in the unit test).
- **`DELETE /api/v1/web/sites/:slug`** (early teardown) is **T-W9**, not T-W4. The
  registry's owner-scoped `delete` (the data layer it needs) ships + is unit-tested
  here; the endpoint + reaper land in T-W9.
- **Test artifacts left live:** `spoon-knife` + `tw4-second` (both the operator's own
  octocat/Spoon-Knife static deploys, 90-day TTL). No DELETE endpoint yet (T-W9);
  they are harmless and will be reaped at TTL.
- The "existing Caddy hosts" reserved leg is wired via `POCKETHANDS_WEB_RESERVED_EXTRA`
  (not yet set on the box — the static seed already covers `oh`/`ai2`/`api`/etc.).

## Rollback
- `/home/claude/openhands-app.env.bak-pre-v64-web-*` preserves the v63 image tag;
  v60–v63 images retained. Re-point `POCKETHANDS_IMAGE` + `systemctl --user restart`.
