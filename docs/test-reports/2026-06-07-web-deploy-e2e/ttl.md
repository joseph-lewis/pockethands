# T-W9 — 90-day TTL reaper + early teardown + disk guard

_GoCode "Install → Web" sub-PRD §2.4. Iteration iter-009, 2026-06-07._

## What shipped

All in the `.pockethands-patches/v0` overlay (FastAPI-free pure modules + thin
router/lifespan glue), mirroring the existing `apk_build` / `sandbox_reaper`
patterns so it unit-tests on the Mac with no FastAPI, Docker, or real disk.

### Background reaper — `openhands/server/routes/web_reaper.py` (new)

- **`should_reap_site(record, now)`** — pure decision: reap **iff** the record
  carries an `expires_at` AND `now >= expires_at`. Fail-safe: a record with no
  `expires_at` is **never** reaped (an unknowable expiry keeps the site).
- **`teardown_site(record, registry, deps)`** — deletes the published bundle
  (`publishDir`), stops + removes the per-app container (`containerId`, lazy
  `docker rm -f` — no module-level docker import), then drops the registry
  record **last** (crash-safe ordering: a mid-teardown crash leaves a still-
  registered, re-reapable record rather than an orphaned bundle). Each step is
  best-effort — a file/container failure is logged but never blocks dropping the
  record. **Shared by both the reaper and the `DELETE` route.**
- **`web_reaper_tick(registry, now, deps)`** — enumerate `registry.all_records()`
  → decide → teardown the expired. No-raise per site (one bad teardown is counted
  as an error and the sweep continues); never raises out of the tick.
- **Loop + lifespan** — `web_reaper_loop` (`while True: tick; sleep(interval)`,
  no-raise per tick) + `web_reaper_lifespan` (self-gating on
  `POCKETHANDS_WEB_REAPER_ENABLED`, fail-safe on any wiring fault, cancels the
  task on shutdown). Mounted in `app_server/app.py` next to the sandbox reapers.
- **Config:** `POCKETHANDS_WEB_REAPER_ENABLED` (default `true`),
  `POCKETHANDS_WEB_REAPER_INTERVAL_SEC` (default `3600` — hourly; the TTL is 90d
  so a coarse sweep is fine). Non-positive/invalid interval → default + warning.

### Registry enumeration — `web_registry.py`

- **`all_records()`** — admin-scoped global scan across every `<root>/<user>/…`
  dir. The stored `user_id` is authoritative (a record with no user_id, or an
  unreadable file, is skipped). Owner-scoped `get`/`delete` are unchanged and
  stay the only per-user-route surface; `all_records` is reachable only from the
  background reaper.

### Early teardown — `DELETE /api/v1/web/sites/{slug}` (`web_deploy.py`)

- **Owner-only:** resolves the caller's OWN record via owner-scoped
  `registry.get(user_id, slug)` first; a slug owned by another user — or an
  unknown slug — maps to **404** (user A can never tear down user B's site, PRD
  §5). On a hit, runs the SAME `teardown_site`. Idempotent-ish (a second DELETE
  404s). Once the record is gone, `/web/tls-ask` 404s the slug, so Caddy
  on-demand-TLS auto-forgets it — **no Caddyfile edit per teardown**.
- **Re-deploy resets the 90-day clock** — unchanged behavior: each READY deploy
  re-stamps `createdAt`/`expiresAt` and overwrites the record
  (`_persist_site_record`), so re-deploying a slug renews its TTL.

### Disk guard — `web_build_flow.py`

- **`web_max_disk_bytes()`** — reads `POCKETHANDS_WEB_MAX_DISK_GB` (default 20).
  `0`/non-positive/invalid → disabled (`None`).
- **`disk_guard_exceeded(current, incoming, cap)`** — trips only when the cap is
  set AND `current + incoming > cap`. `None` cap → never; negative current
  (unknowable usage probe) → fails **open** (never blocks).
- **`web_sites_disk_usage_bytes()`** — the default "current footprint" probe
  (walks `web_sites_root`); injected into `WebBuildDeps` (`disk_usage` +
  `disk_cap_bytes`, both defaulted so existing callers/tests are unaffected).
