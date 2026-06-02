---
tags: [project-doc, openhandapp, gocode, ralph, oracle, oracle-prime, llm-profiles, isolation, prd]
date: 2026-06-02
status: planned
---

# PocketHands / GoCode — Ralph **Oracle Prime** (mid-iteration model takeover) (PRD)

## 1. Summary

This PRD adds a **third model tier** to the server-side (WSL OpenHands) Ralph
loop, on top of the already-shipped **Worker + Oracle** split
(`POCKETHANDS_RALPH_ORACLE_WORKER_SPLIT_PRD_2026-06-01.md`).

The three tiers, after this PRD:

| Tier | When it runs | What it does | Default |
|---|---|---|---|
| **Worker** | Every iteration | Does the bulk coding (cheap/fast model). | = user's active profile |
| **Oracle** | *Between* iterations, on an escalated question / hang | Answers questions & decides "task too big / defer" (advisory; no code). | = Worker |
| **Oracle Prime** | When the Worker **spirals** — at EITHER altitude (see below) | **Takes over** (same sandbox/files/shell/MCP for in-iter; or drives a whole rescue iteration for loop-level), surgically fixes the blocker, then **hands control back** to the Worker. | = Oracle |

### Two spiral altitudes — Prime must detect BOTH (added 2026-06-02)

Spirals exist at **multiple altitudes, and you need a detector at each.** The
original cut of this PRD only covered the *in-iteration* altitude. That is
necessary but **not sufficient** — it is completely blind to the worse,
more expensive failure mode we actually hit in production.

| Altitude | What it is | Who can see it | Detector |
|---|---|---|---|
| **In-iteration** (rounds) | Worker calls the **same tool on the same target 3 rounds in a row** *within one iteration*. | The runner's **event-stream poll** of a single conversation. | §4.1 (existing) |
| **Loop-level** (iterations) | The **same task fails the same way iteration after iteration** — each iter looks clean (reads files, runs a build, build fails, iter ends normally; no tool repeated 3× *within* the iter), but the task makes **zero progress across iterations** and the next fresh iter repeats the exact same doomed approach. | ONLY the **driver loop** (`_loop_inner.sh`), which is the layer that tracks tasks across iterations. | **§4.6 (NEW — this update)** |

**Why loop-level matters (real incident):** a weak local worker spent ~50
iterations over many hours trying to build a Flutter app. Every single
iteration looked clean and ended normally — no in-iter spiral ever fired —
yet **0 of N tasks completed** because the spiral spanned *iterations*, not
rounds. The worker never grasped that the command itself was fundamentally
wrong (the app is a **Shorebird** project, so raw `flutter build/run` can't
resolve its engine — only `shorebird release android` works), and it lacked
the long-horizon reasoning to step back and reconsider its whole approach
across iterations. An in-iteration detector can NEVER catch this; only a
loop-level detector at the driver altitude can.

This is the **server-side sibling** of the Mac-side **Homer Oracle Prime**
shipped 2026-06-02 (`~/.cursor/skills/homer/ORACLE_PRIME.md`). The CONCEPT is
identical — *cheap worker does the bulk; a strong model surgically fixes only
the stuck part, then hands back* — but the MECHANISM is architecturally
different and MUST NOT be copied verbatim (see §3).

**Net effect for the user:** clicking into the Ralph models area of LLM Settings
now offers **three** independent picks — Oracle Prime, Oracle, and Worker — each
with a short in-UI description, each independently changeable, **all defaulting
to the user's normal default model** (everything is "same as Worker" until the
user changes it). And the loop self-heals: when the cheap Worker gets stuck and
spirals 3×, Oracle Prime swoops in *inside the same per-user isolated container*,
breaks the blocker, and hands back — no human needed.

## 2. Why now

- **Empirical:** the Worker/Oracle split helps with *escalated questions*, but
  the most expensive failure mode is the Worker **spiralling silently** —
  repeating the same failing action without ever raising a question. The Oracle
  (advisory) can't fix that because the Worker often can't *act* on advice it
  doesn't understand. Homer hit exactly this (2026-06-01 Flutter/Gradle
  engine-hash incident: 40+ rounds, ~90 min wasted on a blocker a strong model
  solves in two steps). Oracle Prime closes the gap by having the strong model
  *do* the stuck part rather than *advise* on it.
- **Two altitudes:** the in-iteration detector alone is NOT enough. A separate,
  worse failure mode — a weak worker repeating the same doomed approach across
  ~50 *iterations* (each individually clean) with 0 tasks completed — is invisible
  to in-iter detection and only visible at the driver/loop altitude. This update
  adds the loop-level detector + single-shot rescue (§4.6) so Prime catches BOTH.
- **Smart, not timer-based:** both triggers are purely **content-driven evidence
  of a genuine stall** — never timers or quotas. In-iter fires only on three
  identical actions back-to-back (vary the command slightly → counter resets);
  loop-level fires only when a task makes zero progress across iterations (check
  the task off, or even just have a different task become first-unchecked →
  counter resets). A **strong** worker therefore essentially NEVER triggers Prime
  (it reads the error, forms a new hypothesis, makes incremental progress or
  raises a question) — the detectors are a few string comparisons per round with
  zero meaningful cost and simply never activate. Prime earns its keep with
  **cheap/local workers** that have good throughput but weak long-horizon
  reasoning — exactly the models that tunnel-vision on the statistically-obvious
  fix and repeat it. Recommended config: **cheap local Worker + strong hosted
  Oracle/Prime, Prime ON** — bulk work stays cheap and local; the strong model is
  summoned only for the handful of blockers the local model spirals on (minutes of
  hosted tokens instead of hours of a stuck loop).
- **Cost:** Prime only activates on a spiral (rare), runs a hard-capped number
  of rounds, then hands back to the cheap Worker — so it adds strong-model spend
  only at the exact moments it pays for itself.
- **Trust + autonomy:** users get a frontier-model "rescue" tier that keeps an
  overnight loop moving instead of burning the iteration budget in a loop.

## 3. Architecture mapping — Homer (Mac) → Ralph/OpenHands (WSL server)

> **Read this before writing any code.** Homer and Ralph diverge hard here.
> Copy the *algorithm*, not the *implementation*.

### 3.1 Homer's mechanism (what we are PORTING, not copying)

Homer (`homer_runner.py`) runs a **single in-process Python tool-call loop**.
"Oracle Prime" there is an **in-process model swap**: it changes the
`active_model/endpoint/api_key` used by the next `chat_complete()` call, adds a
`handback` tool, injects a takeover briefing, and on `handback()` (or a
`prime_max_rounds` backstop) swaps back. Same `messages`, same `tools`, same
`mcp_manager` throughout — only the API destination changes.

### 3.2 Ralph/OpenHands' mechanism (what we ACTUALLY build)

