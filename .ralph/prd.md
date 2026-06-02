---
tags: [project-doc, openhandapp, gocode, openhands, sandbox, reaper, isolation, scaling, prd]
date: 2026-06-02
status: planned
priority: P1
---

# PocketHands / GoCode — Idle-Sandbox Reaper (TTL cleanup, history-preserving) (PRD)

## 1. Summary

Add a **time-based idle-sandbox reaper** to the WSL OpenHands app-server: a
background task that **removes** (`docker rm`) per-user agent-server sandbox
containers that have been **idle longer than a configurable TTL (default 30
minutes)** — WITHOUT touching the conversation, its chat history, or the user's
ability to re-open and resume that conversation later (which spins up a FRESH
sandbox on demand).

This closes the gap that let **40 stale paused containers** accumulate on the
host on 2026-06-01 and exhaust memory (557 MiB free of 30 GiB), which was the
secondary cause of the Ralph/app 502 incident.

## 2. The exact current behavior (verified in server source 2026-06-02)

> Read this before changing anything — there IS partial lifecycle management
> today, just not the kind we need.

- **A count-based PAUSER exists, a time-based REAPER does not.**
  `openhands/app_server/sandbox/docker_sandbox_service.py` has
  `pause_old_sandboxes(max_num_sandboxes)`. Default `max_num_sandboxes = 5`.
  It runs **on every `start_sandbox` / `resume_sandbox`** (line 446 / 623),
  NOT on a timer. Logic: if more than `N` sandboxes are **RUNNING**, **pause**
  the oldest until only `N` remain.
- **It pauses; it never deletes.** A paused container still holds its memory +
  disk footprint AND its workspace volume. Because paused containers are not
  `RUNNING`, `pause_old_sandboxes` then **ignores them** — so they accumulate
  indefinitely (we observed containers paused for **3+ days**).
- **`delete_sandbox` is only called on explicit conversation archival**
  (`app_conversation_router.py:771`), never automatically by age/idle.
- **`SandboxInfo` has `created_at` but NO `updated_at` / `last_active`**
  (`sandbox/sandbox_models.py`), so "how long has this been idle" is NOT
  directly available from the sandbox model — the reaper must derive it (see
  §4.2).
- **History is already separate from the sandbox.** Conversation events /
  transcripts persist on the filesystem under the per-user conversations dir,
  independent of the container. Resuming a conversation calls `resume_sandbox`,
  and if the container is gone a fresh one is started. So removing an idle
  sandbox does NOT lose chat history, and re-opening a week-old chat already
  works + launches a new sandbox.

**Conclusion:** the ONLY missing piece is a TTL reaper that DELETES idle
containers (and is careful about what "delete" removes — see §4.4). Everything
else the user wants (history preserved, old chats resumable on a fresh sandbox)
already works.

## 3. Goal / desired behavior (the user's spec)

1. Idle agent-server sandbox containers are **removed** after a configurable
   idle TTL (**default 30 minutes**), incrementally and automatically.
2. **Never** remove the conversation or its chat history — only the booted
   sandbox session for it.
3. Re-opening / re-running a conversation that's hours or weeks old MUST still
   work and pick up where it left off, launching a **new** sandbox container
   on demand (already true; the reaper must not break it).
4. Active sandboxes (currently running an agent turn / recently active) are
   NEVER reaped — only genuinely idle ones.
5. Per-user scoped: the reaper only ever acts on the calling/owning user's
   sandboxes; it never crosses users (AGENTS.md rule 3).

## 4. Design

### 4.1 A periodic background reaper task (app-server lifespan)

Add a background asyncio task started at app-server startup (FastAPI lifespan /
the same place other background tasks like the MCP `background_reconciler` are
started). It wakes every `reaper_interval_sec` (default 300s = 5 min) and:

1. Enumerates ALL sandbox containers (RUNNING + PAUSED) via the sandbox
   service's existing `search_sandboxes` page-iterator.
2. For each, computes **idle age** (§4.2). If `idle_age >= reaper_idle_ttl_sec`
   (default 1800s = 30 min) AND the sandbox is NOT actively executing an agent
   turn (§4.3), it calls `delete_sandbox(sandbox_id)` (§4.4).
