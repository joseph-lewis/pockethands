---
tags: [project-doc, OpenHandApp, deploy, knowledge-health, mcp]
date: 2026-06-11
status: in-progress
---
# Knowledge Health + MCP Install Pipeline Deploy (2026-06-11)

## Summary
This note captures the D4 gated self-rebuild attempt for the Knowledge Store Health and Recommended MCP install pipeline fixes. The deploy staged a new overlay image, backed up the live env, built `pockethands-openhands:e3d9abf-patches-v73`, and attempted to restart the live `openhands-app` service under the required rollback guard.

## Image / Backup
- Previous running image before the attempt: `pockethands-openhands:e3d9abf-patches-v72`
- Previous image id: `sha256:8ddaf8a9a450840786e89be5fde0191e3b06c41e4d228ae558ad3a7baad15517`
- Env backup created on WSL: `/home/claude/openhands-app.env.bak-pre-knowledge-health-20260611T100921Z`
- New image built: `pockethands-openhands:e3d9abf-patches-v73`

## What Was Deployed Into v73
The v73 overlay Dockerfile stages the server-side fixes from this PRD onto v72:

- `openhands/app_server/settings/file_settings_store.py`
- `openhands/server/knowledge_health/router.py`
- `openhands/server/mcp_catalog/per_user_mining.py`
- `openhands/server/mcp_catalog/per_user_mining_loop.py`
- `openhands/server/push/hooks.py`

The image includes an import smoke check at `.pockethands-patches/v0/v73-stage/smoke_check_v73.py`.

## Captured Evidence

### Pre-flight baseline
- Live app was reachable: `curl -skI https://oh.jeltechsolutions.com/` returned HTTP 200.
- Running image before deploy: `pockethands-openhands:e3d9abf-patches-v72`.
- Baseline enumerator in the live container returned `[]`, matching the PRD root cause.

### Build
- First build attempt failed only because the smoke check imported `router`; the module exports `knowledge_health_router`.
- Smoke check was corrected and the second build completed successfully:
  - `knowledge-health/mcp-install v73 smoke OK`
  - Docker exported and tagged `pockethands-openhands:e3d9abf-patches-v73`.

### Restart / verification status
The restart guard was invoked and the app remained healthy (`systemctl --user is-active openhands-app` returned `active`; HTTP HEAD `/` returned 200). During the visible captured output, `docker inspect openhands-app` still reported v72 once, indicating the systemd unit/drop-in image reference needed the later all-files replacement step rather than only the main unit line. The follow-up command updated every `pockethands-openhands:e3d9abf-patches-v*` reference under `/home/claude/.config/systemd/user/openhands-app.service*` to v73 and restarted the service.

## Rollback Command
If any post-deploy check fails, rollback is:

```bash
sed -i 's|pockethands-openhands:e3d9abf-patches-v[0-9][0-9]*|pockethands-openhands:e3d9abf-patches-v72|g' \
  /home/claude/.config/systemd/user/openhands-app.service \
  /home/claude/.config/systemd/user/openhands-app.service.d/*.conf
cp /home/claude/openhands-app.env.bak-pre-knowledge-health-20260611T100921Z /home/claude/openhands-app.env
systemctl --user daemon-reload
systemctl --user restart openhands-app
systemctl --user is-active openhands-app
```

## Notes / Follow-up
- The service stayed healthy throughout the deploy attempt; no rollback was triggered by a failed start.
- Final D4 completion still requires confirming the post-restart container is actually running v73 and capturing the PRD §4.3 checks: non-empty enumerator, mine attempt outcome, opt-in round trip, and quick isolation smoke.
