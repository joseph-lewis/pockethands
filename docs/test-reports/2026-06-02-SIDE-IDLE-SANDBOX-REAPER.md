# SIDE_IDLE_SANDBOX_REAPER — idle agent-server sandbox reaper

**Date:** 2026-06-02
**Iter:** iter-008
**Tracker task:** `SIDE_IDLE_SANDBOX_REAPER` — Add a server-side idle-sandbox reaper
(background task that `docker rm`s `oh-agent-server-*` containers idle > ~30min,
configurable). Apply via overlay patch + rebuild. *(PRD §7.2.)*
**Result:** ✅ DONE — overlay patch landed, image `e3d9abf-patches-v41` built,
deployed live, health-gated green. Reaper ships **DARK BY DEFAULT**.

---

## 1. Root cause this addresses (PRD §2.1 / §7)

OpenHands **pauses** idle agent-server sandboxes (Docker `pause`) but **never
removes** them, so paused/exited `oh-agent-server-*` containers accumulate for
days. This let **40 stale containers** pile up and drove the host to **557 MiB
free of 30 GiB**; a manual cleanup recovered 19 GiB. At ≈0.5–1 GiB per
container, a 30 GiB host tops out at ~20–30 *active* sandboxes — so without a
reaper, multi-user is not safe. This is the multi-user scaling blocker.

## 2. What was added (overlay patch — the source of truth)

Two files changed in `.pockethands-patches/v0/` (purely additive on top of the
live `v40` image — `app.py` was byte-identical across the Mac overlay, the v40
image, and WSL staging before this change: sha `bf348be…`, 501 lines):

| File | Change |
|---|---|
| `openhands/app_server/sandbox/idle_sandbox_reaper.py` | **NEW** — the reaper module. |
| `openhands/app_server/app.py` | +46 lines: one flag-gated background lifespan (501→547). |
| `tests/sandbox/test_idle_sandbox_reaper.py` | **NEW** — 8 unit tests. |
| `Dockerfile.v41` | **NEW** — `FROM …v40`, COPY the two runtime files. |

### Design

- **`reap_idle_sandboxes(docker_client, *, idle_seconds, now, first_seen)`** —
  one pass. Lists all containers, scopes to the `oh-agent-server-` prefix, and
  removes (`container.remove(force=True)`) any that have been **continuously
  non-running** (`paused`/`exited`/`created`/`dead`/`removing`) for ≥ the idle
  window. `now` (monotonic) and `first_seen` (id → first-observed-idle time) are
  injected so the idle window is testable without sleeping.
- **`_reaper_loop(...)`** — `while True: reap; sleep(interval)`, started/cancelled
  by a real FastAPI lifespan (mirrors the per-user reconciler / mempalace
  automine loops — `@app.on_event` is a silent no-op under a custom `lifespan=`).

### Safety properties

1. **A `running` sandbox is NEVER reaped** and immediately clears its idle
   clock — an actively-serving container is never touched.
2. **Grace window via in-memory clock:** a container must be observed
   *continuously* non-running for the full idle window before removal. Across a
   restart the clock resets (conservative — a paused container gets a fresh full
   window rather than being reaped on the first post-restart tick).
