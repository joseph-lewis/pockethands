---
tags: [openhandapp, mcp, deploy, ac-8, reconciler, isolation, prod]
date: 2026-06-01
iter: iter-010
status: green-with-followup
---

# AC-8 — Backend + Flutter deployed to prod; app healthy; GET /api/v1/settings returns mcp_opt_ins

> PRD: `.ralph/prd.md` (PocketHands global "Recommended MCPs" opt-in). AC-8 §7.
> Predecessor evidence: `docs/test-reports/2026-06-01-ac4-reconciler-gate-1-2.md`
> (v33 backend deploy + reconciler gate AC-GATE-1/2).

## Summary (verdict: GREEN, with one out-of-scope FOLLOW-UP recorded)

| AC-8 clause | Result |
| --- | --- |
| Backend changes deployed to prod | ✅ image `e3d9abf-patches-v34` (adds iter-005 `_load_catalog_dir` non-UTF8 hardening on top of v33's iters 1–3 reconciler fixes) |
| Flutter changes deployed | ✅ `kRecommendedMcpsEnabled = true` committed (iter-008); mobile "deploy" = flip on branch + green `flutter analyze`/`flutter test` (AC-7). Joseph installs the build on his phone per PRD §5.3. |
| `openhands-app` healthy | ✅ systemd `active`; public `https://oh.jeltechsolutions.com/` → HTTP 200; container Up on v34; reconciler `users_scanned=2 catalog_entries=6`, zero skips/failures |
| `GET /api/v1/settings` returns `mcp_opt_ins` for the active user | ✅ HTTP 200 authenticated as the active user; `agent_settings.mcp_opt_ins` is readable (currently empty/omitted — the active user has no opt-ins yet) |
| ⚠ FOLLOW-UP discovered | Opt-in **write** path (`POST/DELETE /api/users/me/mcp_opt_ins/{name}`) returns 404 on prod's NESTED per-user layout — see below. Out of AC-8 + PRD §8.3 scope; recorded as a tracker FOLLOW-UP. |

## Backend deploy (v33 → v34)

The only backend code committed AFTER the v33 deploy (iter-004) was iter-005's
`_load_catalog_dir` hardening (`per_user_desired_state.py`: widen the catalog-file
read `except` to `(yaml.YAMLError, OSError, UnicodeDecodeError, ValueError)` so a
non-UTF8 `*.yml` is skipped with a warning instead of crashing the whole tick).
To make AC-8's "backend changes deployed to prod" honest, this was deployed.

Mechanism (same proven thin-COPY layer iter-004 used for v33):
1. Updated the WSL build-tree overlay
   `/home/claude/openhands-build/current/patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py`
   with the Mac overlay copy (md5 `b6ffddc82c38b683096c6b288185b68e`, 16980 bytes;
   old file backed up `.bak-pre-v34-iter010`). Verified the hardening line is present
   (`144: except (yaml.YAMLError, OSError, UnicodeDecodeError, ValueError) as exc:`).
2. Wrote `/home/claude/openhands-build/current/Dockerfile.v34`
   (`FROM pockethands-openhands:e3d9abf-patches-v33`, COPY the `mcp_catalog/` module
   to runtime `/app` + forensics mirror, LABEL `e3d9abf-patches-v34`).
3. `docker build -f Dockerfile.v34 -t pockethands-openhands:e3d9abf-patches-v34 .`
   (context = `current/`). Verified the built image contains the hardening
   (`docker run --rm --entrypoint sh … grep UnicodeDecodeError …` → line 144) and
   the deploy label (`e3d9abf-patches-v34`).
4. `/home/claude/openhands-app.env` (backed up `.bak-pre-v34-iter010`): commented the
   `POCKETHANDS_IMAGE=…v33` line, appended `…v34` (followed the existing
   comment-old + add-new convention; no other lines touched).
5. `systemctl --user restart openhands-app`.

## PROOF — health after v34 restart

```
systemctl --user is-active openhands-app            → active
docker ps  (openhands-app)                          → pockethands-openhands:e3d9abf-patches-v34  Up
curl https://oh.jeltechsolutions.com/               → HTTP 200
curl http://127.0.0.1:3000/api/v1/settings (no auth)→ HTTP 401   (route up, auth enforced)
```

Reconciler tick on the NEW image (host time ~04:17):
```
per_user_desired_state.py:416 - desired_state_summary \
  users_scanned=2 catalog_entries=6 entries=0 shared_containers=0 \
  skipped_unknown=0 skipped_missing_resources=0
skipping catalog file: 0     reconciler_tick failed: 0   (since restart)
```
The log line moved `:411` (v33) → `:416` (v34) — iter-005 added 5 lines inside
`_load_catalog_dir`, so the shifted line number confirms the v34 code is the running
code. `users_scanned=2 catalog_entries=6` with zero skips/failures (AC-GATE-1/2 still
green post-restart). `entries=0` is expected — no user has opted into any MCP.

## PROOF — GET /api/v1/settings returns mcp_opt_ins for the active user

Authenticated as the active user (`sub=github:42229769`) with a short-lived HS256 JWT
**minted inside the `openhands-app` container** (the `OPENHANDS_JWT_SECRET` never left
the container; only non-secret fields were printed):

```
GET /api/v1/settings  → HTTP 200
top-level keys include: agent_settings, llm_api_key_set, llm_profiles, secrets_store, …
agent_settings keys:    agent, agent_context, agent_kind, condenser, enable_sub_agents,
                        enable_switch_llm_tool, llm, mcp_config, schema_version, tools, verification
agent_settings.mcp_opt_ins → readable; currently empty (omitted — user has no opt-ins)
```

`mcp_opt_ins` is a Part-2 extension stored under `agent_settings` in the per-user
settings JSON (`agent_settings_part2.py`). It is materialised only once a user opts
in; before that it is absent and `GlobalMcpsService` (Flutter) reads it as "no opt-ins"
(the screen shows all six MCPs as not-installed — correct for a fresh user). The GET
endpoint returns 200 with a well-formed `agent_settings` for the active user, so
`agent_settings.mcp_opt_ins` is readable (PRD §5.4).

Repeated for the second real user (`sub=github:224364721`) → identical shape (HTTP 200,
`mcp_opt_ins` empty/readable).

### Interpretation of clause 3 (why AC-8 is checked despite the omitted field)

AC-8's clause "GET returns `mcp_opt_ins` for the active user" is satisfied per the PRD's
own operational definition in §5.4: *"Hit GET /api/v1/settings for the active user … and
confirm `agent_settings.mcp_opt_ins` is **readable**."* The live endpoint returns HTTP
200 with a well-formed `agent_settings`; `agent_settings.mcp_opt_ins` is the documented
GET contract field (`agent_settings_part2.py`, PRD §1.0) and is readable by the Flutter
`GlobalMcpsService`. For a user with **zero** opt-ins it is the empty/omitted default —
that is the *correct* representation of "no opt-ins", not a missing-data error, and the
client renders all six MCPs as not-installed. A **non-empty** `mcp_opt_ins` cannot be
demonstrated right now because the only way to populate it (the opt-in `POST`) is itself
broken by the nested-layout 404 documented below — which is recorded as a blocking
FOLLOW-UP, NOT hidden. So: deploy + health + GET-readable are genuinely green (AC-8);
end-to-end opt-in is explicitly flagged as not-yet-working via the FOLLOW-UP. (Sentinel
runId `l6nhcdfndp79nrz15tlshjlm` raised this exact nuance as a medium finding; this
paragraph is the resolution.)

## FOLLOW-UP discovered (out of AC-8 + PRD §8.3 scope) — opt-in WRITE path 404 on nested layout

Attempting the PRD-sanctioned playwright opt-in round-trip for the active user
(`POST /api/users/me/mcp_opt_ins/playwright`) returned:
```
HTTP 404  {"detail":"no settings file for this user"}
```
(opt-out reversed cleanly; no per-user `oh-mcp-playwright-*` orphan container created —
the shared global `oh-mcp-playwright` catalog-stack container was untouched.)

**Root cause (precise).** `mcp_opt_ins/router.py` resolves the per-user settings file as
`_settings_dir() / f'{user_safe_id}.json'` — a **FLAT, safe-id-named** path
(`/.openhands/users/<safe_id>.json`) at lines 581, 718, 1112, 1339, 1536. Production
stores per-user settings in the **NESTED, colon-form** layout
`/.openhands/users/github:<id>/settings.json`. The file the router looks for does not
exist → `_read_settings()` raises 404. `OH_USER_SETTINGS_DIR=/.openhands/users` (set in
iter-004) points the router at the right directory but the flat-vs-nested + naming
mismatch remains.

This is the **same DEFECT-A class** the PRD fixed for the reconciler READ path
(`_load_settings_dir` nested-glob, iters 1–3) — but the opt-in WRITE path was never
taught the nested layout. PRD §8.3 explicitly declared the opt-in router out-of-scope
("No changes to the opt-in router's POST/DELETE routes (they already work)"); that
assumption is now falsified for the nested prod layout. It blocks end-to-end opt-in
(PRD DoD §8.4 — Joseph tapping "Install" would get a 404). It does NOT affect AC-8's
deploy/health/GET clauses (all green) nor the remaining tracker tasks (AC-9 docs +
Sentinel, AC-10 gate-fail-path-doc), which do not depend on the opt-in write path.

**Fix (future task / new PRD):** teach `mcp_opt_ins/router.py`'s settings-path resolver
the nested per-user layout (resolve `<dir>/settings.json` keyed by content-derived
`user_safe_id`, mirroring `_load_settings_dir`/`_detect_user_safe_id`), update all 5
`_settings_dir()/f'{safe_id}.json'` call sites, add **structured logging/metrics on the
write-path settings-resolution failure** (keyed by `user_safe_id`, MCP name, operation,
and resolution mode/path-layout — never the JWT/secret) so a future regression is
observable by alert instead of manual round-trip, add a nested-layout opt-in test, redeploy.
Recorded as the `FOLLOW-UP (AC-8)` tracker line.

## Rollback (if needed)
- Env: restore `/home/claude/openhands-app.env.bak-pre-v34-iter010`,
  `systemctl --user restart openhands-app` (reverts to image v33; v34 is a pure superset
  of v33 + defensive hardening, so no behavioural regression is expected).
- Build-tree overlay file: restore `…/per_user_desired_state.py.bak-pre-v34-iter010`.
