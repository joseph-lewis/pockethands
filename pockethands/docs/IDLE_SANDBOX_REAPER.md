---
tags: [project-doc, openhandapp, openhands, sandbox, reaper, ttl, isolation, ops]
date: 2026-06-02
status: implemented
audience: operators, backend
---

# Idle-Sandbox Reaper (TTL cleanup, history-preserving)

A background task on the OpenHands app-server that **removes** (`docker rm`) per-user
agent-server sandbox containers once they have been **idle longer than a configurable
TTL (default 30 minutes)** — without ever touching the conversation, its chat history,
or the user's ability to re-open and resume that conversation later (which spins up a
**fresh** sandbox on demand).

This is the dedicated, correctly-scoped reaper. It closes the gap that let **40 stale
paused containers** accumulate on the WSL host on 2026-06-01 and exhaust memory
(557 MiB free of 30 GiB), the secondary cause of the Ralph/app 502 incident.

**Cross-links**

- Spec: PocketHands Idle-Sandbox Reaper PRD — `.ralph/prd.md`
  (*PocketHands / GoCode — Idle-Sandbox Reaper (TTL cleanup, history-preserving)*).
- Operator runbook: [`POCKETHANDS_DEPLOY_RUNBOOK.md`](POCKETHANDS_DEPLOY_RUNBOOK.md)
  → *Troubleshooting → Stale paused agent-server sandboxes piling up* (the manual
  cleanup command + deploy step that turns this reaper on).
- Implementation: `.pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py`
  (PRD overlay, AGENTS.md rule 1 — backend Python lives only in `.pockethands-patches/v0/`).
- Tests: `.pockethands-patches/v0/tests/sandbox/test_sandbox_reaper*.py`.

---

## 1. Why a reaper (and not just the pauser)

There were already two lifecycle pieces before this work, and **neither deletes idle
containers on a timer**:

- A **count-based pauser** — `pause_old_sandboxes(max_num_sandboxes)`
  (`docker_sandbox_service.py`, default keep-5). It runs on every
  `start_sandbox` / `resume_sandbox`, not on a timer, and only **pauses** the oldest
  *running* sandboxes down to N. It never deletes, and once a container is paused it is
  no longer `RUNNING`, so the pauser then **ignores it** — paused leftovers accumulate
  indefinitely (we observed containers paused 3+ days).
- `delete_sandbox` was only ever called on **explicit conversation archival**, never by
  age/idle.

So the only missing piece was a **time/idle-based reaper that DELETES** idle containers.
The reaper is a **separate concern** from the pauser and the two **coexist**: the pauser
keeps the live working set small; the reaper removes the long-idle leftovers the pauser
leaves behind.

---

## 2. TTL semantics

A sandbox is reaped **iff** its **idle age ≥ TTL** (default `1800s` = 30 min) **AND** it
is **not actively executing** an agent turn. Both conditions are required; the decision
is fail-safe (any ambiguity → keep). The core decision lives in `should_reap(...)`:

| Condition                                   | Result |
| ------------------------------------------- | ------ |
| `ttl <= 0` (disabled / misconfigured, §4.5) | keep   |
| `idle_age is None` (unresolvable, §4.2)     | keep   |
| `execution_status == running` (§4.3)        | keep — regardless of age |
| `idle_age < ttl`                            | keep — not idle long enough |
| `idle_age >= ttl` and not executing         | **reap** |

The reaper task wakes every `interval` seconds (default `300s` = 5 min). Each pass runs
one `reaper_tick`: enumerate → decide → delete → log.

---

## 3. Idle determination (§4.2 precedence)

`SandboxInfo` has `created_at` but **no** `updated_at` / `last_active`, so idle age must
be derived. `sandbox_idle_age_seconds(sandbox, *, last_event_ts=None, now=None)` resolves
it by this precedence — **first available wins**:

1. **Conversation last-event timestamp** — the most accurate signal. The latest persisted
   event's timestamp from the events store (the same store the events GET reads).
   `idle_age = now - last_event_ts`. Reflects REAL activity (an agent silent 40 min is
   idle even if the container says "running").
2. **Docker container state timestamp** — fallback when no event resolves:
   `State.FinishedAt` (paused/exited) or `State.StartedAt`, carried onto the sandbox as a
   duck-typed `docker_state_ts` attribute after a `docker inspect`.
3. **`created_at`** — last-resort fallback (the only timestamp on `SandboxInfo`).

If none resolve, idle age is `None` → the sandbox is **never** reaped (fail-safe).

### 3a. Never reap an actively-executing sandbox (§4.3)

In addition to the last-event recency in §4.2 #1, there is an explicit guard: if the
conversation reports an in-flight turn (`execution_status == running`), the sandbox is
**skipped regardless of container age**. This prevents reaping a slow-but-still-working
build. The per-sandbox activity signals (`last_event_ts` + `execution_status`) come from
an injectable `activity_probe`; the real probe (events-store read + execution status) is
wired separately so the loop stays unit-testable with a fake.

---

## 4. The history-preservation guarantee (§4.4) — the core safety property

**Reaping a sandbox NEVER deletes the conversation or its chat history.**