3. **No-raise contract:** every tick body is wrapped; a `containers.list` failure
   or a per-container `remove` failure is captured on the report and logged,
   never propagated into the event loop (one bad tick can't crash the server).
4. **Scoped:** only the `oh-agent-server-` prefix — never `openhands-app`,
   `oh-mcp-*`, or any other container.

### Configuration (all env-resolved, optional)

| Env var | Default | Meaning |
|---|---|---|
| `OH_SANDBOX_REAPER_ENABLED` | `0` (off) | Kill-switch. **Dark by default.** |
| `OH_SANDBOX_REAPER_IDLE_SECONDS` | `1800` (30 min) | Idle window before reap. |
| `OH_SANDBOX_REAPER_INTERVAL_SECONDS` | `300` (5 min) | Sweep period. |

## 3. Dark-by-default rationale

The reaper ships **disabled** (`OH_SANDBOX_REAPER_ENABLED` default `0`), exactly
like the per-user reconciler and mempalace-automine background loops ("dark until
the deploy flips it to 1"). A background task that `docker rm -f`s containers is
destructive if mis-tuned, so enabling it on production is a deliberate ops
decision rather than an auto-on default in an unattended deploy. The capability
is present in the running image and is one env flip away.

**To enable:** add `OH_SANDBOX_REAPER_ENABLED=1` (optionally tune
`OH_SANDBOX_REAPER_IDLE_SECONDS` / `OH_SANDBOX_REAPER_INTERVAL_SECONDS`) to
`/home/claude/openhands-app.env` and `systemctl --user restart openhands-app`.
On enable, the boot log prints `idle sandbox reaper task spawned (name=oh-idle-sandbox-reaper)`
and `idle sandbox reaper loop started (...)`. The 3 stale baseline stubs below
are exactly what it will reap on the first post-window sweep.

## 4. Build + deploy evidence (live WSL host)

- **Live image before:** `pockethands-openhands:e3d9abf-patches-v40`.
- **Built:** `pockethands-openhands:e3d9abf-patches-v41` — incremental
  (`FROM v40`, COPY 2 files), build succeeded (`naming to … v41 … DONE`).
- **In-image validation** (`docker run --rm … python -`): the exact symbols
  `app.py` imports under the flag resolve (`IMPORT_OK prefix='oh-agent-server-'
  idle_default=1800.0 interval_default=300.0`); functional smoke confirmed
  paused-past-window → reaped with `force=True`, running → never reaped,
  non-prefix → ignored.
- **Env:** `/home/claude/openhands-app.env` backed up
  (`.bak-pre-v41-20260602T022332Z`); active line set to a clean tag
  `POCKETHANDS_IMAGE=pockethands-openhands:e3d9abf-patches-v41`; reaper flag
  absent (dark).
- **Restart + health gate:** `systemctl --user restart openhands-app` →
  `/api/health` returned **200 at t=24s**; running image now
  `…v41` (label `e3d9abf-patches-v41`); boot log: **0** `idle sandbox reaper
  task spawned` lines (dark, correct), **0** tracebacks; reconciler + automine
  loops tick normally.
- **Public URL:** `https://oh.jeltechsolutions.com/api/health` → **200**.
- **Module present in running container:** `/app/openhands/app_server/sandbox/idle_sandbox_reaper.py` → PRESENT.
- **No sandbox leak from this work:** agent-server containers unchanged — still
  the 3 baseline stubs (`…7mPriCScCRiEZ40kGRdmb0` Created,
  `…6bzNr34C4oK3U1wus5xCGU` Created, `…3oB94lWukaXZvCJLfV1NDr` Exited 11d);
  19 GiB free. The build/validation used `docker run --rm` and created zero
  agent-server containers.

## 5. Unit tests (`tests/sandbox/test_idle_sandbox_reaper.py`)

Runs inside the agent image (openhands is not importable on the Mac), repo
convention (fake docker objects, no pytest-asyncio). Covers: paused reaped only
after the idle window; running never reaped + clock cleared; non-agent-server
ignored; exited/created stubs reapable; `remove` failure captured (no raise) +
healthy peer still reaped; `containers.list` failure → top-level error (no
raise); `first_seen` pruned for vanished containers; env resolver
defaults/overrides/garbage-fallback. Core paths were also exercised live in the
v41 image via the functional smoke above.

## 6. Constraints honored

- **No backend Python edited on the Mac live tree** (AGENTS.md rule 1): all
  changes are in the `.pockethands-patches/v0/` overlay (the sanctioned source).
- **No `.ralph/prd.md` / `.ralph/config.json` edits.**
- **Branch-divergence check** confirmed `app.py` was byte-identical Mac↔live↔WSL
  before the change, so the incremental COPY reverts nothing from v28–v40.
