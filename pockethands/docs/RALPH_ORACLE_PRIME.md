---
tags: [pockethands, gocode, ralph, oracle, oracle-prime, llm-profiles, isolation, model-split, spiral, switch-profile, wsl]
date: 2026-06-02
status: v1 — T11 doc for the Ralph Oracle Prime PRD
related:
  - ../../.ralph/prd.md                                       # the live PRD this doc documents
  - ../../docs/POCKETHANDS_RALPH_ORACLE_PRIME_PRD_2026-06-02.md  # the dated PRD snapshot
  - RALPH_ORACLE_WORKER_SPLIT.md                              # the Worker/Oracle split this builds on
  - RALPH_ON_POCKETHANDS.md                                   # /ralph onboarding README
  - POCKETHANDS_DEPLOY_RUNBOOK.md                             # §2.5 image rebuild (deploy)
  - ~/.cursor/skills/homer/ORACLE_PRIME.md                    # the Mac-side sibling (Homer)
---

# Ralph — Oracle Prime (mid-iteration model takeover) (GoCode / WSL)

> **Added 2026-06-02.** Oracle Prime is the **third model tier** on a GoCode
> user's server-side Ralph loop, layered on top of the already-shipped
> [Worker + Oracle split](RALPH_ORACLE_WORKER_SPLIT.md). Where the Oracle only
> *advises* between iterations, Oracle Prime **takes over and acts**: when the
> cheap Worker **spirals** — repeating the same doomed approach — a strong model
> steps in, surgically fixes the blocker inside the SAME per-user sandbox, then
> **hands control back** to the Worker. Fully backwards compatible: with nothing
> configured all three tiers are the user's single default model, and
> `oracle_prime.enabled=false` restores byte-for-byte pre-Prime behaviour.