3. Logs a one-line summary per tick:
   `reaper_tick: scanned=N idle=M reaped=K kept_active=J errors=E` (mirrors the
   existing `reconciler_tick_summary` log style so it's greppable).

This is a SEPARATE concern from `pause_old_sandboxes` (count-based). The reaper
is time/idle-based and DELETES. Both can coexist: pause keeps the live working
set small; reap removes the long-idle leftovers. (Optionally, once the reaper
ships, `pause_old_sandboxes` can pause idle ones it would otherwise leave
running — but that's not required for v1.)

### 4.2 Determining "idle age" (since SandboxInfo has no last_active)

Resolve idle age with this precedence (first available wins):
1. **Conversation last-event timestamp** — the most accurate signal. For the
   conversation bound to the sandbox, read the latest persisted event's
   timestamp from the events store (the same store the events GET reads). Idle
   age = `now - last_event_ts`. This reflects REAL activity (an agent that's
   been silent 40 min is idle even if the container says "running").
2. **Docker container state timestamp** — fallback when no events resolve: use
   the container's `State.FinishedAt` (for paused/exited) or `State.StartedAt`,
   via `docker inspect`, as a coarse idle proxy.
3. **`created_at`** — last-resort fallback (the only field on `SandboxInfo`).

Implement this as a small helper `sandbox_idle_age_seconds(sandbox)` so the
reaper logic is testable with injected timestamps (no real Docker needed).

### 4.3 Never reap an ACTIVELY-executing sandbox

A sandbox whose conversation `execution_status == running` AND whose last event
is within `reaper_idle_ttl_sec` MUST NOT be reaped — that's a live agent turn
(possibly a long build). The idle check in §4.2 (last-event recency) already
covers this, but add an explicit guard: if the conversation reports an in-flight
turn, skip regardless of container age. This prevents reaping a slow-but-working
build.

### 4.4 What `delete_sandbox` removes — and the history guarantee

`delete_sandbox` (verified) does: `container.stop()` → `container.remove()` →
removes the **workspace volume** `openhands-workspace-<id>`. Critically:

- The **workspace volume** is the sandbox's working files (the checked-out repo
  copy etc.) — ephemeral per-sandbox state. Removing it is fine: a resumed
  conversation re-clones/re-initializes its workspace on the fresh sandbox.
- The **conversation events / chat history** live in the per-user conversations
  dir (NOT in the workspace volume), so they are **untouched** by
  `delete_sandbox`. This is the core safety property: **reaping a sandbox never
  deletes the chat or its history.**

The PRD MUST add a test that asserts: after reaping a sandbox, the
conversation's persisted events are still readable AND a subsequent resume
starts a NEW sandbox and replays/continues the conversation. If any code path
were found to store history INSIDE the workspace volume, that is a blocker and
must be surfaced (it would mean delete loses history) — but per current
architecture it does not.

### 4.5 Config (env + settings, with safe defaults)

| Key | Default | Meaning |
|---|---|---|
| `OPENHANDS_SANDBOX_REAPER_ENABLED` | `true` | Master on/off for the reaper task. |
| `OPENHANDS_SANDBOX_REAPER_IDLE_TTL_SEC` | `1800` (30 min) | Idle age past which a sandbox is reaped. |
| `OPENHANDS_SANDBOX_REAPER_INTERVAL_SEC` | `300` (5 min) | How often the reaper task wakes. |

All read once at startup with safe fallbacks. `enabled=false` → the task is not
started (byte-for-byte current behavior). A misconfigured TTL (≤0) disables
reaping with a warning rather than reaping everything.

### 4.6 Concurrency / safety

- The reaper holds no global lock; it acts per-sandbox and tolerates a sandbox
  disappearing mid-tick (`delete_sandbox` already returns False on NotFound).
- It must NOT reap a sandbox that another request is mid-resume on — the
  execution-status / last-event recency guard (§4.3) covers the common race;
  `delete_sandbox`'s NotFound tolerance covers the rest.
- Per-user isolation: enumeration + deletion go through the existing
  per-user-scoped sandbox service, so the reaper acts only within the user
  scope the service exposes (multi-user-safe by construction — assert in a test
  that user A's reaper tick never touches user B's sandbox).

## 5. Tasks (each independently verifiable)

> Backend Python edits ONLY in `.pockethands-patches/v0/...` (AGENTS.md rule 1).
> Verify with `python3 -m py_compile` + the patch's pytest. NEVER edit backend
> Python on the Mac outside the overlay. Pure-logic + unit tasks (unattended)
> first; deploy/live-verify (human-credential) last.

- [ ] T1 — Idle-age helper (pure logic + unit tests). Add
  `sandbox_idle_age_seconds(sandbox, *, last_event_ts=None, now=None)` (and a
  small resolver for the §4.2 precedence) in an overlay module under
  `.pockethands-patches/v0/openhands/app_server/sandbox/` (alongside upstream,
  not overriding it, unless the reaper is cleanly addable to the service). **Done
  when:** unit tests cover all three precedence branches (event ts → docker
  state ts → created_at) with injected timestamps; `py_compile` + pytest pass.

- [ ] T2 — Reaper decision function (pure logic + unit tests). Add
  `should_reap(sandbox, idle_age, *, ttl, execution_status)` returning bool,
  encoding §4.2/§4.3 (reap iff idle_age ≥ ttl AND not actively executing).
  **Done when:** tests cover: idle past TTL → reap; idle under TTL → keep;
  execution_status running → keep regardless of age; ttl ≤ 0 → never reap.
  `py_compile` + pytest.

- [ ] T3 — Reaper loop task (logic + unit test with a fake service/clock). Add
  the periodic task: enumerate via the sandbox service page-iterator, apply
  `should_reap`, call `delete_sandbox` on winners, emit the
  `reaper_tick: scanned=… idle=… reaped=… kept_active=… errors=…` log. Inject
  the service + clock + sleep so the loop is testable without Docker or real
  time. **Done when:** a unit test with a fake service (mix of fresh / idle /
  actively-running sandboxes) asserts ONLY the idle, non-active ones get
  `delete_sandbox`, the tick summary counts are correct, and a `delete_sandbox`
  raising is counted as an error without aborting the tick. `py_compile`+pytest.

- [ ] T4 — Config wiring + lifespan start (logic + unit test). Read the §4.5 env
  vars at startup; start the task only when `enabled` and `ttl > 0`. Wire into
  the app-server lifespan next to the existing background tasks. **Done when:** a
  test asserts the task is started with enabled+valid ttl, NOT started when
  disabled or ttl≤0 (with a warning), and the interval/ttl are honored.
  `py_compile` + pytest.

- [ ] T5 — History-preservation regression test (pytest — THE core safety
  gate). Prove that reaping a sandbox does NOT lose conversation history:
  create a conversation with persisted events, reap its sandbox via the reaper
  path, then assert the events are still readable from the events store AND a
  resume path would start a NEW sandbox (not require the old one). **Done when:**
  the test passes and explicitly documents that history lives outside the
  workspace volume that `delete_sandbox` removes (§4.4).

- [ ] T6 — Per-user isolation test (pytest). With two users each owning
  sandboxes, assert a reaper tick scoped to user A never calls `delete_sandbox`
  on user B's sandbox. **Done when:** the test passes and references AGENTS.md
  rule 3.

- [ ] T7 — Manual ops cleanup helper + docs (bash + doc, no server change).
  Document the immediate manual cleanup (`docker ps --filter
  name=agent-server --filter status=paused -q | xargs -r docker rm -f`) and add
  it to the deploy runbook's troubleshooting section so an operator can clear a
  backlog before the reaper is deployed. **Done when:** the runbook section
  exists; the command is verified read-safe (only removes agent-server
  containers).

- [ ] T8 — Docs. Write `pockethands/docs/IDLE_SANDBOX_REAPER.md` documenting the
  reaper (TTL semantics, idle determination, the history-preservation guarantee,
  config env vars, per-user isolation, relationship to the count-based pauser).
  **Done when:** the doc exists and cross-links this PRD + the deploy runbook.

- [ ] T9 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod
  access). Rebuild the overlay image per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5
  (new tag, never reuse), deploy, restart. Verify: (a) start a couple of
  conversations → sandboxes appear; (b) leave them idle > TTL (or set a short
  test TTL via env) → confirm the reaper logs a tick and the idle containers are
  GONE (`docker ps`); (c) re-open one of the reaped conversations → it resumes,
  history intact, a NEW sandbox container is launched; (d) confirm a
  currently-active build is NOT reaped mid-run. **Done when:** image deployed +
  running, reaper observed removing idle containers, history + resume verified,
  active-sandbox-not-reaped verified, report saved to `docs/test-reports/`. If
  prod access/JWT unavailable unattended, raise `user_blocking` + DEFER.

