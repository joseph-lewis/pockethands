# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **T-DV-P0** — Mac pre-flight: verify Ralph done + clean tree + flutter analyze/test green; write `.ralph/DEPLOY-READY-v22.txt` marker. (Phase 0, see PRD §2)
- [x] **T-DV-P1A** — Snapshot WSL `patches/v0/` + `patches-part2/v0/` to `patches.bak-pre-v22-<TS>/` before any mutation. (Phase 1, see PRD §3)
- [ ] **T-DV-P1B** — Rsync Mac `.pockethands-patches/v0/` → WSL `/home/claude/openhands-build/current/patches/v0/`. Verify file count ≥80 + 9 expected `openhands/server/*` subdirs present. (Phase 1)
- [ ] **T-DV-P2A** — Write `/home/claude/openhands-build/current/Dockerfile.v22` per the template in PRD §4 (14+ COPY blocks across 8 subsystems). (Phase 2)
- [ ] **T-DV-P2B** — `docker build -f Dockerfile.v22 -t pockethands-openhands:e3d9abf-patches-v22 .` — verify image present + ~2.2 GB. (Phase 2)
- [ ] **T-DV-P2C** — Spin throwaway container off the new image; run `pytest /tests/auth_aliases/ -x --tb=short` in-container; require exit 0. (Phase 2)
- [ ] **T-DV-P3A** — On Mac: `cd pockethands/sentinel-core && ./regen-src.sh` to refresh `sentinel-core-src.tgz` from `/Users/bigsms/src/Personal/Sentinal/`. (Phase 3, see PRD §5)
- [ ] **T-DV-P3B** — Rsync `pockethands/sentinel-core/` Mac → WSL `/home/claude/openhands-mcp/sentinel-core/`. Verify Dockerfile, compose.yml, sentinel-core-src.tgz all present. (Phase 3)
- [ ] **T-DV-P3C** — Push RSA public key from `~/.config/openhandapp/sentinel-jwt/public.pem` to WSL `/home/claude/.openhands/sentinel_jwt_public.pem` (chmod 644); append `SENTINEL_SECRET_KEY` + `SENTINEL_JWT_PUBLIC_KEY` (escaped multi-line) + `SENTINEL_JWT_AUDIENCE` to WSL `/home/claude/openhands-mcp/.env`. (Phase 3)
- [ ] **T-DV-P3D** — On WSL: `cd /home/claude/openhands-mcp && docker compose -f sentinel-core/compose.yml --env-file .env up -d --build`; wait 10s; verify `docker ps` shows `oh-mcp-sentinel-core` Up. (Phase 3)
- [ ] **T-DV-P3E** — `docker exec oh-mcp-sentinel-core curl -fsS http://127.0.0.1:7777/health` returns JSON ok; logs show `Mode: 1` + `JWT public key loaded`. (Phase 3)
- [ ] **T-DV-P4A** — Backup OH env to `.bak-pre-v22-<TS>`; ship RSA private key to WSL `/home/claude/.openhands/sentinel_jwt_private.pem` (chmod 600); ship `~/.config/openhandapp/gitlab_oauth.env` → WSL `/home/claude/gitlab_oauth.env` (chmod 600). (Phase 4, see PRD §6)
- [ ] **T-DV-P4B** — Append 5 new vars to `/home/claude/openhands-app.env` (`OH_PER_USER_RECONCILER_ENABLED=0`, `KPOCKETHANDS_SENTINEL_SYNC_ENABLED=0`, `POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=0`, `SENTINEL_BASE_URL=http://oh-mcp-sentinel-core:7777`, `OPENHANDS_SENTINEL_JWT_PRIVATE_KEY=<escaped PEM>`); bump `POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v22`. (Phase 4)
- [ ] **T-DV-P4C** — Write systemd drop-in `~/.config/systemd/user/openhands-app.service.d/v22-env-passthrough.conf` per PRD §6 T-DV-P4C (loads GitLab env file + redefines ExecStart with all 24 `-e` flags); `systemctl --user daemon-reload`. (Phase 4)
- [ ] **T-DV-P4D** — Pre-restart sanity: env files parse via `bash -n`; image exists; Sentinel core on `oh-mcp` network. Output ends with `PRE-RESTART-OK`. (Phase 4)
- [ ] **T-DV-P5A** — `systemctl --user restart openhands-app`; wait 15s; verify `is-active=active`, `docker ps` shows v22, journal shows `Uvicorn running` + no Python tracebacks. (Phase 5, see PRD §7)
- [ ] **T-DV-P5C** — `curl https://oh.jeltechsolutions.com/api/v1/web-client/config` returns 200 JSON listing both `github` AND `gitlab` providers. (Phase 5; T-DV-P5B is the rollback path, only used on failure.)
- [ ] **T-DV-P6A** — Dark-flag smoke: both `/auth/github/login` and `/auth/gitlab/login` return HTTP/2 302 with provider-specific `location:` headers. (Phase 6, see PRD §8)
- [ ] **T-DV-P6B** — Dark-flag smoke: `/api/v1/admin/mcp-catalog` returns 401 without JWT (route exists, gating works). (Phase 6)
- [ ] **T-DV-P6C** — Dark-flag smoke: `/api/v1/admin/sentinel-sync/status` returns 401 without JWT (route exists). (Phase 6)
- [ ] **T-DV-P6D** — Dark-flag smoke: after 60s idle, `journalctl --user -u openhands-app --since "5 minutes ago"` shows no new tracebacks/errors. (Phase 6)
- [ ] **T-DV-P7A** — Flip `OH_PER_USER_RECONCILER_ENABLED=1`; restart; journal shows `Per-user reconciler: ENABLED (60s tick)`. (Phase 7, see PRD §9)
- [ ] **T-DV-P7B** — Wait 90s; verify ≥2 `Reconciler tick` log lines, no errors. (Phase 7)
- [ ] **T-DV-P7C** — Flip `KPOCKETHANDS_SENTINEL_SYNC_ENABLED=1`; restart; journal shows `Sentinel sync: ENABLED` + `Sentinel JWT signer loaded (RS256)` + correct base URL. (Phase 7)
- [ ] **T-DV-P7D** — Sentinel wire-test: `docker exec openhands-app python -c "..."` to mint a JWT for `github:42229769` and call `oh-mcp-sentinel-core:7777/v1/me/whoami`; expect `status=200` + correct user_id in body. (Phase 7)
- [ ] **T-DV-P7E** — Flip `POCKETHANDS_SENTINEL_REVIEW_PROFILE_PICKER=1`; restart; `curl .../api/v1/web-client/config | jq '.features.sentinel_review_profile_picker'` returns `true`. (Phase 7)
- [ ] **T-DV-P7F** — Idle stability check: 300s sleep then verify no `ERROR|Traceback|Exception` in openhands-app journal + oh-mcp-sentinel-core docker logs. (Phase 7)
- [ ] **T-DV-P8A** — Verify Joseph's user dir shape: `/home/claude/.openhands/users/github:42229769/` has expected files; identity_aliases.json presence informational. (Phase 8, see PRD §10)
- [ ] **T-DV-P8B** — Write `docs/test-reports/2026-05-28-wsl-deploy-v22-joseph-smoke-script.md` with the 5-section manual smoke checklist per PRD §10 template. (Phase 8)
- [ ] **T-DV-P8C** — Append v22 follow-ups (secret rotation, APK build, multi-user gate, Anthropic OAuth) to `docs/follow_ups.md`. (Phase 8)
- [ ] **T-DV-P9** — Write `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28_DONE.md` per PRD §11 template, referencing actual commit SHAs from each phase. (Phase 9)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