`delete_sandbox` does: `container.stop()` → `container.remove()` → removes the
**workspace volume** `openhands-workspace-<id>`. That volume holds only the sandbox's
**working files** (the checked-out repo copy, etc.) — ephemeral per-sandbox state. A
resumed conversation re-clones / re-initializes its workspace on the fresh sandbox, so
removing it is fine.

The **conversation events / chat history** live in the **per-user conversations dir on
the filesystem — NOT in the workspace volume** — so they are **untouched** by
`delete_sandbox`. Consequences:

- Re-opening an hours- or weeks-old reaped conversation still works: `resume_sandbox`
  starts a **brand-new** sandbox container on demand and the conversation continues.
- This is verified by a regression test (PRD T5,
  `test_sandbox_reaper_history_preservation.py`): after reaping, the persisted events are
  still readable AND a resume path starts a NEW sandbox rather than requiring the old one.

> If any code path were ever found storing history *inside* the workspace volume, that
> would be a blocker (delete would lose history). Per the current architecture it does
> not.

---

## 5. Config (env, safe defaults — §4.5)

All read once at startup with safe fallbacks. Env var names match PRD §4.5:

| Env var | Default | Meaning |
| --- | --- | --- |
| `OPENHANDS_SANDBOX_REAPER_ENABLED`      | `true`        | Master on/off for the reaper task. `false` → task not started → byte-for-byte current behavior. |
| `OPENHANDS_SANDBOX_REAPER_IDLE_TTL_SEC` | `1800` (30 m) | Idle age past which a sandbox is reaped. A non-positive value **disables** reaping with a warning rather than reaping everything. |
| `OPENHANDS_SANDBOX_REAPER_INTERVAL_SEC` | `300` (5 m)   | How often the reaper task wakes. A non-positive value falls back to the default with a warning. |

The task is started in the app-server lifespan (next to the other background tasks) only
when `enabled` **and** `ttl > 0` (`should_start_reaper` / `maybe_start_reaper_task`).

> **Note — two reapers, two env namespaces.** An earlier, **dark-by-default**
> docker-status side-reaper (`idle_sandbox_reaper.py`, env `OH_SANDBOX_REAPER_*`, default
> `OH_SANDBOX_REAPER_ENABLED=0`) shipped for the OPENHANDS_AGENT_WEDGE PRD and is left
> deployed but untouched. **This** PRD's reaper is `sandbox_reaper.py` with the
> `OPENHANDS_SANDBOX_REAPER_*` namespace above; per PRD §8 the older side-reaper becomes
> redundant once this one ships. Use the `OPENHANDS_SANDBOX_REAPER_*` vars in this table.

---

## 6. Per-user isolation (§4.6 / AGENTS.md rule 3)

**Per-user isolation is non-negotiable** (AGENTS.md rule 3): two users on the same
OpenHands server must never see — or here, never have reaped — each other's sandboxes.
The reaper inherits isolation **by construction**: both enumeration (`search_sandboxes`)
and deletion (`delete_sandbox`) go through the existing **per-user-scoped** sandbox
service, so a tick scoped to user A only ever sees and deletes user A's sandboxes. A
regression test (PRD T6, `test_sandbox_reaper_per_user_isolation.py`) asserts that a
reaper tick scoped to user A never calls `delete_sandbox` on user B's sandbox.

---

## 7. The reaper tick (observability)

Each pass logs one greppable summary line, mirroring the existing
`reconciler_tick_summary` style:

```
reaper_tick: scanned=N idle=M reaped=K kept_active=J errors=E
```

- `scanned` — sandboxes seen this pass.
- `idle` — seen idle past the TTL (the §4.2 threshold), **before** the §4.3 active guard.
- `reaped` — `delete_sandbox` succeeded.
- `kept_active` — idle past TTL but kept because a turn was in flight (§4.3 guard fired).
- `errors` — a probe or `delete_sandbox` **raised**; counted and the tick moves on.

Safety / concurrency (§4.6):

- **No-raise per sandbox:** one bad probe or delete never aborts the sweep, and a bad
  tick never crashes the server event loop (the loop logs and continues).
- A `delete_sandbox` returning `False` (already gone / NotFound / not prefix-owned) is
  **benign** — counted as neither reaped nor error.
- The reaper holds **no global lock**; it tolerates a sandbox disappearing mid-tick, and
  the §4.3 active-execution guard plus `delete_sandbox`'s NotFound tolerance cover the
  mid-resume race.

---

## 8. Rollback

Fully additive and env-gated. To disable: set
`OPENHANDS_SANDBOX_REAPER_ENABLED=false` and restart — the task is not started, giving
byte-for-byte current behavior. No data migration. Standard image rollback (redeploy the
previous `:patches-vN` tag) per [`POCKETHANDS_DEPLOY_RUNBOOK.md`](POCKETHANDS_DEPLOY_RUNBOOK.md).

---

## 9. Relationship to other work

- This is the dedicated, correctly-scoped version of the `SIDE_IDLE_SANDBOX_REAPER` task
  noted in the OPENHANDS_AGENT_WEDGE PRD §7. Once this ships, that side-task (the
  dark-by-default `idle_sandbox_reaper.py`) is redundant.
- Independent of the count-based **pauser** (`pause_old_sandboxes`) — the two coexist
  (see §1) and of the Oracle/Worker split and Oracle Prime (model-tier features; this is
  sandbox lifecycle). Deploying the reaper first keeps the host healthy for those
  features' live-verify steps.
