---
tags: [project-doc, openhandapp, openhands, sandbox, warm-pool, pre-pull, isolation, perf, ops, deferred]
date: 2026-06-06
status: deferred
audience: operators, backend
supersedes: none
---

# Warm Sandbox Pool + Image Pre-pull — DESIGN NOTE & DEFERRAL

> **Status: DEFERRED (by design).** This is the "design note + defer" deliverable that
> the *Finish-the-Polish* PRD (`.ralph/prd.md`) calls for in **T-P5 / G4 / N4** when the
> warm pool cannot be shipped from the current change-set without risking per-user
> isolation. It is the **lowest-priority, explicitly-optional** item of that PRD and the
> user-facing cold-start UX it would have accelerated **already ships** (see §1).
>
> Nothing in this note changes runtime behaviour. It records *why* the pool is deferred,
> *what* a safe design would look like, and *what* the airtight isolation gate must prove
> before any future PRD ships it.

**Cross-links**

- Spec: *PocketHands — "Finish the Polish" PRD* — `.ralph/prd.md` §1C, §2 (G4/N4), §3 (T-P5), §5 (Risks).
- Closest sibling (a SHIPPED server-side sandbox lifecycle feature): [`IDLE_SANDBOX_REAPER.md`](IDLE_SANDBOX_REAPER.md).
- Already-shipped client-side cold-start UX this would *not* replace:
  `lib/features/conversations/new_chat/sandbox_warmup_controller.dart`.
- Where the server code would live (AGENTS.md rule 1 — backend Python lives only in the
  overlay): `.pockethands-patches/v0/openhands/app_server/sandbox/` — **an overlay that is
  NOT part of this Flutter client repo** (see §2).

---

## 1. What already ships (so this is genuinely optional)

The user-facing cold-start pain is already mitigated **client-side**, with no pool:

- `SandboxWarmupController` (Issue 8, batch 2026-06-04) mints the conversation UUID
  client-side, opens the **real** `ChatScreen` immediately, and warms the sandbox in the
  **background**. The composer is usable right away (type / voice / attach); only the
  **first send** is held until `SandboxWarmupPhase.ready`, then flushed.
- Net effect: the user perceives an instant chat open and types *while* the sandbox boots.
  The remaining cold-start cost is hidden behind their first few keystrokes.

A warm **pool** (spare sandboxes pre-booted **before** a chat is even opened, plus
image pre-pull / warm caches) would only shave the residual boot latency that the
optimistic flow already overlaps with typing. Per PRD §1C this is **pure server-side
cold-start optimization** and **the shipped UX does not depend on it** — hence "optional,
lowest priority."

---

## 2. Why it is deferred (not built now)

Three independent reasons, any one sufficient:

1. **The server code is out of this repo's reach.** All OpenHands backend Python lives in
   the deploy overlay `.pockethands-patches/v0/` (AGENTS.md rule 1; see
   `docs/RALPH_ON_POCKETHANDS.md` — *"All server-side work lives in
   `.pockethands-patches/v0/`"*, and `IDLE_SANDBOX_REAPER.md` lines 27-28). That overlay
   is **not present in this Flutter client repository** — the pool's implementation
   (`docker_sandbox_service.py` and friends) cannot be edited, built, or tested from here.
   A server-side change of this size belongs to a server-overlay PRD, not a client task.

2. **Isolation cannot be proven airtight within this task's budget.** PRD T-P5 / guardrail
   2 / Risk-row-1 make the bar explicit: a pooled container is generic/empty until
   claimed, and on claim it MUST be **bound to exactly one `github:<id>` and never reused
   across users** — *"if binding can't be made airtight, DO NOT ship; write a design note
   and defer."* A pre-booted-then-handed-off container is precisely the shape that has
   historically leaked identity (env, mounted creds, cached tokens, agent state). Proving
   "never serves another user" needs a red-on-leak integration test against the real
   Docker sandbox lifecycle — infrastructure that does not exist in this client repo.

3. **N4 authorises the defer.** *"The warm-pool is OPTIONAL — if it can't be done without
   isolation risk in its task budget, ship a design note + defer rather than compromise
   isolation."* Both preconditions hold, so this note is the correct deliverable and the
   isolation guarantee is **never** traded for speed.

---

## 3. Proposed design (for the future server-overlay PRD that picks this up)

This section is the actual *design note* so the future implementer starts from a concrete,
isolation-safe shape rather than a blank page. It deliberately mirrors the reaper's
fail-safe, injectable-probe style (`IDLE_SANDBOX_REAPER.md`).

### 3.1 Flag, dark by default

- Env flag, OFF by default: `OH_SANDBOX_POOL_ENABLED` (mirrors
  `OH_SANDBOX_REAPER_ENABLED`). Pool size `OH_SANDBOX_POOL_SIZE` (default `0`/`2`).
- **Flag-off invariant (testable, byte-for-byte):** with the flag unset, `start_sandbox`
  / `resume_sandbox` take the *exact existing code path* — no pool lookup, no pre-boot, no
  behavioural delta. This is the first acceptance test (PRD T-P5 verify (b)).

### 3.2 Generic-until-claimed pool members

- A pool member is booted **without any user identity**: no user JWT, no
  per-user env, no per-user bind mounts, no token material. It is an anonymous, empty
  image-warm container only.
- The pool is a small FIFO of these generic members, refilled by a background task on the
  same interval cadence as the reaper (default `300s`), capped at `OH_SANDBOX_POOL_SIZE`.

### 3.3 Owner-bind on claim (the safety crux)

On `start_sandbox(user_id)`:

1. Pop a generic member from the pool (or fall through to cold-create on miss — §3.4).
2. **Atomically stamp ownership**: set an immutable `owner = github:<id>` label on the
   container, inject the user's identity/env/mounts *only now*, and record the binding in
   the sandbox registry. The stamp is **write-once**: a container that already has an
   `owner` label can never be returned to the pool and can never be claimed by a second
   user. Any attempt is a hard error + alert (fail-closed).
3. A claimed container is **never recycled** back into the generic pool. When the user is
   done it follows the normal lifecycle (pause/reap) and is **deleted**, never re-handed.

### 3.4 Exhaustion → cold create (no starvation)

- Empty pool ⇒ fall back to the **current** cold-create path transparently. The pool is a
  best-effort accelerator, never a gate (PRD T-P5 verify (c)).

### 3.5 Image pre-pull / warm caches

- A separate, identity-free concern: pre-`docker pull` the agent-server image and warm any
  read-only layer caches on host start / on a timer. This is safe independent of the pool
  (no user data involved) and could ship *first*, on its own, as the low-risk half.

---

## 4. The isolation gate that MUST pass before this ships

A future server-overlay PRD may ONLY ship the pool when **all** of these go green
(verbatim from PRD T-P5 verify + guardrail 2):

- **(a) Owner-bind / no cross-user reuse.** A claimed pool container is bound to exactly
  one `github:<id>` and a red-on-leak test proves a second user is **never** served that
  container (claim → bind → assert second claim hard-errors / cold-creates instead).
- **(b) Flag-off = current behaviour, byte-for-byte.** With `OH_SANDBOX_POOL_ENABLED`
  unset, the start/resume path is identical to today (golden-path test).
- **(c) Exhaustion falls back to cold create.** Empty pool ⇒ current cold path, no error,
  no starvation.
- **No generic→claimed→generic recycling.** A container that ever held an owner label can
  never re-enter the pool.

If (a) cannot be made airtight, **do not ship** — extend this deferral instead.

---

## 5. Decision

**Deferred.** The optional warm pool is not shipped in this PRD: its code lives in a
server overlay outside this client repo, its airtight-isolation gate cannot be proven from
here, and the cold-start UX it would marginally improve already ships. This satisfies the
T-P5 / N4 "design note + defer" path. The work is recorded here, fully specified, for a
future dedicated server-overlay PRD that can implement §3 and pass the §4 gate without
compromising per-user isolation (AGENTS.md rule 3).
