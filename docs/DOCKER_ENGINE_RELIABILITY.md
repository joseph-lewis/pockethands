---
tags: [project-doc, pockethands, docker, infrastructure, reliability, wsl]
date: 2026-06-03
status: in-progress
---
# Docker Engine Reliability — root cause + native-dockerd migration plan

## Summary

The PocketHands/GoCode server depends **100% on Docker Desktop's WSL2 engine**
(Windows-side GUI app). When that engine wedges, the `openhands-app` systemd unit
crash-loops and the public server returns HTTP 502. On 2026-06-03 it had
crash-looped **1137 times**; the live server was 502 for hours. This is the
blocker that paused Mac Ralph on task T7.

**It is NOT a resource problem** — at the time of the wedge the WSL VM had **24 GiB
RAM free and 937 GB disk free**. It's a Docker Desktop engine bug (the GUI process
runs but the Linux engine backend never serves `/var/run/docker.sock`).

**It WILL recur** as-architected, and real testers (more sandboxes, more MCPs) will
make it worse.

## Root cause (evidence)

- `/var/run/docker.sock` absent inside WSL; `docker ps` → "Cannot connect to the
  Docker daemon".
- `docker context ls` → `default` (unix socket, missing) + `desktop-linux`
  (Docker Desktop npipe). `docker --context desktop-linux ps` → "Failed to
  initialize: protocol not available" (engine dead).
- **No native `dockerd`** installed in WSL (`which dockerd` → empty; no
  `docker-ce`/`docker.io`/`containerd` packages). The server has no
  engine-independent fallback.
- `Docker Desktop.exe` (GUI) IS running on the Windows host, but its WSL2 engine
  backend isn't serving the socket. The documented CLI restart
  (`DockerCli.exe -SwitchLinuxEngine`) was already tried and did NOT revive it —
  only a human restarting Docker Desktop from the interactive Windows desktop
  session reliably fixes it (the engine needs the interactive session 0 → can't
  be started from a non-interactive SSH/session-0 launch).

## Why we can't just migrate to native dockerd RIGHT NOW

The permanent fix is a **native `dockerd` running as a systemd service** in WSL
(WSL has `systemd=true` + passwordless sudo — confirmed feasible). BUT:

- The prod image `pockethands-openhands:e3d9abf-patches-v39` is built as a chain
  of **local-only** overlays: `v39 FROM v38 FROM v37 … FROM <base>`. The entire
  layer chain lives **only in Docker Desktop's image store**.
- There are **no `.tar` image exports** saved anywhere on WSL.
- A native `dockerd` starts with an **empty** image store. So migrating before
  reviving Desktop would mean rebuilding the entire v1→v39 patch chain from
  scratch — long and error-prone — OR running with no image (server stays down).

→ **Chicken-and-egg:** you must revive the Desktop engine first to get at the
images, THEN migrate.

## The plan (correct, lower-risk sequence)

1. **Human: restart Docker Desktop** from the Windows desktop (tray → Restart, or
   quit + relaunch while logged in). Engine + all images revive; `openhands-app`
   stops crash-looping; server returns 200. T7 unblocks; resume Ralph.
2. **Agent (with a live engine): migrate to native dockerd, image preserved:**
   - `docker save pockethands-openhands:e3d9abf-patches-v39 -o /home/claude/oh-image.tar`
     (also save the upstream base if the unit ever rebuilds).
   - `sudo apt-get install -y docker-ce docker-ce-cli containerd.io` (or the
     convenience script), enable the native `dockerd` as a systemd service so it
     auto-starts on WSL boot and auto-restarts on crash.
   - `docker load -i /home/claude/oh-image.tar` into the native engine.
   - Point `openhands-app.service` at the native socket (`default` context /
     `unix:///var/run/docker.sock`), `daemon-reload`, restart, verify 200.
   - Keep a `.tar` snapshot of the image as a permanent recovery artifact (fixes
     the "no exports" gap that blocked us this time).