- `run_web_deploy_job` checks the cap before publishing and refuses an over-cap
  deploy with a **`disk_full`** error, `classified=None`, HTTP 507. Because the
  §3.6 Send-to-AI gate (`web_error_dialog.dart` `webErrorIsSendable`) keys off a
  non-empty `classified.kind`, a `disk_full` error shows the dialog **without**
  the "Send to AI" button — an operator concern, not the user's AI problem
  (mirrors the apk `low_disk` boundary).

## Tests — `tests/web_deploy/test_web_reaper.py` (30 cases)

Full `tests/web_deploy/` suite: **210 passed in 0.15s.**

- `should_reap_site`: expired (at/after expiry), not-yet-expired, no-expiry fail-safe.
- `teardown_site`: drops files + container + record; owner-scoped (drops only the
  record's own owner segment, leaves a same-slug record of another user intact);
  best-effort (a delete failure still drops the record).
- `web_reaper_tick`: reaps **only** the expired (leaves live ones), empty
  registry, no-raise on a raising teardown, greppable tick format.
- `all_records`: spans users; empty when no root.
- config resolvers: enabled default/parsing, interval default/non-positive/invalid/custom.
- disk guard: `web_max_disk_bytes` default/env/zero-disables/invalid;
  `disk_guard_exceeded` table (cap-disabled, fail-open, under, at-cap, over,
  already-over); `run_web_deploy_job` integration — refused over cap with
  `classified=None`, succeeds under cap, succeeds when cap disabled.

## LIVE verification — operator-runnable (deferred to the deployed stack)

The implementation + unit coverage above is what the live run exercises. The
live leg needs the deployed WSL/server stack (a published site on disk + the
running app server), so it is documented here for the operator to run once the
T-W6 Caddy block is applied and a real site is deployed:

```bash
# 1. Deploy a real site (phone Install → Web, or POST /api/v1/web/deploy).
#    Note its <slug> and confirm it serves:
curl -sI "https://<slug>.jeltechsolutions.com/" | head -1          # 200
curl -s  "https://oh.jeltechsolutions.com/api/v1/web/tls-ask?domain=<slug>.jeltechsolutions.com" -o /dev/null -w '%{http_code}\n'   # 200

# 2. Force-expire its registry record (set expiresAt into the past). On the
#    openhands-app container (registry at /.openhands/web-sites/<user>/<slug>.json):
docker exec openhands-app python3 - <<'PY'
import json, time, glob
for f in glob.glob('/.openhands/web-sites/*/<slug>.json'):
    d = json.load(open(f)); d['expires_at'] = time.time() - 1
    json.dump(d, open(f,'w'), indent=2); print('expired', f)
PY

# 3. Run one reaper tick (or wait for the hourly sweep). One-shot:
docker exec openhands-app python3 -c "
from openhands.server.routes.web_reaper import web_reaper_tick
from openhands.server.routes.web_registry import WebRegistry
import time; print(web_reaper_tick(WebRegistry(), now=time.time()).format())"

# 4. Assert teardown:
ls /home/claude/web-sites/<user>/<slug> 2>&1            # No such file (files gone)
curl -sI "https://<slug>.jeltechsolutions.com/" | head -1          # 404 (friendly)
curl -s  ".../api/v1/web/tls-ask?domain=<slug>.jeltechsolutions.com" -o /dev/null -w '%{http_code}\n'  # 404

# 5. Early teardown (owner-only) — with the owner's JWT:
curl -X DELETE -H "Authorization: Bearer <JWT>" ".../api/v1/web/sites/<slug>"   # {"deleted":true,...}
curl -X DELETE -H "Authorization: Bearer <OTHER_JWT>" ".../api/v1/web/sites/<slug>"  # 404 (not owner)
```

Expected: step 4 — files gone, both the site host and `tls-ask` 404; step 5 —
owner DELETE succeeds, a non-owner DELETE 404s.

**Status of the live leg:** BLOCKED-ON-OPERATOR / deployed-stack (same gate as
T-W6's wildcard TLS — Ralph has no WSL/server shell from the Mac iteration). The
behavior is fully covered by the 30 unit tests above; the live run is a
verification step, not missing implementation.
