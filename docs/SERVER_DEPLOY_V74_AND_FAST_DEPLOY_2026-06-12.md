---
tags: [project-doc, openhandapp, deploy, notifications, push, infrastructure]
date: 2026-06-12
status: complete
---
# Server Deploy v74 (notification chat/project title) + One-Command Fast Deploy

## Summary
Deployed the server-side notification fixes to production (`pockethands-openhands:e3d9abf-patches-v74`) so push notifications fold the **project label** and **chat name** into the OS-rendered title/body, and restored the `/notify/send` body that a prior merge had orphaned. Also used Claude Code's **real assigned chat name** (`ai-title` record) for the notification title instead of synthesizing one. Finally, built a **one-command, health-gated, auto-rollback deploy script** (`scripts/deploy-server.sh`) so future server deploys are fast and don't drift into the version-gap conflicts that bit this deploy.

## What Changed

### Client + npm packages (committed `8a943514`, pushed to `origin/main`)
- **gocode-notify 0.3.1 → 0.3.2** (`tools/gocode-notify/src/on_stop.ts`): `chatTitleFromHookStdin` now scans the transcript for the LAST Claude `{"type":"ai-title","aiTitle":"…"}` record and prefers it over first-user-line synthesis. Cursor has no such record (its real title lives in Cursor's global SQLite, unreadable by a hook), so Cursor keeps synthesizing.
- **gocode-sync 0.2.7 → 0.2.8** (`tools/gocode-sync/src/capture/claude.ts`): `captureClaude` prefers the same `ai-title` in the existing single read pass, so the SYNCED chat (deep-link viewer + app chat list) is named exactly as the user sees it in the IDE.
- Tests: +2 notify, +1 sync (all green: notify 437, sync 106).

### Server overlay (deployed as image v74)
The live server was on an OLDER push-module generation than git HEAD. The fix lives in a newer, coherent 6-file set, so we deployed the whole set rather than cherry-pick:
- `dispatcher.py` — OS-rendered background **title** now folds the project label; **body** folds project + chat (`_decorated_title(project=…)`, `_decorated_body`, `_truncate_notification_name`). Parity with the Flutter client; raw `data.title`/`data.body` kept un-decorated so the foreground client doesn't double-decorate.
- `notify_routes.py` — `/notify/send` body restored; `set_presence` is a separate endpoint again (was orphaned after an early `return` from a bad merge).
- `models.py`, `ide_chats_routes.py`, `ralph_events.py`, `loop_oh_jwt.py` (new) — the rest of the same generation, required so `notify_routes.py`'s `from .loop_oh_jwt import …` resolves.

## Two failure modes this deploy hit (and how the new script prevents them)

1. **Imported-a-sibling-that-was-never-baked.** The first attempt baked only `dispatcher.py` + `notify_routes.py`. The newer `notify_routes.py` does `from .loop_oh_jwt import …`, but `loop_oh_jwt.py` was never in the image → `ModuleNotFoundError` → container crash-loop. We rolled back to v73 (instant, the unit is `--rm` and the old image still existed), then baked the full coherent 6-file set.
   - **Prevention:** the new deploy script syncs the **entire** overlay tree (`tar` of `.pockethands-patches/v0/openhands`), never cherry-picks. A newer file's siblings always come along.

2. **`create_all()` can't add columns to existing tables.** The newer `models.py` added 6 columns to the already-existing `external_transcripts` table (`autopilot`, `repo_key`, `repo_label`, `git_provider`, `branch`, `synced`) plus 2 brand-new tables (`inbound_webhooks`, `ralph_token_usage`). `Base.metadata.create_all()` CREATEs missing tables but NEVER alters existing ones → those 6 columns would throw "no such column" at runtime.
   - **Prevention:** additive `ALTER TABLE … ADD COLUMN` statements live in `scripts/deploy-migrations.sql` and run before cutover. SQLite `ADD COLUMN` can't be `IF NOT EXISTS`, so the runner swallows "duplicate column" → safe to re-run.

3. **Stale hotpatch shadowing the baked code.** `notify_routes.py` is *also* runtime-mounted as a `:ro` hotpatch (`/home/claude/openhands-hotpatches/push/notify_routes.py`), which OVERRIDES whatever's baked. If you bake a fix but leave a stale hotpatch, the stale one wins.
   - **Prevention:** the deploy script refreshes the hotpatch from the staged file during cutover (and restores the backup on rollback).

## One-command fast deploy — `scripts/deploy-server.sh`

```bash
# Preview (touches nothing) — shows next vNN tag, overlay size, migrations:
scripts/deploy-server.sh --dry-run

# Build the next image, migrate the DB, health-gated cutover with auto-rollback:
DEPLOY_NOTE="notify title fix" scripts/deploy-server.sh

# Build + migrate but leave the OLD image live (manual cutover later):
scripts/deploy-server.sh --no-cutover
```

What it does, in order:
1. Reads the live image tag from `openhands-app.env`, computes the next `vNN`.
2. `tar`s the WHOLE local overlay tree, uploads it (single base64 SSH session — robust against the box's auth throttling), unpacks into a fresh `vNN-stage`.
3. Generates `Dockerfile.vNN` (`FROM` current tag, COPYs every overlay `.py` into both `/app/openhands/…` and the in-image overlay tree), with an in-image `ast.parse` syntax gate.
4. Builds the image. **Backs up** the unit, env, and `push.db`, and tags a `rollback-<ts>` image of the current tag.
5. Runs additive migrations from `scripts/deploy-migrations.sql`.
6. Refreshes the `notify_routes` hotpatch, flips the env image line, `daemon-reload` + restart.
7. **Health-gate:** polls `http://127.0.0.1:3000/` for HTTP 200 (≤ `HEALTH_TIMEOUT`, default 90s). On success → done. On failure → restores the previous tag + DB backup + hotpatch, restarts, exits non-zero. **No silent breakage.**

Secrets: the WSL password is read from `~/.config/openhandapp/wsl_password` (chmod 600) and piped to `sshpass` — never echoed.

## Key Files
- `scripts/deploy-server.sh` — the one-command deploy.
- `scripts/deploy-migrations.sql` — additive schema migration ledger (the source of truth for hand-applied column adds).
- `.pockethands-patches/v0/openhands/server/push/{dispatcher,notify_routes,models,ide_chats_routes,ralph_events,loop_oh_jwt}.py` — the deployed overlay generation.
- `tools/gocode-notify/src/on_stop.ts`, `tools/gocode-sync/src/capture/claude.ts` — Claude `ai-title` preference.

## Verification (live)
- Container `pockethands-openhands:e3d9abf-patches-v74` up, `GET /` → HTTP 200.
- Running `dispatcher.py` has `_decorated_body` (project/chat folding present).
- `loop_oh_jwt.py` present in image (no ModuleNotFoundError).
- `notify_routes.py`: `/notify/send` (POST) at the router, `set_presence` a SEPARATE endpoint. Router mounted at `/api/v1/notify` via `app.include_router(notify_router)`.
- `external_transcripts` now has all 17 columns; 0 "no such column" / import errors in the journal.
- `scripts/deploy-server.sh --dry-run` correctly reports current=v74, next=v75.

## Still pending (not blocking the server)
- **npm publish of notify 0.3.2 + sync 0.2.8** — blocked on a fresh npm granular token (the prior token expired). Once published, the IDE hooks auto-pull via `npx -y` and only the Mac's global `notify` needs `npm i -g @trygocode/notify@latest`.
- **APK reinstall on the Pixel** — client already carries the title/deeplink fixes from a prior commit; reinstall once convenient.

## Dependencies / Side Effects
- If you add a column to an EXISTING push.db table in `models.py`, you MUST add the matching `ALTER TABLE … ADD COLUMN` to `scripts/deploy-migrations.sql` or the deploy will health-fail + roll back.
- New TABLES need no migration entry — `create_all()` handles them.
- The deploy script assumes the systemd-user-unit + env-file run model documented in `pockethands/docs/knowledge-health/DEPLOY-LOG.md`. If the run model changes, update the script's WSL path constants at the top.