This is the **server-side (WSL OpenHands) sibling** of the Mac-side
[Homer Oracle Prime](~/.cursor/skills/homer/ORACLE_PRIME.md) shipped the same
day. The two share a *concept* but differ hard in *mechanism* — see
[§ The Homer parallel](#the-homer-parallel). The full spec is
[`.ralph/prd.md`](../../.ralph/prd.md) (dated snapshot:
[`POCKETHANDS_RALPH_ORACLE_PRIME_PRD_2026-06-02.md`](../../docs/POCKETHANDS_RALPH_ORACLE_PRIME_PRD_2026-06-02.md)).

---

## The three-tier model

| Tier | When it runs | What it does | Default |
|---|---|---|---|
| **Worker** | Every iteration | Does the bulk coding (cheap/fast model). | = the user's active profile |
| **Oracle** | *Between* iterations, on an escalated question / hang | Answers questions & decides "task too big / defer" (advisory; **never writes code**). | = Worker |
| **Oracle Prime** | When the Worker **spirals** — at EITHER altitude (below) | **Takes over and acts**: same sandbox/files/shell/MCP (in-iter takeover) or drives a whole rescue iteration (loop-level), surgically fixes the blocker, then **hands control back**. | = Oracle |

The defining difference between Oracle and Oracle Prime: the **Oracle advises,
Oracle Prime acts.** A weak Worker often can't act on advice it doesn't
understand — Prime closes that gap by *doing* the stuck part rather than
*describing* it.

All three selections are per-user **`LlmProfile` NAMES** (same namespace the LLM
Profiles tab manages). Each profile carries its own `model` + `base_url` +
`api_key` server-side, so picking a different Prime profile inherently selects a
different model/endpoint/key with **no new credential plumbing** — exactly as
with the Worker/Oracle split.

---

## Two spiral altitudes — Prime detects BOTH

Spirals exist at **multiple altitudes, and each needs its own detector.** The
in-iteration detector is necessary but **not sufficient** — alone it is blind to
the worse, more expensive failure mode we actually hit in production.

| Altitude | What it is | Who can see it | Detector |
|---|---|---|---|
| **In-iteration** (rounds) | Worker calls the **same tool on the same target 3 rounds in a row** *within one iteration*. | The runner's **event-stream poll** of a single conversation. | §4.1 — `ralph_runner_openhands.sh` |
| **Loop-level** (iterations) | The **same task fails the same way iteration after iteration** — each iter looks clean (reads files, runs a build, build fails, iter ends normally), but the task makes **zero progress across iterations** and each fresh iter repeats the exact same doomed approach. | ONLY the **driver loop** (`_loop_inner.sh`), the layer that tracks tasks across iterations. | §4.6 — `_loop_inner.sh` |

### The Shorebird incident (why loop-level matters)

A weak local Worker spent **~50 iterations over many hours** trying to build a
Flutter app. Every single iteration looked clean and ended normally — no in-iter
spiral ever fired (no tool repeated 3× *within* an iter) — yet **0 of N tasks
completed**, because the spiral spanned *iterations*, not rounds. The Worker
never grasped that the command itself was fundamentally wrong: the app is a
**Shorebird** project, so raw `flutter build` / `flutter run` can't resolve its
engine — only `shorebird release android` works. The Worker lacked the
long-horizon reasoning to step back and reconsider its whole approach across
iterations.

**An in-iteration detector can NEVER catch this.** Only a loop-level detector at
the driver altitude can — which is why both ship. This is the canonical case the
loop-level rescue (§4.6) exists to break.

### Smart, not timer-based

Both triggers are purely **content-driven evidence of a genuine stall** — never
timers or quotas:

- **In-iter** fires only on three *identical* `(tool, target)` actions
  back-to-back. Vary the command slightly → the counter resets.
- **Loop-level** fires only when a task makes zero progress across iterations.
  Check the task off — or even just have a *different* task become first-unchecked
  — and the counter resets.

A **strong** Worker therefore essentially NEVER triggers Prime: it reads the
error, forms a new hypothesis, makes incremental progress or raises a question.
The detectors are a few string comparisons per round/iter with zero meaningful
cost, and simply never activate. Prime earns its keep with **cheap/local
Workers** that have good throughput but weak long-horizon reasoning — exactly the
models that tunnel-vision on the statistically-obvious fix and repeat it.
Recommended config: **cheap local Worker + strong hosted Oracle/Prime, Prime
ON** — bulk work stays cheap and local; the strong model is summoned only for the
handful of blockers the local model spirals on.

---

## In-iteration takeover — `switch_profile`

> **Read this before reasoning about the mechanism.** Ralph's runner does NOT own
> the agent tool loop the way Homer's does — see [§ The Homer parallel](#the-homer-parallel).

In Ralph, each iteration is a **user-turn into a per-user OpenHands conversation**
running inside the user's **JWT-isolated Docker sandbox** on the WSL server. The
agent loop, tools, shell, files, and MCP all live **server-side in the
container**; the Mac-side runner only POSTs the turn and polls events. So the
in-process model swap Homer does is impossible here — instead Ralph uses the
OpenHands-native equivalent:

> **`POST /api/v1/app-conversations/{conversation_id}/switch_profile`**
> (body `{ "profile_name": "<name>" }`)

This switches a **running** conversation's LLM to another saved profile in-place
— same conversation, same sandbox, same tools/files/shell/MCP. That is exactly
Homer's "swap the active model but keep everything else", done server-side,
natively, inside the isolated container.

### Detection (§4.1)

The runner derives the spiral signal from the **event stream it already polls**
(`GET /api/v1/conversation/{id}/events/search`) — no new endpoint. A rolling
signature tracker in `oh_poll_loop` computes a **signature per agent action
event**:

- File tools (`str_replace_editor` / read / write / view) → `key = (tool, path)`
- Shell / bash execute → `key = (tool, first 80 chars of the command)`
- Other tools → `key = (tool, stable_arg)` where a stable identifying arg exists;
  otherwise the action is **not counted** (avoid false positives).

If the **same signature** appears `spiral_threshold` (default **3**) action
events **in a row** with no successful state change between them (no new file
written successfully, no passing command, no new distinct tool), the runner
declares an in-iter spiral. Threshold 3 (not 2) so a legitimate
edit-twice-in-a-row never trips it. Detection is pure bash string bookkeeping
over events already fetched — **no extra API calls.**

### Takeover (§4.2)

On a declared spiral the runner:

1. Calls `switch_profile` with the resolved **Prime** profile name (§ Resolution).
2. **Sends a takeover-briefing user-turn** into the SAME conversation
   (`send-message`, `run:true`): *you are now in control; the Worker was stuck
   repeating `<signature>`; find the REAL root cause (a flag/env/different
   command — not another identical edit), make the fix, verify it, then output
   the sentinel `RALPH_PRIME_HANDBACK: <one-line summary>` when the blocker is
   resolved.*
3. Records `prime_active=true`, `prime_start_round=<n>`, and **suspends spiral
   detection** while Prime drives (Prime is the *response* to the spiral and may
   legitimately repeat a diagnostic command).

The conversation, sandbox, files, shell, and MCP are all unchanged — only the
profile (hence the model/endpoint/api-key, resolved server-side) changes for
subsequent turns.

### Handback + backstop (§4.3)

Prime returns control one of two ways:

- **Explicit (primary):** Prime emits `RALPH_PRIME_HANDBACK: <summary>` in an
  agent message. The runner parses it from the event stream (exactly like other
  `RALPH_*` sentinels), then `switch_profile`s back to the **Worker** profile,
  sends a **resume-briefing** turn (what Prime changed + the next concrete step),
  resets the spiral counter, and re-enables detection.
- **Backstop (safety):** if Prime runs `prime_max_rounds` (default **12**) action
  rounds without emitting the sentinel, the runner FORCE-hands back (same
  `switch_profile(Worker)` + resume briefing). This caps Prime's token spend per
  takeover so a misbehaving Prime can never run unbounded — the direct analogue
  of Homer's `prime_max_rounds`.

After handback the Worker continues the iteration normally; the reset counter
won't instantly re-trigger on the next identical-looking action.

---

## Loop-level rescue — the cross-iteration detector (§4.6)

This is the **second altitude** — detected and dispatched by the **driver loop**
(`_loop_inner.sh`), not the in-conversation runner, because only the driver
tracks tasks across iterations. It is a SEPARATE trigger from the in-iter one;
both ship.

**Signals the driver already tracks (reused, not reinvented):**

- `same_task_hang_count` — consecutive iterations that **hung** on the same
  first-unchecked task.
- `consecutive_failures` — consecutive iterations that **failed** outright on the
  same first-unchecked task.

**Trigger:** when EITHER reaches `oracle_prime.loop_fail_limit` (default **3**) on
the same task, the driver dispatches a loop-level Prime rescue *before* it would
otherwise auto-skip / oracle-escalate the task.

**Counter semantics (exact):** the counter increments **AFTER** each iteration's
outcome is recorded, **then** the gate checks `count >= loop_fail_limit`. So with
the default `3`, Prime intercepts **only after the 3rd consecutive failed/hung
attempt on the same task finishes, right before a 4th would start** — the cheap
Worker gets THREE genuine attempts, then Prime gets one rescue.

**Mechanics:**

1. The driver sets a **one-shot** `PRIME_ITER_REASON` (naming the stuck task +
   why) and **re-runs the same iteration number** — this time with the **Prime
   profile as the Worker from round 1**, not the cheap model (Prime drives the
   WHOLE iteration; this is *not* a mid-iteration takeover, because the prior
   iters already ended — there is no in-progress turn to take over).
2. The iteration prompt gets a **prepended rescue briefing**: *"You are a stronger
   model called in to break a loop-level spiral. The cheap worker has repeated the
   same approach on this task across multiple iterations and it is almost certainly
   WRONG. Diagnose the REAL blocker (it may be the whole approach/command, not a
   file edit — e.g. the project needs a different build tool entirely), fix it so
   the task GENUINELY passes, and append a durable lesson to `guardrails.md` so the
   cheap worker does not re-spiral on the same thing."*
3. Prime drives that whole iteration with full tool access (shell, file edits,
   MCP) inside the same per-user sandbox. When it finishes the task normally,
   control returns to the cheap Worker for the NEXT task.
4. **At most ONCE per stuck task.** The driver records the stuck task text in
   `prime_rescue_attempted_for`. If Prime ALSO fails that task, the loop falls
   through to its normal auto-skip / oracle-escalation path. This single-shot
   guarantee is what keeps it non-fragile: **no Prime-on-Prime spiral**, cost
   bounded to **exactly one strong-model iteration per genuine deadlock.**

In-iter Prime and loop-level Prime are **complementary detectors at different
altitudes**, sharing the same Prime profile and the same `prime_max_rounds` round
cap *within* the rescue iteration. In-iter takes over *mid*-conversation;
loop-level runs Prime as the *whole-iteration* worker.

### Critical ordering — auto-skip must NOT pre-empt Prime (§4.6.1)

A must-fix correctness requirement, not an optimization: get the order wrong and
Prime silently never fires.

The driver has a pre-existing **auto-skip** path gated on
`loop.same_task_hang_limit`. If that limit is **lower** than `loop_fail_limit`
(e.g. `2 < 3`), auto-skip would fire on the 2nd hang and Prime (which fires at the
3rd) **never gets its shot**. The same hazard exists on the fail path vs the
hard-pause limit. The fix in `_loop_inner.sh`:

1. **Suppress auto-skip until Prime has had its attempt.** Compute
   `auto_skip_allowed = (prime_disabled OR prime_already_tried_this_task)` and AND
   it into the auto-skip condition.
2. **Order the gates on BOTH paths.** The loop-level Prime gate is evaluated
   **before** any auto-skip, oracle-auto-escalate, or hard-pause check — on the
   hang path AND the fail path.
3. **Keep the hard-pause limit above `loop_fail_limit`.** `MAX_CONSECUTIVE_FAILURES`
   (default **5**) must be `> loop_fail_limit` (3). If misconfigured
   (`<= loop_fail_limit`) when Prime is enabled, the driver logs a warning and
   clamps it to `loop_fail_limit + 1` for that run so the hard-pause never swallows
   Prime's turn.

**Invariant (tested):** with `same_task_hang_limit=2`, `loop_fail_limit=3`,
`MAX_CONSECUTIVE_FAILURES=5`, Prime enabled → a task that always hangs produces
exactly: **hang, hang, hang → Prime rescue → (if Prime fails) hang → auto-skip.**
Auto-skip must NOT happen at hang #2. With Prime **disabled**, the original
auto-skip-at-`same_task_hang_limit` behaviour is byte-for-byte preserved.

---

## Fragility safeguards (safe to leave always-on)

These are what let `oracle_prime.enabled=true` ship as the default without risk
(§4.7):

1. **`PRIME_ITER_REASON` is a one-iteration override.** It is **cleared at the top
   of the outcome dispatch every single iteration**, so a normal iteration can
   NEVER accidentally inherit it and run as Prime (set right before the rescue
   re-run, consumed once, cleared).
2. **In-iter spiral flags are NOT passed during a loop-level Prime iteration.**
   Prime is already the worker for that whole iter — there is nothing to "take
   over" to — so §4.1 detection is suppressed for the rescue iteration (prevents a
   nonsensical takeover-during-takeover).
