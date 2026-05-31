# FOLLOW-UP (AC-8) — opt-in WRITE path 404 fixed + live-verified on prod

**Date:** 2026-06-01 (Ralph iter-015)
**Branch:** `ralph/20260601-030354`
**Deployed image:** `pockethands-openhands:e3d9abf-patches-v37`
**Task:** Teach the opt-in WRITE/DELETE path the prod NESTED per-user settings
layout so `POST/DELETE /api/users/me/mcp_opt_ins/{name}` stop returning
`404 no settings file for this user`.

## TL;DR

The prior iter-013 fix (committed in `cddb6a4`) was **incomplete** — it was
deployed this iter (v35) and **still 404'd live**. Root-caused TWO distinct
defects, fixed both, redeployed (v37), and the full opt-in round-trip now
returns **200** on prod against the real user's nested settings file.

## What was already (wrongly believed) done

iter-013 added `_resolve_user_settings_path` to `mcp_opt_ins/router.py`, matching
nested `<dir>/<child>/settings.json` **only by content-derived safe id**
(`_content_safe_id` reads `user_id`/`user_safe_id`/`github_id`). iter-014 could
not deploy/verify (false "build host unreachable"), so it was never tested live.

## Root causes (both required to fix)

This iter deployed iter-013's code as **v35** and probed it live with a real-user
JWT — it returned `404 no settings file for this user`. Two layered bugs:

1. **WHERE (the primary bug): `_settings_dir()` resolved the WRONG directory.**
   The opt-in router read only `OH_USER_SETTINGS_DIR`, falling back to the empty
   `/data/openhands/settings`. But **prod does NOT forward `OH_USER_SETTINGS_DIR`
   into the container** — the systemd env file sets it for the `docker run` shell
   only; it is absent from the container env (`os.environ['OH_USER_SETTINGS_DIR']`
   is `None`). The reconciler READ path survives because AC-3 gave it a 4-rung
   smart default; the opt-in WRITE path never got one. The container DOES export
   `OPENHANDS_USERS_DIR=/.openhands/users` and `FILE_STORE_PATH=/.openhands`.

2. **HOW (secondary): nested match required a content id key the prod files lack.**
   The real `/.openhands/users/github:42229769/settings.json` carries **no**
   `user_id`/`user_safe_id`/`github_id` key — the identity lives only in the
   colon-form **dir name**. So `_content_safe_id` returned `None` and the nested
   match never fired even once the dir was scanned.

## The fix (`mcp_opt_ins/router.py`, overlay source of truth)

- `_settings_dir()` now mirrors `background_reconciler._resolve_settings_dir`'s
  4-rung precedence (first non-empty wins):
  `OH_USER_SETTINGS_DIR` > `OPENHANDS_USERS_DIR` > `FILE_STORE_PATH`+`/users` >
  `/data/openhands/settings`. Correct-by-default on prod without relying on an
  env var that isn't forwarded.
- `_resolve_user_settings_path` adds a **sanitized dir-name fallback**: a nested
  `<dir>/<child>/settings.json` matches when `_sanitize_user_safe_id(child.name)`
  equals the caller's `user_safe_id` (`github:42229769` → `github-42229769`).
  Content match still wins; only child dirs that actually contain a
  `settings.json` are considered, so a sibling `github_42229769/microagents/`
  (which sanitizes to the same id) never shadows the real file. Flat layout +
  the miss-log are unchanged.

## Tests (overlay, via `.venv-ralph`)

- `tests/mcp_opt_ins/test_nested_settings_layout.py` — extended from 3 → 7 tests:
  - nested resolution **with no content id key** (the real prod shape), POST + DELETE;
  - `_settings_dir()` 4-rung precedence (incl. empty-string-as-unset);
  - end-to-end prod reproduction: `OH_USER_SETTINGS_DIR` unset, `OPENHANDS_USERS_DIR`
    set, colon-form dir, no id key → POST resolves + persists.
- `pytest tests/mcp_opt_ins/` → **119 passed**; `tests/mcp_catalog/` → **376 passed**
  (1 pre-existing pytest-asyncio mark warning, not a failure).

## Live prod verification (image v37, real user `github:42229769`)

Short-lived in-container HS256 JWT (secret `OPENHANDS_JWT_SECRET` never left the
container); endpoints hit on `http://localhost:3000`:

| Step | Call | Before fix | After fix (v37) |
|------|------|-----------|-----------------|
| 1 | `DELETE /api/users/me/mcp_opt_ins/playwright` (idempotent probe) | 404 | **200** |
| 2 | `POST /api/users/me/mcp_opt_ins/playwright` | 404 | **200** (`status=provisioning`, `opt_ins=["playwright"]`, job enqueued) |
| 3 | nested `settings.json` `mcp_opt_ins` after POST | — | `["playwright"]` (persisted) |
| 4 | `DELETE /api/users/me/mcp_opt_ins/playwright` | 404 | **200** (`strategy=hard_delete_immediate`) |
| 5 | nested `settings.json` `mcp_opt_ins` after DELETE | — | `[]` (opted out) |

Server logs confirm: `user=github-42229769 opted into mcp=playwright` (router.py:785)
and `opted out ... strategy=hard_delete_immediate` (router.py:912), each enqueuing a
reconciler job. `_settings_dir()` resolves to `/.openhands/users` (exists=True)
in the container. No per-user container orphan after opt-out; final `opt_ins=[]`.

> Note: a pre-existing **shared** `oh-mcp-playwright` container (created 2026-05-21,
> `mcr.microsoft.com/playwright/mcp:v0.0.75`) is present but predates this work by
> 10 days and is unrelated to the per-user reconciler path — out of scope here.

## Deploy lineage

`v35` (iter-013 content-only fix — deployed, still 404'd) → `v36` (added dir-name
fallback — still 404'd, `_settings_dir` wrong) → **`v37`** (added `_settings_dir`
4-rung default — 200). Env `POCKETHANDS_IMAGE` bumped with timestamped `.bak`
backups at each step. Mac overlay (`router.py` + test) is the committed source of
truth; the deploy uses the standard thin-COPY `Dockerfile.vNN` mechanism.

## Note for the morning

iter-014 halted with `user_blocking` claiming the build host was unreachable —
that was a **false alarm** (it looked for hostname `oh-build`; the real prod WSL
host is reachable via the AGENTS.md SSH cheat-sheet at Tailscale `100.74.102.102`).
This iter reached it, deployed, and closed the task.