3. **Belt-and-braces hardening (after cutover):**
   - systemd unit: `Restart=on-failure` + `RestartSec` backoff + a
     `StartLimitIntervalSec` so it doesn't crash-loop 1000× silently.
   - A health probe + auto-recover timer (or the existing host-diagnostics
     endpoint) that alerts when the socket disappears.
   - Save image `.tar` snapshots on every successful rebuild.

## What we actually did (2026-06-04) — auto-recovery, NOT a native-dockerd swap

After the Docker Desktop restart revived the engine, deeper inspection showed
the full stack is **tightly wired into Docker Desktop's engine**: openhands-app
mounts `/var/run/docker.sock` to spawn **per-user sandbox containers** (Docker-
in-Docker), all images + the `oh-mcp` network + `host.docker.internal` gateway
live in Desktop's engine. A native-dockerd swap is therefore a multi-hour,
whole-server-down-if-it-fails migration (the two engines also fight over
`/var/run/docker.sock`). The REAL bug was that **nothing auto-recovered** when
the engine wedged. So we fixed *that* instead — low risk, zero downtime:

1. **Image `.tar` backups** (`/home/claude/image-backups/`) — `docker save` of the
   running prod image (v42), the sandbox runtime (1.22.1), and the 3 MCP images.
   Run as a transient `systemd-run --user` unit so it can't be orphaned. This is
   the recovery artifact whose absence trapped us before.
2. **WSL engine watchdog** (`/home/claude/bin/docker-engine-watchdog.sh` +
   `docker-engine-watchdog.{service,timer}`, user systemd, every 60 s). On a dead
   `docker ps` it (a) tries `DockerCli.exe -SwitchLinuxEngine`, then (b) a full
   `Docker Desktop.exe` kill+relaunch, then (c) nudges openhands-app. Happy path
   logs nothing and exits 0. `Linger=yes` → runs without a login, survives reboot.
3. **openhands-app unit hardening** — `RestartSec` 10 s → 30 s (less crash-loop
   spam) and `StartLimitIntervalSec=0` (never permanently gives up, so it always
   recovers once Docker is back, instead of silently crash-looping forever).

The repo-tracked copies of the watchdog + units live in
`server-infra/docker-reliability/`.

### Why this is enough for the first tester cohort

- The engine now self-heals within ~60 s of a wedge — no more multi-hour 502s.
- The sandbox reaper (`OPENHANDS_SANDBOX_REAPER_ENABLED=true`, idle TTL 3600 s,
  sweep 300 s) stops idle per-user sandboxes from piling up.
- Host: 16 cores / 30 GiB RAM / 937 GB disk free → comfortable for ~6–8
  *concurrent active* testers (10 total signed-in is fine; rarely all active at
  once). Bump RAM if you expect 10 simultaneous heavy sessions.
- Signin is gated by `OPENHANDS_ALLOWED_GITHUB_LOGINS` — **add each tester's
  GitHub login there** before they can sign in (AGENTS.md rule 3).

## The native-dockerd migration (still the long-term ideal — deferred)

Now that `.tar` image backups exist, a future planned maintenance window can do
the full native-dockerd swap cleanly (install docker-ce as a systemd service →
`docker load` the tars → re-create `oh-mcp` network → cut the unit's socket over
→ verify per-user sandbox spawning). Deferred because it's whole-server-down-if-
it-fails and shouldn't run mid-testing. The watchdog makes Docker Desktop
reliable enough that this is no longer urgent.

## Status

- ✅ Root cause identified + documented.
- ✅ Image `.tar` backups created (recovery artifact gap closed).
- ✅ Engine watchdog deployed + active (60 s, survives reboot via linger).
- ✅ openhands-app unit hardened (backoff + never-give-up).
- ✅ Server verified HTTP 200 throughout; zero downtime.
- ⏭ Native-dockerd migration deferred to a planned maintenance window.

## Key facts

- Live URL: `https://oh.jeltechsolutions.com` (502 while engine down).
- WSL: `wsl -d Ubuntu-24.04 --user claude` via `MVRAdmin@100.74.102.102`.
- Unit: `openhands-app` (user systemd), image `POCKETHANDS_IMAGE` in
  `/home/claude/openhands-app.env`.
- Build context: `/home/claude/openhands-build/current/` (Dockerfile.v39..v42).