3. **`loop_fail_limit` falls back to `same_task_hang_limit` when unset** — config
   predating this feature gets loop-level Prime with zero migration. The §4.6.1
   ordering guard still applies in the fallback case.
4. **Master kill switch.** `oracle_prime.enabled=false` skips the ENTIRE loop-level
   gate; the driver behaves exactly as before (hang/fail → advisory →
   auto-skip/oracle). Byte-for-byte pre-Prime behaviour.
5. **Single-shot per task** (`prime_rescue_attempted_for`) — Prime is never
   dispatched twice for the same stuck task.

A failed or erroring `switch_profile` (e.g. 409 sandbox not RUNNING, 404 profile)
degrades to the **advisory** — never aborts the iter, never crashes the loop.

---

## Reliability — retry + automatic model failover (§4.8)

Two complementary, BOTH-required mechanisms. They solve **distinct** problems:
retry handles a *temporarily unavailable* server; failover handles a *dead worker
pool for this model* that retry alone cannot fix.

### Exponential-backoff retry (§4.8.1)

**Problem:** transient `429` / `5xx` from the oracle/Prime endpoint were counting
as HARD failures, incrementing `consecutive_failures` and pausing the whole loop
overnight on a momentary rate-limit.

The runner's HTTP seam (shared by oracle + Prime calls) now retries:

- On `429` and `5xx` **only** (not other `4xx` — those fail identically on retry).
- Honoring a `Retry-After` header when present; otherwise exponential backoff
  (2s, 4s, 8s, capped) with a small bounded count (~4).
- A request that succeeds after retries is a **SUCCESS** — it MUST NOT increment
  `consecutive_failures`. Only an **exhausted budget** counts as a failure.

### Automatic model failover (§4.8.2)

**Problem:** if the oracle/Prime model variant routes to an account whose **worker
pool dies**, the server returns `HTTP 429 "no live workers for model"`. Retrying
the same dead model just exhausts the budget — even though a **sibling model**
(same family, different account/pool) has live workers.

The `chat_completion` function takes a `fallback_models` list and builds an
ordered try-list `[primary] + fallbacks`. Each model gets its **own** transient
-retry budget (§4.8.1). When the primary exhausts its budget on a **dead-pool 429**
("no live workers" in the body — NOT a `Retry-After` 429, any other `4xx`, or a
network fault), the runner **advances to the next sibling** and rebuilds the
request, returning the first success. Permanent errors bubble immediately.

**Failure-signal discrimination (do NOT failover on these):**

| Signal | Failover? | Why |
|---|---|---|
| `429` "no live workers for model" | ✅ Yes, after per-model retry budget | Pool down, sibling may be up |
| `429` rate-limit (has `Retry-After`) | ❌ No — retry §4.8.1 first | Momentary, same account recovers |
| `5xx` server error | ❌ No — retry §4.8.1 first | Transient, not model-specific |
| `401` / `403` auth | ❌ Never | Siblings use the same key — pointless |
| `400` bad request | ❌ Never | Request is malformed; sibling won't fix it |
| Network fault (DNS/refused) | ❌ Never | All models unreachable — pointless |

