# v50 — Deploy project-settings backend + git-ops + conflict + T21 backfill

**Date:** 2026-06-05
**Image:** `pockethands-openhands:e3d9abf-patches-v50` (FROM `:patches-v49`)
**Author:** Claude (Mac remote-in session)

## Why

Three of the four deferred items from the 2026-06-05 Ralph UX run were
"server-side, needs a redeploy". Investigating them surfaced that the **entire
per-project settings backend was never baked into prod**:

- `GET/PUT /api/v1/project-settings*` → returned the SPA HTML (route absent), so
  the Flutter **Project defaults** screen's save path 404'd server-side.
- `git_ops_router` (`/api/v1/git/*` — branches search, diff, push, pull, PR) and
  `conflict_router` (`/api/v1/git/conflict*`, `ai-resolve-conflict`) were also
  absent. The Mac overlay + tests had them; v49 deliberately kept them out
  because the overlay `app.py` was "ahead of prod" (see the v49 Dockerfile
  comment) and nobody had done the careful module-closure deploy.

So **T20** ("add the Worker LLM field") was only the visible tip — the real work
was deploying the whole project-settings stack the field belongs to.

## What shipped (strictly additive)

13 overlay modules copied on top of v49, plus the prod `app.py` with **3 router
includes injected** after `ide_chats_router` (nothing else in app.py changed):

| File | Role |
|---|---|
| `server/push/models.py` | **Superset** of v49 models: adds `notify_settings`, `notify_project_settings`, `project_settings`, `project_settings_overrides`, `conversation_conflicts`. Keeps DeviceToken / PairingCode / AgentApiKey / IdeChatSyncSettings / ExternalTranscript untouched. `create_all` is idempotent (only missing tables created). |
| `server/push/notify_routes.py` | Superset of prod's (663→1214 lines): adds `_require_notify_identity` / `_require_notify_user` (dual-auth helpers the new routers depend on) + pairing endpoints. |
| `server/push/notify_settings_schema.py` | NEW leaf schema. |
| `server/push/project_settings_schema.py` | NEW. Canonical per-project blob. **Includes T20** `llm.autopilot_worker_profile`. |
| `server/push/project_settings_store.py` | NEW. Per-user isolated settings store. |
| `server/push/project_settings_routes.py` | NEW. `/api/v1/project-settings*`. |
| `server/push/conflict_routes.py` | NEW. `conflict_router`. |
| `server/push/conflict_push.py` | NEW. |
| `server/push/ai_resolve.py` | NEW. AI merge-conflict resolution. |
| `server/push/sandbox_push.py` | NEW. `GitRunner` + push plumbing. |
| `server/routes/git_ops.py` | NEW. `git_ops_router`. |
| `server/routes/git_ops_flow.py` | NEW. Pure-logic git ops (no web deps). |
| `agent_provisioning/backfill_optin_defaults.py` | NEW. **T21** mcp_opt_ins backfill CLI. |

## Per-user isolation (AGENTS.md §3)

Every new router keys strictly on the request's own `UserAuth` identity. The
T21 backfill processes each `users/<id>/settings.json` independently — it never
reads one user's file to decide another's. Verified by reading each module's
auth dependency + the backfill's per-file loop.

## How it was verified BEFORE the live flip

Module-closure drift (the overlay imports newer symbols than prod had) is the
exact failure mode v49 avoided by leaving these out. So the candidate image was
**boot-tested in a throwaway container** (no port, `--rm`) by importing
`openhands.app_server.app:app` and inventorying routes — iterating until the
import closed:

1. First build (12 modules + app.py) → `ImportError: cannot import name
   '_require_notify_user' from notify_routes`. Prod's notify_routes was an older
   cut. → added the overlay `notify_routes.py` (superset).
2. Second build (13 modules) → **PASS**: app imports clean, **130 routes**,
   `/api/v1/project-settings{,/global,/projects,/projects/{repo_key}}` all
   present, 26 `/api/v1/git/*` routes, 3 `/api/v1/git/conflict*` routes.

Only after that green did anything touch the live `openhands-app` unit.

## T21 backfill (the data half)

`backfill_optin_defaults.py` seeds `agent_settings.mcp_opt_ins` for users where
it was **never set** (`None` / key absent), leaving an explicit `[]` (deliberate
opt-out) untouched. Names come from `default_seed.default_opt_in_names()` (live
catalog minus `dbmcp`). Idempotent via a `MIGRATION_OPTIN_BACKFILL_DONE` marker
+ a list-value short-circuit (a deleted marker can't double-seed).

Dry-run against the live settings dir confirmed both real users
(`github:42229769`, `github:224364721`) would be seeded with
`marionette, mempalace, obsidian, playwright, sentinel` — fixing issue #21
(every integration rendered OFF for pre-Part-2 users).

## Deploy steps (executed)

```bash
# build dir: /home/claude/openhands-build/current
# stage: v50-stage/ (the 13 overlay files + prod-extracted app.py w/ 3 includes)
docker build -f Dockerfile.v50 -t pockethands-openhands:e3d9abf-patches-v50 .
# boot-test (throwaway) — see above — must print ROUTECHECK_DONE
# run T21 backfill against the live settings dir (inside the new image)
# flip the systemd unit image tag v49 -> v50, daemon-reload, restart
# smoke-test: /api/v1/project-settings/global now 401 (auth) not 200 (SPA)
```

## Rollback

The systemd unit's `ExecStart` pins the image tag. To roll back: `sed` the tag
`patches-v50` → `patches-v49` in
`/home/claude/.config/systemd/user/openhands-app.service`, `daemon-reload`,
`restart`. The new tables are additive and harmless if unused, so rollback needs
no DB surgery. (The T21 seed in user settings files is also harmless under v49.)