Ralph's `openhands-conversation` runner does **NOT** own the tool loop. Each
iteration is a **user-turn into a per-user OpenHands conversation** that runs
inside the user's **JWT-isolated Docker sandbox** on the WSL server. The agent
loop, tools, shell, files, and MCP all live **server-side in the container** —
the Mac-side runner only POSTs the turn and polls events.

The OpenHands-native equivalent of Homer's in-process swap already exists:

> **`POST /api/v1/app-conversations/{conversation_id}/switch_profile`**
> (request body `{ "profile_name": "<name>" }`, see
> `.pockethands-patches/v0/openhands/app_server/app_conversation/app_conversation_models.py::SwitchProfileRequest`
> and the `switch_conversation_profile` handler in `app_conversation_router.py`).

This switches a **running** conversation's LLM to another saved profile —
in-place, same conversation, same sandbox, same tools/files/shell/MCP. That is
*exactly* Homer's "swap the active model but keep everything else" — but done
server-side, natively, inside the isolated container.

**So Oracle Prime on Ralph = spiral-detect on the Mac-side runner → call
`switch_profile(Prime)` → let the SAME conversation run under the Prime profile
for up to N rounds → call `switch_profile(Worker)` to hand back.** No new tool
surface inside the sandbox; no `handback` tool needed (the *runner* decides
handback, driven by event-stream signals, because the runner — not the sandbox
agent — owns the orchestration in this architecture).

### 3.3 Isolation — UNCHANGED and non-negotiable (AGENTS.md rule 3)

- Worker, Oracle, and Oracle Prime **all run under the same user's JWT** and the
  **same per-user Docker sandbox**. Switching profiles changes only *which LLM*
  the user's own conversation talks to — never the identity, never the sandbox,
  never another user's anything.
- Two users NEVER share a sandbox / profile / conversation / spiral-counter.
- The profile names are resolved per-user (the profiles list is already
  per-user-namespaced server-side); a user can only select their OWN profiles.
- The user JWT is the SAME throughout and is NEVER logged (reuse existing
  redaction discipline).

### 3.4 Why `switch_profile`, not "create a Prime conversation"

A separate Prime conversation would NOT share the Worker's files/shell/MCP
state mid-iteration — it would lose the in-progress work. The whole point of
Prime is to continue the SAME conversation from where the Worker got stuck.
`switch_profile` preserves the conversation transcript + sandbox state, so Prime
sees everything the Worker did and the Worker resumes seeing everything Prime
did. (This mirrors Homer keeping the same `messages`/`mcp_manager`.)

## 4. Design — spiral detection, takeover, handback (server-side adaptation)

### 4.1 Who detects the spiral?

In Homer the runner owns the tool loop, so it counts tool signatures directly.
In Ralph the **agent tool loop is inside the sandbox**, and the Mac-side runner
sees it only via the **event stream** it already polls
(`GET /api/v1/conversation/{id}/events/search`, parsed from `.items`). So the
**runner derives the spiral signal from the event stream** it is already
reading every poll — no new server endpoint required for detection.

**Spiral signature (per agent action event):**
- File tools (`str_replace_editor` / read / write / view) → `key = (tool, path)`
- Shell / bash execute → `key = (tool, first 80 chars of the command)`
- Other tools → `key = (tool, stable_arg)` where a stable identifying arg exists;
  otherwise the action is NOT counted (avoid false positives).

If the **same signature** appears `spiral_threshold` (default **3**) agent
action events **in a row** with **no successful state change between them**
(no new file written successfully, no passing command, no new distinct tool),
the runner declares a spiral. Threshold 3 (not 2) so a legitimate
edit-twice-in-a-row never trips it (same rationale as Homer).

> Implementation note: the runner already parses events each poll. Add a small
> rolling-window signature tracker in `ralph_runner_openhands.sh`'s poll loop
> (`oh_poll_loop`). It is pure bash string bookkeeping over events already
> fetched — no extra API calls for detection.

### 4.2 Takeover (the swap)

On a declared spiral, the runner:

1. Calls `POST /api/v1/app-conversations/{conv_id}/switch_profile` with
   `{ "profile_name": "<oracle_prime_profile_name>" }`. (Resolution §4.5.)
2. **Sends a takeover-briefing user-turn** into the SAME conversation
   (`send-message`, `run:true`) telling the now-stronger model: *you are now in
   control of this conversation; the worker was stuck repeating `<signature>`;
   find the REAL root cause (a flag/env/different command — not another identical
   edit); make the fix; verify it; then output the sentinel
   `RALPH_PRIME_HANDBACK: <one-line summary>` when the blocker is resolved.*
3. Records `prime_active=true`, `prime_start_round=<n>`, and **suspends spiral
   detection** while Prime drives (Prime is the *response* to the spiral and may
   legitimately repeat a diagnostic command — same as Homer).

The conversation, sandbox, files, shell, and MCP are all unchanged — only the
profile (hence the model/endpoint/api-key, resolved server-side from the saved
profile) changes for subsequent turns.

### 4.3 Handback (return control)

Prime returns control one of two ways:

- **Explicit (primary):** Prime emits `RALPH_PRIME_HANDBACK: <summary>` in an
  agent message (the runner parses it from the event stream, exactly like it
  parses other RALPH_* sentinels). The runner then:
  1. `switch_profile` back to the **Worker** profile,
  2. sends a **resume-briefing** user-turn for the Worker (what Prime changed +
     the next concrete step),
  3. resets the spiral counter and re-enables detection.
- **Backstop (safety):** if Prime runs `prime_max_rounds` (default **12**) agent
  action rounds without emitting the handback sentinel, the runner FORCE-hands
  back (same `switch_profile(Worker)` + resume briefing). This caps Prime's
  token spend per takeover so a misbehaving Prime can never run unbounded — the
  direct analogue of Homer's `prime_max_rounds`.

After handback the Worker continues the iteration normally; the spiral counter
is reset so it won't instantly re-trigger on the next identical-looking action.

### 4.4 Disabled / fallback behaviour (backward compatible)

- `oracle_prime.enabled = false` (or no Prime profile resolves) → on a spiral
  the runner falls back to the **existing lightweight advisory** (inject a
  "you're spiralling, reconsider your approach" user-turn) — i.e. exactly the
  pre-Prime behaviour. Nothing else changes.
- If `switch_profile` returns an error (e.g. 409 sandbox not RUNNING, 404
  profile) → the runner logs it, falls back to the advisory, and does NOT crash
  the iter. A failed takeover must degrade gracefully, never abort the loop.

### 4.5 Profile resolution / fallbacks

A third per-user `LlmProfile` NAME, stored alongside the worker + oracle fields:

| Setting key (`agent_settings`) | Meaning | Default |
|---|---|---|
| `default_ralph_runner_profile` | Worker profile (existing) | null = active profile |
| `default_ralph_oracle_profile` | Oracle profile (existing) | null = Worker |
| `default_ralph_oracle_prime_profile` | **Oracle Prime profile (NEW)** | null = **Oracle** (which itself falls back to Worker) |

> **Oracle Prime model** = `default_ralph_oracle_prime_profile` if set, else
> `default_ralph_oracle_profile` if set, else `default_ralph_runner_profile` if
> set, else the user's active profile.

So with NOTHING configured, all three tiers are the user's single default model
— **"all default by default"** exactly as requested — and Prime simply takes
over with the same model (still useful: it gets a fresh, focused takeover
briefing and a clean rounds budget). A user who wants real escalation sets Prime
to a stronger model (e.g. Opus 4.8). Each tier is independently selectable.

### 4.6 Loop-level (cross-iteration) spiral detection + rescue (NEW — REQUIRED)

> This is the second altitude from §1. It is detected and dispatched by the
> **driver loop** (`_loop_inner.sh`), NOT the in-conversation runner — because
> only the driver tracks tasks across iterations. It is a SEPARATE trigger from
> §4.1; both must ship.

**Signals the driver already tracks (reuse, don't reinvent):**
- `same_task_hang_count` — how many consecutive iterations **hung** on the same
  first-unchecked task.
- `consecutive_failures` — how many consecutive iterations **failed** outright
  (same first-unchecked task).

Both are already maintained by the driver as part of its hang/failure handling.
We **hook both** as the loop-level spiral signal.

**Trigger:** when EITHER `same_task_hang_count` OR `consecutive_failures` reaches
`oracle_prime.loop_fail_limit` (**default 3**) **on the same task** — the driver
dispatches a **loop-level Prime rescue** *before* it would otherwise give up and
auto-skip / oracle-escalate the task. (`loop_fail_limit` falls back to the
existing `same_task_hang_limit` when unset, so projects whose config predates this
feature get loop-level Prime automatically with **zero migration** — BUT see the
ordering fix in §4.6.1: with Prime enabled, the fallback must not let a lower
auto-skip threshold pre-empt Prime.)

**Counter semantics (exact):** the relevant counter increments AFTER each
iteration's outcome is recorded, and THEN the gate checks `count >= loop_fail_limit`.
So with the default `3`, Prime intercepts **only after the 3rd consecutive
failed/hung attempt on the same task finishes, right before a 4th would start** —
i.e. the cheap Worker gets THREE genuine attempts, then Prime gets one rescue.

**How the loop-level rescue works mechanically:**
1. The driver sets a **one-shot** `PRIME_ITER_REASON` (a non-empty string naming
   the stuck task + why) and **re-runs the same iteration number** — but this
   time with the **Prime profile as the Worker from round 1**, not the cheap
   model. (Mechanically: the driver tells the runner to start this iteration
   already switched to the Prime profile — via `switch_profile(prime)` before the
   first turn, or by passing the prime profile as the iteration's active profile
   — so Prime drives the WHOLE iteration, not a mid-iteration takeover.)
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
   guarantee is what makes it non-fragile: **no Prime-on-Prime spiral**, and the
   cost is bounded to **exactly one strong-model iteration per genuine deadlock.**

**Relationship to in-iter Prime (§4.1–4.3):** loop-level Prime runs Prime as the
WHOLE-iteration worker (because there is no in-progress conversation turn to
"take over" — the previous iters already ended). In-iter Prime takes over *mid*
conversation. They are complementary detectors at different altitudes, sharing
the same Prime profile + the same `prime_max_rounds` round cap *within* the
rescue iteration.

### 4.6.1 CRITICAL ORDERING FIX — auto-skip must NOT pre-empt Prime

> This is a must-fix correctness requirement, not an optimization. Get the order
> wrong and Prime silently never fires.

The driver has a pre-existing **auto-skip** path gated on
`loop.same_task_hang_limit` (when a task hangs that many times, the driver gives
up and skips it). If `same_task_hang_limit` is **lower** than
`oracle_prime.loop_fail_limit` (e.g. `2 < 3`), the **auto-skip pre-empts Prime**
— the task gets skipped on the 2nd hang and Prime (which only fires at the 3rd)
**never gets its shot**. The same hazard exists on the FAIL path vs the hard-pause
limit.

**Required fix in `_loop_inner.sh`:**

1. **Suppress auto-skip until Prime has had its attempt** (when Prime is enabled).
   Compute a guard and AND it into the existing auto-skip condition:
   ```sh
   # auto-skip is allowed only if Prime can't / already did intervene
   auto_skip_allowed=$( prime_disabled || prime_already_tried_this_task )
   if (( hang_count >= same_task_hang_limit )) && [[ "$auto_skip_allowed" == true ]]; then
       # ... existing auto-skip ...
   fi
   ```
   where `prime_disabled` = `oracle_prime.enabled` is false (or no prime profile
   resolves), and `prime_already_tried_this_task` = the stuck task text is already
   in `prime_rescue_attempted_for`. This guarantees the order:
   **3 cheap-Worker attempts → 1 Prime rescue → (only if Prime ALSO fails) auto-skip.**

2. **Order the gates on BOTH paths.** The loop-level Prime gate
   (`same_task_hang_count >= loop_fail_limit` OR `consecutive_failures >=
   loop_fail_limit`) MUST be evaluated **before** any auto-skip,
   oracle-auto-escalate, or hard-pause check — on the hang path AND the fail path.
   Concretely: Prime-gate check first; only if Prime is disabled/already-tried do
   the auto-skip / escalate / hard-pause branches run.

3. **Keep the hard-pause limit above `loop_fail_limit`.** The hard-pause threshold
   `MAX_CONSECUTIVE_FAILURES` (default **5**) MUST be **> `loop_fail_limit`**
   (3) so the loop doesn't pause-on-failures before Prime gets its rescue.
   A startup assertion/clamp: if `MAX_CONSECUTIVE_FAILURES <= loop_fail_limit`
   when Prime is enabled, log a warning and treat `MAX_CONSECUTIVE_FAILURES` as
   `loop_fail_limit + 1` for that run (never let the hard-pause swallow Prime's
   turn).

**Invariant to test:** with `same_task_hang_limit=2`, `loop_fail_limit=3`,
`MAX_CONSECUTIVE_FAILURES=5`, Prime enabled → a task that always hangs produces
exactly: hang, hang, hang → **Prime rescue dispatched** → (if Prime fails) hang →
auto-skip. Auto-skip must NOT happen at hang #2. The fallback case
(`loop_fail_limit` unset → falls back to `same_task_hang_limit`) must STILL apply
this guard so the fallback can't make auto-skip and Prime collide.

### 4.7 Fragility safeguards (make it safe to leave always-on)

These are REQUIRED — they are what let `oracle_prime.enabled=true` ship as the
default without risk:

1. **`PRIME_ITER_REASON` is a one-iteration override.** It is **cleared at the
   top of the outcome dispatch every single iteration**, so a normal iteration can
   NEVER accidentally inherit it and run as Prime. (Set right before the rescue
   re-run, consumed once, cleared.)
2. **In-iter spiral flags are NOT passed during a loop-level Prime iteration.**
   Prime is already the worker for that whole iter — there is nothing to "take
   over" to, so §4.1 detection is suppressed for the rescue iteration (prevents a
   nonsensical takeover-during-takeover).
