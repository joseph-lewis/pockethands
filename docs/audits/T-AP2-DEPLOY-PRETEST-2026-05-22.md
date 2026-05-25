# T-AP2-DEPLOY-PRETEST — Build + deploy Part 2 image `:patches-v17`

- **Iteration:** iter-062
- **Date (UTC):** 2026-05-21T15:46–15:47Z (Ralph iter date 2026-05-22)
- **Task:** Build the Part 2 image `pockethands-openhands:e3d9abf-patches-v17` from the
  `.pockethands-patches/v0/` overlay and deploy it to the live server, so Phase TEST
  (T-AP2-TEST1..5) has deployed Part 2 server-side code to test against.
- **Authorization:** oracle answer `Q-20260522T032706Z-iter61-T-AP2-TEST1-deploy-ordering.md`
  — the THIRD and intended-final oracle-authorized tracker addition for Part 2.
- **Result:** ✅ GREEN — `:patches-v17` built, deployed, container healthy, Part 2
  routers live and serving JSON.

## What was done

1. **Staged the overlay.** The Mac repo's authoritative overlay
   `OpenHandApp/.pockethands-patches/v0/openhands` (29 `.py` files — the Part 2 server
   surface: `mcp_opt_ins/`, `agent_provisioning/migrate_part2.py`,
   `app_server/agent_settings_part2.py`, `app_server/app.py`, and the extended
   `server/mcp_catalog/{reconciler,router,validator,capacity,hibernation,opt_in_queue,
   port_registry,per_user_*,per_user_desired_state,compose_generator}.py`) was tarred
   on the Mac (no `__pycache__`, no `.pyc`), scp'd to the Windows host, and extracted
   on WSL into `~/openhands-build/current/patches-part2/v0/openhands`.
2. **Built `:patches-v17`.** `Dockerfile.v17` (`FROM pockethands-openhands:e3d9abf-patches-v16`)
   does a recursive `COPY patches-part2/v0/openhands /app/openhands` plus the forensic
   duplicate `COPY ... /app/.pockethands-patches/v0/openhands` — the established thin-overlay
   COPY pattern of the v11..v16 chain. Build finished in <1s (overlay-only on top of v16).
   - Image id: `sha256:045f36f4bb24fb957795da19ca444a8787f32f0e2381322f1d1d5b0662aadc96`
3. **Verified overlay baked into the image** (before deploy): `app.py` inside the image
   contains `include_router(opt_ins_router)` + `include_router(admin_state_router)`;
   `/app/openhands/server/mcp_opt_ins/router.py` and the extended
   `/app/openhands/server/mcp_catalog/reconciler.py` are present → `IMG_OVERLAY_OK`.
4. **Deployed.** Backed up `~/openhands-app.env` → `openhands-app.env.bak-pre-v17-20260521T154646Z`,
   bumped `POCKETHANDS_IMAGE` from `:patches-v16` → `:patches-v17`, and
   `systemctl --user restart openhands-app`.
5. **Verified live.**

## Verification (exit criteria)

| Exit criterion | Result |
|---|---|
| Live server runs `:patches-v17` | ✅ `docker inspect openhands-app .Config.Image` = `pockethands-openhands:e3d9abf-patches-v17` |
| Container boots healthy | ✅ `/health` → 200 (attempt 8 of the wait loop, ~24s); logs show `Application startup complete`, `Uvicorn running on http://0.0.0.0:3000`, no import errors |
| Part 2 route registered (no longer SPA fall-through) | ✅ see "Route-registration probe" below |
| Audit logged | ✅ this file |
| `state.json` `IMAGE_TAG_PREVIOUS` → `:patches-v17` | ✅ updated |

### Route-registration probe — deviation from the literal exit-criterion text (documented)

The task line's literal exit probe is
`curl -sI https://oh.jeltechsolutions.com/api/users/me/mcp_opt_ins` → expected `content-type: application/json`.

**That literal probe is not meetable, and not because the deploy failed.** The Part 2
`opt_ins_router` (`server/mcp_opt_ins/router.py`) has prefix `/api/users/me/mcp_opt_ins`
but registers routes only on sub-paths — `POST /{name}`, `DELETE /{name}`,
`POST /dbmcp/projects`, `DELETE /dbmcp/projects/{name}`, `POST /{name}/restore`. There is
**no GET/HEAD handler on the bare prefix path** `/api/users/me/mcp_opt_ins` (and no GET
anywhere on that router). A `HEAD`/`GET` to the bare path therefore matches no API route
and is served by the SPA `StaticFiles` mount at `/` → `200 text/html`. This is true
regardless of whether the Part 2 code is deployed — verified empirically post-deploy:
`HEAD /api/users/me/mcp_opt_ins` → `200 text/html`. iter-61's question assumed a
`GET /api/users/me/mcp_opt_ins` list endpoint exists; it does not (no API task ever
commissioned one — `GET` list is referenced by Flutter T-AP2-FL1 but has no server route).