**Plumbing:** `fallback_models` is a per-tier list in config (`runner`, `oracle`,
`oracle_prime` blocks). The driver reads each tier's JSON array → CSV → passes as
`--fallback-models <csv>` to the runner on all three tier invocations.

**Model-variant preference:** prefer the **plain** model name (e.g.
`cp/claude-opus-4-8`) over `-high`/extended-thinking variants for the
oracle/Prime **primary** — the `-high` variants often route to a separate,
less-provisioned pool (exactly the failure this recovers from). Want extended
thinking? Put the plain name FIRST (primary) and `-high` LAST (fallback, tried
only when the plain pool is also down).

**Failover is model-only — never a credential swap.** `fallback_models` holds
only MODEL STRINGS, never keys or endpoints; all siblings in a tier use the SAME
API key + base-url + user JWT + sandbox. The API key is never logged during
failover.

---

## Resolution rule / fallback chain (§4.5)

A third per-user setting, stored alongside the worker + oracle fields in the same
`agent_settings` blob:

| Setting key (`agent_settings`) | Meaning | Default |
|---|---|---|
| `default_ralph_runner_profile` | Worker profile (existing) | `null` = active profile |
| `default_ralph_oracle_profile` | Oracle profile (existing) | `null` = Worker |
| `default_ralph_oracle_prime_profile` | **Oracle Prime profile (NEW)** | `null` = **Oracle** (which itself falls back to Worker) |

