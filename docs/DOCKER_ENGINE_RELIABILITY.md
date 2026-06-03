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

## Status

- ✅ Root cause identified + documented.
- ✅ Native-dockerd feasibility confirmed (systemd + passwordless sudo present).
- ⏸ Blocked on a one-time Docker Desktop restart (human) before the migration
  can proceed without rebuilding the whole image chain.
- ⏸ Mac Ralph paused on T7 until the server is back.

## Key facts

- Live URL: `https://oh.jeltechsolutions.com` (502 while engine down).
- WSL: `wsl -d Ubuntu-24.04 --user claude` via `MVRAdmin@100.74.102.102`.
- Unit: `openhands-app` (user systemd), image `POCKETHANDS_IMAGE` in
  `/home/claude/openhands-app.env`.
- Build context: `/home/claude/openhands-build/current/` (Dockerfile.v39..v42).