## 6. Acceptance criteria

- Idle agent-server sandboxes are automatically removed after the configurable
  idle TTL (default 30 min); active ones are never reaped.
- Reaping a sandbox NEVER deletes the conversation or its chat history (T5).
- Re-opening a reaped (hours/weeks-old) conversation resumes it and launches a
  fresh sandbox (verified T9c).
- Per-user isolation preserved: the reaper never crosses users (T6).
- Configurable + safely disable-able via env; disabled = today's behavior.
- All unit/pytest tests green; backend edits confined to `.pockethands-patches/v0/`.

## 7. Rollback

Fully additive + env-gated. To disable: set
`OPENHANDS_SANDBOX_REAPER_ENABLED=false` and restart (the task isn't started →
byte-for-byte current behavior). No data migration. Standard image rollback
(redeploy previous `:patches-vN` tag) per the runbook.

## 8. Relationship to other work

- This is the dedicated, correctly-scoped version of the `SIDE_IDLE_SANDBOX_REAPER`
  task noted in `OPENHANDS_AGENT_WEDGE_FIRST_TURN_PRD_2026-06-01.md` §7. Once
  this ships, that side-task is redundant — remove/skip it there.
- Independent of the Oracle/Worker split and Oracle Prime (those are model-tier
  features; this is sandbox lifecycle). No ordering dependency between them,
  though deploying the reaper first keeps the host healthy for the others'
  live-verify steps.