> **Oracle Prime model** = `default_ralph_oracle_prime_profile` if set, else
> `default_ralph_oracle_profile` if set, else `default_ralph_runner_profile` if
> set, else the user's active profile.

So with NOTHING configured, all three tiers are the user's single default model —
**"all default by default"**. Prime still takes over with the same model (useful:
fresh, focused takeover briefing + a clean rounds budget). A user who wants real
escalation sets Prime to a stronger model (e.g. Opus 4.8). Each tier is
independently selectable. An unknown/deleted Prime profile falls back per this
chain and **never crashes the loop** (degrades to the advisory if nothing
resolves).

The Flutter UI surfaces this as **three independent pickers** in the "Ralph loop
models" group (`llm_profiles_screen.dart`): Worker ("Use my default model"),
Oracle ("Same as Worker"), and Oracle Prime ("Same as Oracle"), each writing
`null` for its inherit option, with a single group helper line and a
resolved/inherited caption per tile.

---

## Isolation guarantees (non-negotiable — AGENTS.md rule #3)

1. **Same per-user store, same guard.** `default_ralph_oracle_prime_profile` lives
   in the SAME per-user `settings.json` under `agent_settings`, reusing the
   EXISTING generic `_read_user_profile_field` / `_write_user_profile_field`
   plumbing in `ralph_runner_profile.py` (a `PRIME_FIELD` constant + thin
   wrappers — no duplicated path/normalize/atomic-write logic), with the SAME
   path-traversal guard (`\A[a-z]+:[0-9]+\Z`) and atomic write.
2. **Three mutually-independent fields.** Writing Worker, Oracle, or Prime never
   clobbers the others — a test asserts all THREE coexist.
3. **One JWT, never another's.** Worker, Oracle, and Prime all run under the
   **same user's own JWT** and the **same per-user Docker sandbox** —
   `switch_profile` changes only *which LLM* the user's conversation talks to,
   never the identity, never the sandbox, never another user's anything. The JWT
   is NEVER logged.
4. **No cross-user profile selection.** Profiles are per-user-namespaced
   server-side; a user can only select their OWN profiles.
5. **Per-loop ephemeral state.** Spiral-detection state at BOTH altitudes —
   plus `PRIME_ITER_REASON` and `prime_rescue_attempted_for` — lives only in the
   runner/driver process for the active loop. Never shared, never persisted across
   users. Two users NEVER share a sandbox, profile, conversation, or spiral
   counter at either altitude.
6. **Hard rounds cap.** `prime_max_rounds` is a HARD cap — Prime can never run
   unbounded. A failed/erroring `switch_profile` degrades to the advisory, never
   aborts the iter.

Like the Worker/Oracle split, Oracle Prime adds a **model-selection + control
knob, not a new isolation surface.**

---

## Config — the `oracle_prime` block (§6)

In `.ralph/config.json` `runner.openhands` (and the template
`.cursor/skills/ralph/templates/config.json.tmpl`):

```jsonc
// --- WORKER tier ---
"runner": {
  "fallback_models": []         // local-only worker → empty. Hosted → list siblings.
},
// --- ORACLE tier ---
"oracle": {
  "fallback_models": ["cp/claude-sonnet-4-6", "cp/haiku"]
},
// --- ORACLE PRIME tier ---
"oracle_prime": {
  "enabled": true,
  "spiral_threshold": 3,        // IN-ITER: identical action rounds before takeover (min 2)
  "loop_fail_limit": 3,         // LOOP-LEVEL: same-task hangs/fails before rescue
                                //   (counter increments AFTER each iter's outcome, THEN
                                //   gate checks count >= loop_fail_limit; falls back to
                                //   same_task_hang_limit when unset/null)
  "prime_max_rounds": 12,       // hard cap on Prime rounds per takeover/rescue
  "profile_name": null,         // resolved per §4.5: prime → oracle → worker → active
  "fallback_models": ["cp/claude-sonnet-4-6", "cp/haiku"]
}
```

