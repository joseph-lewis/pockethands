# GATE5 — No Sandbox Leak

**Date:** 2026-06-02
**Task:** `GATE5_NO_SANDBOX_LEAK` — After the 3 clean iters (GATE4), host has ≤ (baseline+1) `oh-agent-server-*` containers (runner reuses ONE conversation/sandbox or cleans up). Verify with `docker ps` count.
**PRD gate:** §6 GATE 5 — *"the host must have ≤ (baseline + 1) `oh-agent-server-*` containers (i.e. the runner reuses ONE conversation/sandbox across iters, or cleans up). Verify with `docker ps --filter name=agent-server | wc -l`."*
**Result:** ✅ **GATE5_RESULT=PASS** — host is at the historical baseline (0 running / 0 paused sandboxes); GATE4 added net zero containers.

---

## 1. Verification — the PRD's exact command

Run on the WSL host (`mvrassist-com`, 100.74.102.102) inside `Ubuntu-24.04`, user `claude`, post-GATE4:

```
$ docker ps --filter name=agent-server | wc -l
1            # header line only → 0 RUNNING agent-server containers
$ docker ps --filter name=agent-server -q | wc -l
0            # 0 running
$ docker ps -a --filter name=agent-server --filter status=paused -q | wc -l
0            # 0 paused
```

**Running sandboxes = 0. Paused sandboxes = 0.** The §2.1 leak signature (paused-but-never-`rm`'d sandboxes accumulating — historically 40, exhausting memory to 557 MiB free) is **absent**.

## 2. All-states inventory (`docker ps -a`)

```
$ for c in $(docker ps -a --filter name=agent-server -q); do \
    docker inspect -f "{{.Name}} created={{.Created}} state={{.State.Status}}" $c; done

/oh-agent-server-7mPriCScCRiEZ40kGRdmb0  created=2026-05-31T15:49:37Z  state=created
/oh-agent-server-6bzNr34C4oK3U1wus5xCGU  created=2026-05-31T15:48:39Z  state=created
/oh-agent-server-3oB94lWukaXZvCJLfV1NDr  created=2026-05-19T07:24:51Z  state=exited
```

All 3 are **pre-existing baseline containers, NOT GATE4 leaks**:

- Two in `created` state (booted spec, never started → ~0 memory), timestamped **2026-05-31** — before the ralph branch `ralph/20260602-022051` even began (2026-06-02 02:21).
- One `exited` from **2026-05-19** (14-day-old dead container).
- This is the **exact same baseline of 3** that `iter-001`/`T0_HOST_REACHABLE` documented on 2026-06-02 02:30 ("3 stopped agent-server containers, 0 paused").

**GATE4's sandbox** (`oh-agent-server-6vCZrOgbwJPGSPwqQJ5T5k`, per the iter-006 GATE4 journal entry) was created during the run, reused across all 3 iters, and `docker rm -f`'d at the end — **it is absent from this list**, confirming GATE4 left zero residue.

## 3. Memory headroom

```
$ free -h | grep -i mem
Mem:   30Gi total   11Gi used   13Gi free   178Mi shared   6.1Gi buff/cache   19Gi available
```

**19 GiB available** of 30 GiB — no memory pressure, the opposite of the §2.1 pre-fix state (557 MiB free under 40 stale containers).

## 4. Pass arithmetic

| Metric | Value | GATE5 criterion | Verdict |
|---|---|---|---|
| Running `oh-agent-server-*` (PRD verify cmd) | **0** | ≤ baseline+1 | ✅ |
| Paused `oh-agent-server-*` | **0** | (no accumulation) | ✅ |
| All-states delta added by GATE4 | **+0** (created 1, removed 1) | ≤ +1 | ✅ |
| All-states total | **3** (= documented baseline) | = baseline, not baseline+leak | ✅ |
| Memory available | **19 GiB** | headroom | ✅ |

GATE4 reused ONE conversation/sandbox across its 3 clean iters and cleaned it up, so the runner contributed **net zero** new containers. The host sits exactly at its historical baseline. The gate passes under every reasonable reading — the PRD's running-container count (0), the paused count (0), and the delta-from-baseline (+0).

## 5. Connection / methodology

- Host reached over Tailscale (ran `Tailscale up` first per the [2026-06-02 02:30] guardrail; `mvrassist-com` showed online, public `oh.jeltechsolutions.com/api/health` = 200 throughout).
- Commands shipped via `sshpass … ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "…"'` per PRD §8.
- **Read-only verification** — created 0 sandboxes, removed 0 containers, touched no backend code (AGENTS.md rule 1 respected). Nothing on the host was mutated.

## 6. Note on the side task

The 2 stale `created`-state stubs (2026-05-31) and 1 `exited` stub (2026-05-19) are harmless to this gate (0 memory, 0 running) but illustrate exactly why `SIDE_IDLE_SANDBOX_REAPER` (next tracker item) exists: OpenHands has no automatic reaper, so non-running stubs linger. They are below the GATE5 threshold and are left untouched here (verification-only scope); the reaper task addresses the general case.