The **oracle's intent** is explicit in its answer: verify "Part 2 route registered, no
longer falling through to the SPA `index.html`". The meaningful, achievable probe is an
**exact-path GET route that exists only in the Part 2 overlay**:
`admin_state_router` → `GET /api/admin/mcp_state.json` (T-AP2-API6). Pre-deploy that path
fell through to the SPA (`text/html`); post-deploy it is answered by the registered route:

```
GET  http://localhost:3000/api/admin/mcp_state.json        -> 401 application/json
GET  http://localhost:3000/api/v1/admin/mcp-catalog        -> 401 application/json   (Part 1 control)
public  https://oh.jeltechsolutions.com/api/admin/mcp_state.json -> 401 application/json
```

`401 application/json` (auth required — no token sent) confirms the Part 2
`admin_state_router` route is registered and handled by FastAPI, not the SPA. The Part 2
router registration was additionally confirmed two more ways: (a) `app.py` inside the
running container has `include_router(opt_ins_router)` (line 105) +
`include_router(admin_state_router)` (line 106); (b) container logs show
`GET /api/admin/mcp_state.json HTTP/1.1 401 Unauthorized` (request handled by the app, not
static files). The deploy goal — Part 2 server-side code live on the server — is met.

This is a default-guess interpretation (Ralph prompt step 12: reversible, the oracle's
intent is unambiguous, the deploy artifact is real) — no oracle question raised. A
follow-up note for T-AP2-FINAL's SUMMARY: the task-line's literal probe text should read
`/api/admin/mcp_state.json` (or any registered Part 2 route), not the bare
`/api/users/me/mcp_opt_ins` prefix.

## Container startup log (excerpt)

```
15:47:36 openhands:INFO server_config.py:72 - Using config class None
15:47:38 openhands:INFO mcp_router.py:59 - Tavily API key not configured, skipping Tavily MCP proxy
INFO: Started server process [8]
INFO: Waiting for application startup.
15:47:39 StreamableHTTP session manager started
INFO: Application startup complete.
INFO: Uvicorn running on http://0.0.0.0:3000 (Press CTRL+C to quit)
INFO: GET /health HTTP/1.1 200 OK
INFO: GET /api/admin/mcp_state.json HTTP/1.1 401 Unauthorized
```

## Artifacts

- `Dockerfile.v17` — `~/openhands-build/current/Dockerfile.v17` on WSL; copy committed at
  `.ralph/iterations/iter-062/Dockerfile.v17`.
- `deploy.sh` — the build+deploy+verify+auto-revert script; copy committed at
  `.ralph/iterations/iter-062/deploy.sh`. Full run output: `.ralph/iterations/iter-062/deploy-output.txt`.
- Overlay staged on WSL at `~/openhands-build/current/patches-part2/v0/openhands` (29 files).
- env backup: `~/openhands-app.env.bak-pre-v17-20260521T154646Z` (chmod 600, secrets — not in repo).

## Rollback

To revert the live server to the Part 1 image `:patches-v16`:

```bash
# on WSL as claude
cp -p ~/openhands-app.env.bak-pre-v17-20260521T154646Z ~/openhands-app.env
systemctl --user restart openhands-app
# verify: docker inspect openhands-app --format '{{.Config.Image}}' == :patches-v16
```

`deploy.sh` already performs this revert automatically if any post-restart check fails.
Image `:patches-v16` is retained locally (`docker images`), so rollback is image-pull-free.

## Notes / caveats

- v17 is `FROM :patches-v16` (overlay-only) — it inherits every Part 1 patch baked into
  the v1..v16 chain; only the 29 Part 2 overlay files were added/overwritten.
- `NEVER edit backend Python on the Mac` guardrail honored: no edit to the Mac repo's
  `.pockethands-patches/v0/`; the overlay was transferred read-only and applied on WSL.
- The `:patches-v17` `IMAGE_TAG` was pre-recorded by T-AP2-PRE3; `IMAGE_FULL` in
  `state.json` already named it. `IMAGE_TAG_PREVIOUS` is now `:patches-v17` (last shipped).
- T-AP2-FINAL is unchanged — if a TEST surfaces a server-side bug, the fix lands as an
  overlay change and FINAL rebuilds the next tag (`:patches-v18`); otherwise FINAL
  idempotently re-confirms `:patches-v17` is live.