3. **`loop_fail_limit` falls back to `same_task_hang_limit` when unset** — config
   that predates this feature gets loop-level Prime with zero migration. **BUT**
   the §4.6.1 ordering guard still applies in the fallback case: auto-skip is
   suppressed until Prime has attempted the task, so a low `same_task_hang_limit`
   can never pre-empt Prime when Prime is enabled.
4. **Master kill switch:** if `oracle_prime.enabled=false`, the ENTIRE loop-level
   gate is skipped and the driver behaves exactly as it did before (hang/fail →
   advisory → auto-skip/oracle). Byte-for-byte pre-Prime behaviour.
5. **Single-shot per task** (`prime_rescue_attempted_for`) — see §4.6.4. Prime is
   never dispatched twice for the same stuck task.

### 4.8 Reliability — retry + automatic model failover (dead-pool survival)

Two complementary mechanisms; BOTH are required. They are **distinct problems**:
retry handles a *temporarily unavailable* server; failover handles a *dead worker
pool for this model* that retry alone cannot fix (retrying the same dead model N
times just exhausts the budget and pauses the loop).

#### 4.8.1 Exponential-backoff retry for transient errors

**Problem:** transient `429` / `5xx` errors from the oracle/Prime endpoint were
counting as HARD failures, incrementing `consecutive_failures` and pausing the
whole loop overnight on a momentary rate-limit.

Add **exponential-backoff retry (honoring `Retry-After`)** directly in the
runner's HTTP layer (the same curl/HTTP seam the oracle and Prime calls go
through):

- Retry on `429` and `5xx` (NOT on `4xx` other than 429 — those are real errors
  that would fail identically on retry).
- Honor a `Retry-After` header when present; otherwise exponential backoff
  (e.g. 2s, 4s, 8s, capped) with a small bounded retry count (e.g. 4).
- A request that succeeds after retries is a SUCCESS — it MUST NOT increment
  `consecutive_failures`. Only after the retry budget is exhausted does it count
  as a failure.
- Applies to BOTH the oracle call and every Prime call (in-iter and loop-level),
  since they share the HTTP layer.

#### 4.8.2 Automatic model failover (dead-worker-pool survival)

**Problem:** if the oracle/Prime model variant (e.g. a `-high`/extended-thinking
or `-opus` variant) routes to a backend account whose **worker pool dies**, the
server returns `HTTP 429 "no live workers for model"`. Retrying the same dead
model N times just exhausts the retry budget and pauses the loop — even though a
**sibling model** (same family, different account/pool) has live workers.

This is SEPARATE from §4.8.1: §4.8.1 handles a temporarily slow server; §4.8.2
handles a model-specific pool outage where the right fix is to try a DIFFERENT
model, not the same one again.

**Fix — three-part, all in `ralph_runner_openhands.sh` + config:**

**Part A — Runner: try-list with per-model retry budgets.** In the
`chat_completion` (oracle/Prime HTTP call) function, add a `fallback_models` list
param. Build an **ordered try-list**: `[primary_model] + fallback_models`. Give
each model its OWN transient-retry budget (§4.8.1). When the primary exhausts its
retry budget on a transient/pool-down signal (429 specifically — NOT on `4xx`
auth/bad-request, which would fail identically on sibling models), **advance to
the next model in the list** and rebuild the request with it. Return the first
successful response. Bubble up permanent errors (auth, bad-request) immediately
without advancing. Skip model failover on **network faults** (connection refused,
DNS failure) — they hit all models equally and failover won't help.

**Part B — Config: `fallback_models` list per tier.** Add `fallback_models: []`
to the `runner`, `oracle`, and `oracle_prime` blocks (see §6 config update).
Populate the **hosted tiers** with sibling model strings (same family, different
cost/pool — e.g. `["cp/claude-sonnet-4-6", "cp/haiku"]`); leave **local-only
workers** empty (no sibling makes sense). The runner reads this array per-tier and
passes it when calling oracle or Prime.

**Part C — Driver: plumb the list.** The loop driver (`_loop_inner.sh`) reads
the per-tier `fallback_models` JSON array from config → converts to CSV → passes
as `--fallback-models <csv>` to the runner on the worker, oracle, AND prime
invocations (the runner already parses its own config for the primary model; this
adds the fallback list for the retry layer).

