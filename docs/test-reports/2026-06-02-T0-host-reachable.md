# T0_HOST_REACHABLE — Evidence

- **Date:** 2026-06-02
- **Iter:** iter-001
- **Task:** T0_HOST_REACHABLE — confirm WSL host reachable, >5GiB free, run §7.1 paused-container cleanup, record before/after.

## Reachability

Initial probe FAILED: `ping 100.74.102.102` 100% loss, `ssh` timed out on port 22.
Root cause: **Tailscale on this Mac was stopped** (`Tailscale status` → "Tailscale is stopped").
Public server URL `https://oh.jeltechsolutions.com/api/health` returned **HTTP 200** throughout — only the
Tailscale management path (the `100.74.102.102` tailnet IP) was down.

Self-heal: ran `/Applications/Tailscale.app/Contents/MacOS/Tailscale up`. Host `mvrassist-com`
(100.74.102.102) came online (ping 0% loss). SSH then succeeded:

```
sshpass -p <wsl_password> ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "..."'
# -> SSH_OK
```

## Memory (`free -h`)

BEFORE and AFTER (identical — no leak in flight):

```
               total        used        free      shared  buff/cache   available
Mem:            30Gi        10Gi        15Gi       179Mi       4.5Gi        19Gi
Swap:          8.0Gi       1.5Gi       6.5Gi
```

**19 GiB available** — comfortably above the >5 GiB gate. The PRD's historical 40-orphaned-container /
557 MiB-free condition is NOT present.

## agent-server containers (§7.1 cleanup)

BEFORE: total 3, running 0, paused 0.
Cleanup run: `docker ps --filter name=agent-server --filter status=paused -q | xargs -r docker rm -f` (exit 0).
There were **0 paused** containers, so nothing was removed.
AFTER: total 3, running 0, paused 0. (The 3 are stopped/exited from prior sessions; no idle paused leak.)

## Verdict

Host reachable ✅, memory headroom ✅, §7.1 paused cleanup executed & recorded ✅. T0 complete.
Note for next iters: connectivity to the server depends on Tailscale being **up** on this Mac;
if a future iter sees `100.74.102.102` unreachable, run `Tailscale up` before halting.

## Exact `docker ps --filter name=agent-server | wc -l` (as task specifies)

This is the literal command the task asks to record. Note `docker ps` (no `-a`) counts only
RUNNING containers plus the `wc -l` header line:

```
BEFORE cleanup: docker ps --filter name=agent-server | wc -l  ->  1   (header only; 0 running)
AFTER  cleanup: docker ps --filter name=agent-server | wc -l  ->  1   (unchanged; 0 paused were removed)
```

For completeness, the `-a` (all states) view used above: `docker ps -a --filter name=agent-server -q | wc -l` -> 3
(3 stopped/exited containers, 0 running, 0 paused).