- `spiral_threshold` drives the **in-iteration** detector (§4.1);
  `loop_fail_limit` drives the **loop-level** detector (§4.6). Both share
  `profile_name` + `prime_max_rounds`.
- `fallback_models` is per-tier and independent (§4.8.2).
- `profile_name` is persisted by `ralph_init.sh` from the resolved value.
- There is **no separate Prime conversation id** — Prime drives the SAME Worker
  conversation (the whole point), tracking `prime_active` / `prime_start_round` in
  memory for the duration of an iter only.

---

## The Homer parallel

Homer shipped Oracle Prime on the Mac the same day
([`~/.cursor/skills/homer/ORACLE_PRIME.md`](~/.cursor/skills/homer/ORACLE_PRIME.md)).
The **concept is identical** — a cheap worker does the bulk; a strong model
surgically fixes the stuck part on a spiral-of-3, then hands back; hard rounds
cap; both altitudes (in-iteration takeover + loop-level rescue) with a one-shot
`PRIME_ITER_REASON`, single-shot-per-task `prime_rescue_attempted_for`, and
429/5xx backoff retry. The **mechanism differs and MUST stay different:**

- **Homer (Mac):** `homer_runner.py` runs a **single in-process Python tool-call
  loop**. Oracle Prime is an **in-process model swap** — it changes the
  `active_model/endpoint/api_key` for the next `chat_complete()`, adds a
  `handback` tool, injects the takeover briefing, and swaps back on `handback()`
  (or the `prime_max_rounds` backstop). Same `messages`/`tools`/`mcp_manager`
  throughout — only the API destination changes. Single-user Mac, no containers.
- **WSL Ralph (this doc):** the runner does **NOT** own the tool loop — it lives
  server-side in a per-user JWT-isolated Docker sandbox. Prime is summoned via the
  OpenHands-native `switch_profile` on the **same running conversation**, with the
  Mac-side runner detecting the spiral from the **event stream** and driving
  handback (the runner, not the sandbox agent, owns orchestration). No new tool
  surface inside the sandbox, no `handback` tool — the *runner* decides handback.

Both got the **multi-altitude upgrade** the same day: Homer's loop-level detector
hooks `same_task_hang_count` / `consecutive_failures` in its driver, sets a
one-shot `PRIME_ITER_REASON`, re-runs the same iteration with Prime as worker from
round 1 (+ rescue briefing + `guardrails.md` lesson), single-shot per task, with
429/5xx retry in its HTTP layer. This PRD ports that SAME loop-level algorithm
into Ralph's `_loop_inner.sh` — same signals, same one-shot/single-shot
safeguards, same retry intent — adapted to Ralph's per-user/JWT/`switch_profile`
architecture. Keep the two conceptually in sync; do **not** copy Homer's
in-process swap or `handback`-tool shape into the server.

See also the predecessor tier:
[Ralph Oracle / Worker Model Split](RALPH_ORACLE_WORKER_SPLIT.md).

---

## Rollback

The prime field is additive + optional. To disable: ship a client build that
hides the Prime picker (Worker + Oracle tiles unchanged) and/or set
`oracle_prime.enabled=false` server-side (spirals at EITHER altitude fall back to
the advisory = pre-Prime behaviour). No data migration; standard "redeploy
previous `:patches-vN` tag" image rollback per
[`POCKETHANDS_DEPLOY_RUNBOOK.md`](POCKETHANDS_DEPLOY_RUNBOOK.md).