**Model-variant preference note:** prefer the **plain model name** over
`-high`/`-extended-thinking` variants for the oracle/Prime **primary** unless the
specific variant's account pool is confirmed to have live workers. The `-high`
variants often route to a separate, less-provisioned account pool — exactly the
failure mode this failover is designed to recover from. If you want extended
thinking, put the plain name FIRST (primary) and the `-high` variant LAST (fallback,
so it's tried only when the plain pool is also down):
```jsonc
// oracle primary:  "cp/claude-opus-4-8"        (well-provisioned plain pool)
// oracle fallback: ["cp/claude-opus-4-8-high",  (try extended-thinking second)
//                   "cp/claude-sonnet-4-6"]     (lighter sibling, last resort)
```

**Failure signal discrimination (critical — do NOT failover on these):**
| Signal | Failover? | Why |
|---|---|---|
| `429` "no live workers for model" | ✅ Yes, after per-model retry budget | Pool down, sibling may be up |
| `429` rate-limit (has `Retry-After`) | ❌ No — retry §4.8.1 first | Momentary, same account will recover |
| `5xx` (server error, transient) | ❌ No — retry §4.8.1 first | Transient, not model-specific |
| `401` / `403` auth failure | ❌ Never | Sibling models use same key; failover pointless |
| `400` bad request | ❌ Never | Request is malformed; sibling won't fix it |
| Network fault (DNS/refused) | ❌ Never | All models unreachable; failover pointless |

Discriminate by checking the response body for "no live workers" before deciding
to advance vs retry (a plain 429 with `Retry-After` is a rate-limit, not a dead
pool, and should go through §4.8.1 backoff first).

## 5. Flutter UI (GoCode app) — the three-picker "Ralph loop models" group

On `llm_profiles_screen.dart`, the existing "Ralph loop models" group currently
renders TWO tiles (Worker + Oracle). Add a THIRD tile so the group reads, top to
bottom (strongest/last-resort first is fine, but keep Worker visually primary):

1. **Worker model** — `default_ralph_runner_profile`
   Subtitle (short): *"Does the everyday coding in each loop step. Pick a
   fast/cheap model — this runs the most."*
2. **Oracle model (overseer)** — `default_ralph_oracle_profile`
   Subtitle: *"Answers the loop's tough questions and decides when a task is too
   big. Runs occasionally between steps. 'Same as Worker' to reuse it."*
3. **Oracle Prime model (rescuer)** — `default_ralph_oracle_prime_profile` (NEW)
   Subtitle: *"Steps in only when the Worker gets stuck repeating itself — takes
   over, fixes the blocker, then hands back. Rare but powerful; pick your
   strongest model. 'Same as Oracle' to reuse it."*

**UX rules (keep it clean, not clunky):**
- All three pickers list the SAME per-user `LlmProfile` set (reuse the existing
  profiles provider).
- Worker picker top option: "Use my default model" (writes null).
- Oracle picker top option: "Same as Worker" (writes null).
- Oracle Prime picker top option: "Same as Oracle" (writes null).
- One short helper line under the group (NOT three): *"Tip: a cheap Worker does
  the bulk; Oracle and Oracle Prime only kick in when needed, so they cost
  little but keep the loop unstuck."*
- Each tile shows the resolved model as a small caption when set to a real
  profile, and a muted "(inherits …)" caption when null — so the user can see
  the effective model without opening the picker. Keep captions one line.

### 5.1 Settings service (`settings_service.dart`)

- Add `default_ralph_oracle_prime_profile` to `UserSettings` (parse + the SAME
  forgiving normalize as the other two: non-empty trimmed string wins, else
  null).
- Add an `updateField`-style writer that PUTs
  `{ agent_settings_diff: { default_ralph_oracle_prime_profile: <name|null> } }`.
- Expose the field on the `UserSettings` model alongside worker + oracle.

## 6. Config (server-side runner) — the `oracle_prime` block

In `.ralph/config.json` `runner.openhands` (and the template
`.cursor/skills/ralph/templates/config.json.tmpl`), add:

```jsonc
// --- WORKER tier ---
"runner": {
  // ... existing fields ...
  "fallback_models": []         // ordered fallback model strings tried when the primary
                                // exhausts its retry budget on a dead-pool 429 (§4.8.2).
                                // Local-only workers: leave empty. Hosted: list siblings,
                                // e.g. ["cp/claude-sonnet-4-6", "cp/haiku"]. Each sibling
                                // gets its own transient-retry budget before advancing.
},

// --- ORACLE tier ---
"oracle": {
  // ... existing fields ...
  "fallback_models": ["cp/claude-sonnet-4-6", "cp/haiku"]
                                // prefer the PLAIN primary name (e.g. "cp/claude-opus-4-8")
                                // over -high/-extended-thinking variants for the primary.
                                // Put -high variants LAST in fallback if you want them at all.
},

// --- ORACLE PRIME tier ---
"oracle_prime": {
  "enabled": true,
  "spiral_threshold": 3,        // IN-ITER: identical agent-action rounds before takeover (min 2)
  "loop_fail_limit": 3,         // LOOP-LEVEL: consecutive same-task hangs/fails before rescue
                                //   semantics: counter increments AFTER each iter's outcome is
                                //   recorded, THEN the gate checks count >= loop_fail_limit, so 3
                                //   = Prime intercepts only after the 3rd consecutive failed/hung
                                //   attempt on the SAME task finishes, right before a 4th starts.
                                //   (falls back to same_task_hang_limit when unset/null)
  "prime_max_rounds": 12,       // hard cap on Prime rounds per takeover/rescue (force-handback)
  "profile_name": null,         // resolved per §4.5: prime → oracle → worker → active
  "fallback_models": ["cp/claude-sonnet-4-6", "cp/haiku"]
                                // same failover logic as oracle; sibling list for dead-pool 429
}
```

- `spiral_threshold` drives the **in-iteration** detector (§4.1); `loop_fail_limit`
  drives the **loop-level** detector (§4.6). Both share `profile_name` +
  `prime_max_rounds`.
- `fallback_models` is per-tier (§4.8.2); each tier's list is independent. The
  driver reads each tier's array → CSV → passes as `--fallback-models` when
  invoking the runner for that tier.
- The driver tracks `PRIME_ITER_REASON` (one-shot, cleared every iter top) and
  `prime_rescue_attempted_for` (single-shot-per-task guard) in its loop state —
  see §4.6/§4.7. These are ephemeral loop state, not persisted across users.

- `profile_name` is persisted by `ralph_init.sh` from the resolved value (§4.5)
  the same way `oracle_profile_name` already is.
- `oracle_prime_conversation_id` is NOT a separate id — Prime drives the SAME
  worker conversation (that is the whole point), so there is no new conversation
  id to persist. The runner tracks `prime_active` / `prime_start_round` in memory
  for the duration of an iter only.

## 7. Hard isolation + safety requirements (non-negotiable)

1. `default_ralph_oracle_prime_profile` is stored in the SAME per-user
   `settings.json` under `agent_settings`, reusing the EXISTING generic
   `_read_user_profile_field` / `_write_user_profile_field` plumbing in
   `ralph_runner_profile.py` (add a `PRIME_FIELD` constant + thin
   `read_user_oracle_prime_profile` / `write_user_oracle_prime_profile`
   wrappers — do NOT duplicate path/normalize/atomic-write logic). Same
   path-traversal guard (`\A[a-z]+:[0-9]+\Z`), same atomic write.
2. Worker / Oracle / Prime fields are mutually independent — writing one never
   clobbers the others (the existing `set_profile_in_settings` already guarantees
   this; a test must assert all THREE coexist).
3. The takeover JWT is the user's own JWT — never another user's, never a
   service token. NEVER logged.
4. A user can only select their OWN profiles (per-user-namespaced; picker shows
   only the caller's profiles).
5. Prime profile, like the others, is validated at use; an unknown/deleted Prime
   profile falls back per §4.5 and NEVER crashes the loop (degrade to advisory if
   nothing resolves).
6. `prime_max_rounds` is a HARD cap — Prime can never run unbounded. A failed or
   erroring `switch_profile` degrades to the advisory, never aborts the iter.
7. Spiral detection state (BOTH altitudes) is per-conversation/per-loop (hence
   per-user) and lives only in the runner/driver process for the active loop —
   never shared, never persisted across users. `PRIME_ITER_REASON` and
   `prime_rescue_attempted_for` are per-loop ephemeral state.
8. **Loop-level Prime is single-shot per stuck task** (`prime_rescue_attempted_for`)
   and **`PRIME_ITER_REASON` is cleared at the top of every iteration's outcome
   dispatch** — together these guarantee no Prime-on-Prime spiral and that a
   normal iteration can never accidentally run as Prime (§4.7).
9. **Transient 429/5xx must NOT pause the loop** — the retry layer (§4.8.1)
   absorbs them; only an exhausted retry budget (after §4.8.2 failover) counts as
   a failure. A rate-limit blip or dead pool is never a "hard failure" while
   sibling models exist.
10. **Failover is model-only — never a credential swap.** The `fallback_models`
    list contains only MODEL STRINGS (e.g. `"cp/claude-sonnet-4-6"`), not keys or
    endpoints. The runner uses the SAME API key / base-url for all fallbacks in a
    tier (they are siblings on the same bridge — different model names, same
    auth). Do NOT add per-fallback key fields; this is not a multi-account
    credential system. NEVER log the API key during failover. Per-user isolation is
    unchanged: the fallback models run under the same user's JWT + sandbox as the
    primary (§3.3).

## 8. Tasks (each independently verifiable)

> Pure-logic + unit/script-test tasks (runnable unattended) first; deploy /
> live-verify (human-credential) last. Backend Python edits happen ONLY in
> `.pockethands-patches/v0/...` (AGENTS.md rule 1); verify with
> `python3 -m py_compile` + the patch's pytest. Bash changes in
> `.cursor/skills/ralph/scripts/`. NEVER edit backend Python on the Mac outside
> the overlay.

- [ ] T1 — Server setting accessor (pure logic + unit tests). In
  `.pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py` add a
  `PRIME_FIELD = "default_ralph_oracle_prime_profile"` constant + thin
  `read_user_oracle_prime_profile` / `write_user_oracle_prime_profile` wrappers
  delegating to the EXISTING generic `_read_user_profile_field` /
  `_write_user_profile_field`. Extend `project_ralph_profiles_get_response` to
  surface the prime field too. **Done when:** new accessors exist, worker/oracle
  unchanged, `py_compile` passes, and
  `tests/settings/test_default_ralph_runner_profile_setting.py` is extended to
  cover: set/get prime, blank→null, prime independent of worker AND oracle
  (all three coexist), path-traversal rejection.

- [ ] T2 — Surface prime on GET/PUT settings (pure logic + unit tests). Ensure
  `default_ralph_oracle_prime_profile` is accepted in the `agent_settings_diff`
  deep-merge on PUT (preserving siblings) and surfaced to the TOP LEVEL of GET
  `/settings`. **Done when:** a unit test asserts PUT
  `{agent_settings_diff:{default_ralph_oracle_prime_profile:"opus"}}` round-trips
  through GET as top-level `default_ralph_oracle_prime_profile:"opus"`, blank
  reads back null, and worker+oracle values are untouched. `py_compile`+pytest.

- [ ] T3 — Prime resolution + failover config scaffold (script test). In
  `ralph_init.sh` / config scaffold, persist the full `oracle_prime` block
  (`enabled`/`spiral_threshold`/`loop_fail_limit`/`prime_max_rounds`/`profile_name`/
  `fallback_models`), resolving `profile_name` per §4.5. Also scaffold
  `fallback_models: []` on the `runner` and `oracle` blocks. Set these defaults in
  BOTH the per-project `.ralph/config.json` AND the global
  `.cursor/skills/ralph/templates/config.json.tmpl` so new projects inherit them.
  **Done when:** a script test asserts: `oracle_prime.profile_name` resolves
  correctly (prime→oracle→worker→active chain); all three tiers have an explicit
  `fallback_models` key (empty list by default); both config sources carry the
  full block; and the `-high`/extended-thinking variant guidance (§4.8.2 note) is
  reflected by the default primary profile being the plain name, not `-high`.

- [ ] T4 — Spiral detection in the poll loop (bash + script test). In
  `ralph_runner_openhands.sh` `oh_poll_loop`, add the rolling signature tracker
  (§4.1) over events already fetched. Emit an internal "spiral declared" signal
  at `spiral_threshold`. **Done when:** a script test feeds a synthetic event
  sequence (3 identical `(tool,key)` action events) via the existing
  `RALPH_OH_CURL_BIN`/fixture seam and asserts a spiral is declared at the 3rd,
  but NOT for 2-in-a-row nor for 3 with a distinct action interleaved. `bash -n`.

- [ ] T5 — Takeover + handback via `switch_profile` (bash + script test). On a
  declared spiral with `oracle_prime.enabled` and a resolved prime profile: call
  `switch_profile(prime)`, send the takeover briefing, suspend detection; on
  parsing `RALPH_PRIME_HANDBACK:` OR hitting `prime_max_rounds`, call
  `switch_profile(worker)`, send the resume briefing, reset the counter. **Done
  when:** a script test (curl double) asserts the takeover POST carries the PRIME
  profile, the handback POST carries the WORKER profile, the briefings are sent
  in order, and the max-rounds backstop fires a forced handback. Errors from
  `switch_profile` degrade to the advisory (asserted). `bash -n` clean.

- [ ] T6 — Disabled / fallback parity (script test). With
  `oracle_prime.enabled=false` OR no prime profile resolvable, a spiral (EITHER
  altitude) injects the EXISTING advisory / takes the pre-Prime path and NEVER
  calls `switch_profile` and NEVER dispatches a loop-level rescue. **Done when:** a
  script test asserts zero `switch_profile` calls, zero rescue dispatches, and the
  pre-Prime behaviour is byte-for-byte preserved when disabled.

- [ ] T6a — **Loop-level spiral detection + threshold + config** (bash + script
  test). In `_loop_inner.sh`, hook the existing `same_task_hang_count` /
  `consecutive_failures` signals with **increment-AFTER-outcome, then check
  `count >= loop_fail_limit`** semantics (§4.6): when EITHER reaches
  `oracle_prime.loop_fail_limit` (**default 3**, falling back to
  `same_task_hang_limit` when unset) **on the same first-unchecked task text**,
  declare a loop-level spiral. Set `loop_fail_limit: 3` in BOTH the per-project
  `.ralph/config.json` scaffold (via `ralph_init.sh`) AND the global
  `.cursor/skills/ralph/templates/config.json.tmpl` so new projects inherit it.
  **Done when:** a script test asserts a loop-level spiral is declared exactly at
  the 3rd consecutive same-task hang/fail (NOT at the 2nd), the counter resets when
  a DIFFERENT task becomes first-unchecked or the task line is checked off, both
  config sources carry `loop_fail_limit: 3`, and the fallback (unset → uses
  `same_task_hang_limit`) holds. `bash -n` clean.

- [ ] T6b — **Loop-level Prime rescue dispatch** (bash + script test). On a
  declared loop-level spiral with `oracle_prime.enabled` + a resolved prime
  profile: set the one-shot `PRIME_ITER_REASON`, re-run the same iteration number
  with the **Prime profile as the worker from round 1** + the prepended rescue
  briefing (§4.6), capped by `prime_max_rounds`; record the stuck task in
  `prime_rescue_attempted_for` so it is **dispatched at most once per task**. On
  success, control returns to the cheap Worker for the next task; on Prime failure,
  fall through to the normal auto-skip/oracle path. **Done when:** a script test
  asserts: (a) the rescue iteration runs under the PRIME profile with the rescue
  briefing prepended; (b) it is dispatched at most ONCE for the same stuck task
  (a second consecutive failure does NOT re-dispatch — falls through); (c)
  `PRIME_ITER_REASON` is CLEARED at the top of the next outcome dispatch so a
  normal iter never inherits it; (d) in-iter spiral flags are NOT passed during the
  rescue iteration. `bash -n` clean.

- [ ] T6b2 — **CRITICAL ordering: auto-skip / hard-pause must not pre-empt Prime**
  (bash + script test). Implement §4.6.1 in `_loop_inner.sh`: (a) compute
  `auto_skip_allowed = (prime_disabled OR prime_already_tried_this_task)` and AND
  it into the existing auto-skip condition so auto-skip is suppressed until Prime
  has had its attempt; (b) evaluate the loop-level Prime gate BEFORE auto-skip,
  oracle-auto-escalate, and hard-pause on BOTH the hang path and the fail path;
  (c) when Prime is enabled, ensure `MAX_CONSECUTIVE_FAILURES > loop_fail_limit`
  (warn + clamp to `loop_fail_limit + 1` otherwise). **Done when:** a script test
  with `same_task_hang_limit=2`, `loop_fail_limit=3`, `MAX_CONSECUTIVE_FAILURES=5`,
  Prime enabled asserts the exact order **hang, hang, hang → Prime rescue → (Prime
  fails) → auto-skip** — and specifically that auto-skip does NOT fire at hang #2;
  the fail path asserts the Prime gate sits before oracle-escalate/hard-pause; the
  clamp test asserts a misconfigured `MAX_CONSECUTIVE_FAILURES <= loop_fail_limit`
  is warned + clamped so Prime still fires; and with Prime DISABLED the original
  auto-skip-at-`same_task_hang_limit` behaviour is byte-for-byte preserved.
  `bash -n` clean.

- [ ] T6c — **Retry (§4.8.1) + automatic model failover (§4.8.2)** (bash/py +
  unit tests — two sub-concerns, one task, test both). (a) **Retry:** add
  exponential-backoff retry (honoring `Retry-After`; retry on 429 + 5xx only;
  bounded count) to the runner's HTTP seam shared by oracle + Prime calls. A
  request that succeeds after retries is a SUCCESS and MUST NOT increment
  `consecutive_failures`; only an exhausted budget counts as a failure. (b)
  **Failover:** add `fallback_models` list param to the `chat_completion` function;
  build the ordered try-list `[primary] + fallbacks`; give each model its OWN
  per-model retry budget; when the primary exhausts its budget on a dead-pool `429`
  ("no live workers for model" in the response body — NOT on a `Retry-After` 429
  or any `4xx` or network fault), advance to the next sibling model and rebuild the
  request; bubble permanent errors immediately without advancing; skip failover on
  network faults. The driver reads `fallback_models` JSON array from config → CSV
  → passes as `--fallback-models` to the runner on ALL three tier invocations
  (worker, oracle, Prime). **Done when:** unit/script tests assert: (i) a 429 with
  `Retry-After` → backoff-retry, NO failover; (ii) a 429 "no live workers" (no
  `Retry-After`) exhausts per-model budget → advances to next fallback, which
  returns 200 → overall success, zero `consecutive_failures` increment; (iii) a
  `401` is NOT retried AND NOT failed-over; (iv) a network fault is NOT failed-over;
  (v) all three fallbacks exhausted → exactly one failure count. `bash -n` / pytest
  clean. Also assert the driver correctly passes the right tier's `fallback_models`
  array as `--fallback-models` to each runner invocation.

- [ ] T7 — Flutter settings service (Dart + unit tests). Add
  `default_ralph_oracle_prime_profile` to `UserSettings` (parse + normalize) and
  an `updateField` writer. **Done when:** `flutter analyze` clean for the file
  and a unit test (extend `test/features/settings/settings_service_test.dart`)
  covers parse + write + null, mirroring worker/oracle.

- [ ] T8 — Flutter UI: third picker (Dart + widget test). In
  `llm_profiles_screen.dart` add the "Oracle Prime model (rescuer)" tile with a
  "Same as Oracle" (null) top option + the §5 subtitle and the single group
  helper line; show the resolved/inherited caption per tile. **Done when:**
  `flutter analyze` clean; a widget test (extend
  `test/features/settings/llm_profiles/default_ralph_runner_profile_tile_test.dart`
  or add a sibling) asserts all THREE tiles render, the prime picker offers
  "Same as Oracle", selecting a profile writes its name, "Same as Oracle" writes
  null, and the three pickers are independent.

- [ ] T9 — Supervisor plumbs the prime profile (pytest, server-side).
  `ralph_supervisor.py::start_loop` reads all THREE settings for the JWT's user
  and passes the prime through to `ralph_init.sh` (new
  `--oracle-prime-model-override`), defaulting per §4.5. **Done when:**
  `test_ralph_supervisor.py` asserts the init argv carries all three overrides
  when all set, falls back correctly when prime/oracle are null, and never
  crashes on an unknown prime profile (falls back). `py_compile`+pytest.

- [ ] T10 — Guardrails: tell the Worker it'll be rescued (bash + template). In
  `ralph_init.sh`'s guardrail scaffold, add a short "Oracle Prime will take over
  if you spiral 3× — when you see a takeover/resume briefing, follow it" note so
  the Worker cooperates with handback. **Done when:** new projects' `guardrails.md`
  contains the note; an existing-project run picks it up on next iter.

- [ ] T11 — Docs. Write `pockethands/docs/RALPH_ORACLE_PRIME.md` documenting the
  three-tier model, `switch_profile` mechanism, **BOTH spiral altitudes**
  (in-iteration §4.1 + loop-level §4.6), the single-shot rescue + safeguards
  (§4.7), the 429/5xx retry fix (§4.8), handback + backstop, resolution/fallbacks,
  isolation guarantees, and the Homer parallel. Include the multi-altitude framing
  + the Shorebird real-incident example. Cross-link the Homer `ORACLE_PRIME.md`,
  the Oracle/Worker split doc, and this PRD. **Done when:** the doc exists, covers
  both altitudes, and cross-links all three.

- [ ] T12 — Rebuild + deploy + live verify (HUMAN-CREDENTIAL; defer if no prod
  access). Rebuild the overlay image per
  `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 (new tag, never reuse),
  deploy, restart. On a phone: set Worker=cheap, Oracle=mid, Oracle Prime=Opus.
  Verify BOTH altitudes live:
  - **In-iteration:** a task crafted so the cheap Worker repeats the same action
    3× within one iter → a `switch_profile` to Prime fires mid-iteration, Prime
    resolves it + emits `RALPH_PRIME_HANDBACK:`, `switch_profile` back to Worker —
    all inside the SAME conversation / SAME per-user sandbox.
  - **Loop-level (the key new case):** a task crafted so each iteration looks
    clean but the task never advances across iterations (e.g. a Shorebird-style
    project where the worker keeps running `flutter build` when only
    `shorebird release android` works) → after `loop_fail_limit` (default 3)
    consecutive same-task hangs/fails — i.e. 3 cheap-Worker attempts, with
    auto-skip NOT firing earlier — a loop-level Prime RESCUE iteration runs under
    the Prime profile from round 1 with the rescue briefing, Prime diagnoses the
    real blocker
    (wrong command, not a file edit), makes the task genuinely pass, and appends a
    lesson to `guardrails.md`; confirm it is dispatched **at most once** for that
    task, and that `PRIME_ITER_REASON` does not leak into the next normal iter.
  - **Reliability:** confirm a simulated 429 from the oracle/Prime endpoint is
    retried (not counted as a hard failure that pauses the loop).
  Confirm a second user's loop is entirely unaffected (no shared spiral state /
  sandbox / counters at EITHER altitude). **Done when:** image deployed + running,
  BOTH the in-iter takeover→handback cycle AND the loop-level rescue verified live
  in one user's isolated container, single-shot-per-task + no-leak confirmed,
  429-retry confirmed, isolation from a second user confirmed, report saved to
  `docs/test-reports/`. If prod access/JWT is unavailable unattended, raise
  `user_blocking` and DEFER.

## 9. Acceptance criteria

- LLM Settings shows THREE independent Ralph model pickers (Worker, Oracle,
  Oracle Prime), each with a short clear description, each independently
  changeable, all defaulting to the user's normal default model ("all default by
  default"). Worker→Oracle→Prime fallback chain works (§4.5).
- **In-iteration spiral:** when the Worker repeats the same action 3× in a row,
  Oracle Prime takes over the SAME conversation via `switch_profile`, fixes the
  blocker, and hands back (explicit sentinel OR `prime_max_rounds` backstop), all
  inside the user's isolated container.
- **Loop-level spiral (REQUIRED, new):** when the same task hangs/fails
  `loop_fail_limit` (**default 3**) iterations in a row with zero progress, the
  driver dispatches a single-shot Prime RESCUE iteration (Prime as worker from
  round 1 + rescue briefing + durable `guardrails.md` lesson) BEFORE auto-skipping
  the task — at most once per stuck task, with `PRIME_ITER_REASON` cleared every
  iteration so it never leaks into a normal iter.
- **Ordering invariant (REQUIRED):** with Prime enabled the exact order is
  **3 cheap-Worker attempts → 1 Prime rescue → (only if Prime also fails)
  auto-skip**. Auto-skip is suppressed until Prime has attempted the task, the
  Prime gate sits before auto-skip/oracle-escalate/hard-pause on both the hang and
  fail paths, and `MAX_CONSECUTIVE_FAILURES (default 5) > loop_fail_limit (3)` so
  the hard-pause never swallows Prime's turn. With Prime disabled, the original
  auto-skip behaviour is byte-for-byte preserved.
- **Reliability — retry + failover (§4.8):** transient 429/5xx are retried with
  backoff (honoring `Retry-After`) and do NOT pause the loop. A dead-pool 429 ("no
  live workers for model") triggers automatic failover to the next sibling in
  `fallback_models` (model-only, same key, same sandbox, same user JWT) — the loop
  survives a dead model pool without pausing. Auth/network faults are never
  failed-over. Plain primary model names are preferred over `-high` variants unless
  the variant's pool is confirmed provisioned.
- With Prime disabled or unresolvable, a spiral at EITHER altitude degrades to the
  existing advisory / pre-Prime path — byte-for-byte. A failed `switch_profile` or
  rescue never aborts the loop.
- Per-user isolation is preserved: Worker/Oracle/Prime all run under the same
  user JWT + sandbox; two users never share a sandbox, profile, conversation, or
  spiral counter.
- All unit/script/widget tests green; `flutter analyze` clean; backend
  `py_compile` + pytest green. Backend edits confined to `.pockethands-patches/v0/`.

## 10. Rollback

The prime field is additive + optional. To disable: ship a client build that
hides the prime picker (worker+oracle tiles unchanged) and/or set
`oracle_prime.enabled=false` server-side (spirals fall back to the advisory =
pre-Prime behaviour). No data migration; standard "redeploy previous
`:patches-vN` tag" image rollback per the runbook.

## 11. Relationship to Homer (Mac)

Homer shipped Oracle Prime on 2026-06-02 (`~/.cursor/skills/homer/ORACLE_PRIME.md`):
an in-process model swap in `homer_runner.py` with a `handback` tool and
`prime_max_rounds` backstop. The CONCEPT is identical (cheap worker does the
bulk; a strong model surgically fixes the stuck part on a spiral-of-3, then hands
back; hard rounds cap). The MECHANISM differs and MUST stay different: Homer
swaps the active endpoint inside its own Python loop (single-user Mac); GoCode/WSL
Ralph calls the OpenHands-native `switch_profile` on a per-user, JWT-isolated
server-side conversation, with the Mac-side runner detecting the spiral from the
event stream and driving handback (the runner, not the sandbox agent, owns
orchestration here). Keep them conceptually in sync; do not copy Homer's
in-process swap or `handback`-tool shape into the server.

**Both got the multi-altitude upgrade (2026-06-02).** Homer's loop-level spiral
detector hooks `same_task_hang_count` / `consecutive_failures` in its driver,
sets a one-shot `PRIME_ITER_REASON`, re-runs the same iteration with Prime as the
worker from round 1 (+ rescue briefing + `guardrails.md` lesson), single-shot per
task via `prime_rescue_attempted_for`, and added 429/5xx backoff retry in its HTTP
layer. This PRD ports that SAME loop-level algorithm into Ralph's `_loop_inner.sh`
driver (§4.6–4.8) — same signals, same one-shot/single-shot safeguards, same retry
intent — adapted to Ralph's per-user/JWT/`switch_profile` architecture. Keep the
loop-level algorithm conceptually in sync with Homer; keep the *mechanism*
(driver-level state + how the rescue iteration is launched) adapted to Ralph.
