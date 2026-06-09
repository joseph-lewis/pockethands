---
tags: [project-doc, pockethands, gocode, autopilot, ralph, clarification, notifications, oracle, ux]
date: 2026-06-05
revised: 2026-06-09
status: queued
owner: joseph-lewis
sequencing: "Build AFTER the Notify Human-Gating PRD (homer-20260609-230931). Part B (coalescing) MUST build on top of that PRD's _gate_and_dispatch + PUSH_WORTHY_KINDS, not the old fire_async_push path. See §0.1."
---

# PocketHands — Front-Loaded Clarification + Notification Coalescing

> **2026-06-09 REVISION NOTE (read first).** This PRD was authored 2026-06-05 and
> never ran. Since then a **Notify Human-Gating PRD** has been built (Homer loop
> `homer-20260609-230931`) which reworks the entire server notification gate. That
> changes Part B materially and adds a hard dependency. This revision:
> 1. Re-targets **Part B** to build ON TOP of the new gate (not the old
>    `fire_async_push`), since `ralph_question` is now demoted to **never-push**.
> 2. Adds **§0.1 — dependency + no-regression guardrails** so the loop that builds
>    this CANNOT undo the Notify Human-Gating work.
> 3. Leaves **Part A** (the high-value pre-flight clarification sweep) essentially
>    unchanged — it has zero overlap with the notify work.
> 4. Marks `status: queued` — this is queued to Homer to auto-advance AFTER the
>    Notify Human-Gating loop finishes cleanly (so Part B builds on its committed
>    output, never concurrently).

## 0.1 Dependency + NO-REGRESSION guardrails (2026-06-09)

**Hard dependency:** the **Notify Human-Gating PRD** must be SHIPPED before Part B
is built. It introduces these primitives in
`.pockethands-patches/v0/openhands/server/push/dispatcher.py`, and Part B builds on
them rather than reinventing or bypassing them:

- `PUSH_WORTHY_KINDS` frozenset + `_is_push_worthy(kind)` — and it **demotes
  `ralph_question` + `ralph_advanced` to NON-push info kinds** (logged, never FCM'd).
- `_gate_and_dispatch` — the SINGLE shared gate run by BOTH `/api/v1/notify/send`
  and `/api/v1/ralph/notify` (Notify-Gating INV-4: no second classifier).
- A per-`(user, project)` offline/quota-stall state machine with edge-triggered
  debounce (`ralph_waiting` → stalled → `ralph_resumed` re-arm; TTL safety valve).
- Foreground-presence suppression (`POST /api/v1/notify/presence`).

**NO-REGRESSION GUARDRAILS (no caveats — these are acceptance criteria):**

1. **Do NOT re-promote `ralph_question` to a push kind.** The Notify-Gating PRD
   intentionally made Oracle questions silent. Part B's coalescing applies ONLY to
   kinds that are ALREADY in `PUSH_WORTHY_KINDS` (the genuine human-needed events:
   `ralph_halted`/`awaiting_human`, `paused_max_failures`, `ralph_synth_question`,
   `ralph_completed`). It must NOT add `ralph_question` back to the push set.
2. **Coalesce INSIDE `_gate_and_dispatch`, after the gate, never around it.** The
   debounce wraps the dispatch of ALREADY-push-worthy, already-gate-passed events.
   It must run AFTER push-worthiness + presence-suppression + stall-state checks,
   so it can never resurrect a notification the gate suppressed.
3. **Do NOT touch the offline/quota-stall state machine or its edge-trigger.** The
   coalescing debounce is a SEPARATE, additive layer keyed on
   `(user, project, kind)`; it must not merge with, reset, or interfere with the
   stall machine's arm/disarm transitions.
4. **`user_blocking` halts still fire immediately** (Part B §3.3) — never held by
   the coalesce window. This is unchanged and reinforces Notify-Gating's intent.
5. **All Notify-Gating pytest suites must stay GREEN.** Part B adds new tests; it
   must not modify or weaken the Notify-Gating tests (foreground suppression,
   stall edge-trigger, push-worthiness). If a Notify-Gating test would need to
   change, STOP and raise a question — that's a regression signal.

**Net effect on Part B scope:** because `ralph_question` is now never-push, the
original "coalesce N question pushes → one" goal is mostly **already achieved** by
the Notify-Gating demotion. Part B's REMAINING value is narrower: coalesce
**multiple genuine, push-worthy human-needed events** that land in the same window
(e.g. two distinct `ralph_halted`/setup-question events) into ONE "N items need
you" push — using the new `_gate_and_dispatch` seam. See revised §3.

## 0. TL;DR / why this PRD exists

The operator's requirement, verbatim:

> "I just don't want the user to get a bunch of notifications once we hit a bunch
> of blockers. So if there are genuine blockers or questions or vagueness or lack
> of clarity, we need to make sure to clear it up and add context and answers
> **early on**, so there is less interruption further in the Autopilot / chat /
> Dynamic-Workflows process."

The principle: **front-load all clarification into ONE upfront round (only when
genuinely needed), then run quiet.** Ask everything you need before the loop
starts grinding — so the user answers once, walks away, and isn't drip-fed a
notification every time a later iteration trips over a new ambiguity.

An audit (2026-06-05) found the system is **half-built** for this:

- ✅ **Synthesis already batches.** `ralph_synthesis_prompt.md` says "Cap at 4
  questions per round. **Prefer ONE batched round.**" So the *initial* message→PRD
  step gathers ambiguity into a single card, not a drip.
- ✅ **The Oracle auto-answers** most in-loop questions (confidence ≥0.85) in the
  user's style, so most ambiguity never pings the user at all.
- ✅ **In-loop questions are "a last resort"** — `loop_body.md` step 12 tells the
  agent to proceed with a reasonable+reversible default instead of asking.
- ⚠️ **GAP — in-loop questions are drip-fed, one iteration at a time.** Each
  iteration handles one checkbox; when it hits ambiguity it writes *one* question
  and exits `RALPH_QUESTION`. The next fresh-context iteration can hit *another*
  ambiguity → *another* escalation → *another* push. There is **no upfront pass
  that scans the WHOLE finished PRD for all material ambiguity before the loop
  starts.** A PRD with 5 under-specified spots across 5 tasks can ping the user 5
  separate times over the run — exactly the drip-feed the operator wants gone.
- ⚠️ **GAP — escalations are not coalesced.** If multiple below-threshold
  questions escalate close together, each fires its own push
  (`fire_async_push` → `POST /api/v1/ralph/notify`, one per question). There is no
  debounce/coalescing into a single "N questions need you" notification.

### What this PRD delivers

1. **Adaptive pre-flight clarification sweep.** After the PRD is synthesized but
   **before** the loop starts grinding tasks, one pass reads the *entire* PRD and
   surfaces **all** material ambiguities as a **single batched question round**
   (reusing the existing `pockethands.question.v1` card + the 4-question cap).
   **Adaptive:** it decides — based on how much clarity the initial prompt already
   gave — whether *any* questions are needed. **If the PRD is already clear, it
   asks nothing and goes straight to running.** No round, no notification.
2. **Notification coalescing/debounce.** If multiple in-loop questions *do*
   escalate within a short window, coalesce them into **ONE** "N questions need
   you" push instead of N separate pings — preserving the distinct per-type labels
   from the Shared-Spine PRD (§5.3).
3. **Tie it to the single spine.** Both behaviours live in the shared spawn /
   oracle / notification path (per the Shared-Spine PRD invariants), so every
   entry point (app, IDE-launch, Dynamic-Workflows) inherits them for free.

> **Sequencing:** depends on the Shared-Spine PRD (for the `ralph_synth_question`
> push kind + the single-notification path) and benefits from the eager-ask change
> (§5.2 of that PRD). Build AFTER Shared-Spine, or fold the shared bits in if they
> land together. The pre-flight sweep itself is independent of IDE-launch and
> Dynamic-Workflows.

## 1. The exact problem, in the user's flow

**Without this PRD (today):**

1. User sends a vague message. Synthesis asks a batched round (good). PRD is
   written. Loop starts.
2. Iter 3 hits an ambiguity the synthesis round didn't cover (it was about a
   *later* task) → escalates → **push #1**. User answers.
3. Iter 7 hits a different ambiguity → escalates → **push #2**. User answers.
4. Iter 11 hits another → **push #3**. …and so on.

The user wanted to "set it and walk away," but got drip-fed three separate
interruptions hours apart — each one breaking their flow and making Autopilot feel
needy.

**With this PRD:**

1. User sends a vague message. Synthesis writes the PRD.
2. **Pre-flight sweep** reads the WHOLE PRD, finds the 3 material ambiguities
   across all tasks, asks them in **ONE** round (or asks nothing if the PRD is
   clear). User answers once, up front.
3. Loop runs through all tasks. The pre-answered ambiguities are already in
   `.ralph/questions/answered/`, so iters 3/7/11 read the answers and proceed —
   **zero mid-run interruptions** for things that could have been asked upfront.
4. If something *genuinely* unforeseeable comes up mid-run (rare), the Oracle
   handles it; only a true blocker escalates, and if several land together they're
   **coalesced into one push**.

## 2. Part A — the adaptive pre-flight clarification sweep

### 2.1 Where it runs (in the shared spine)

The sweep is a **new stage between synthesis and the first grinding iteration**,
inside the shared spawn path so EVERY entry point inherits it:

```
message → synthesize_prd_markdown()  →  [PRE-FLIGHT SWEEP]  →  _spawn_loop()/grind
              (or supplied PRD)              ▲ new                  loop iters 1..N
                                             │
                       reads the WHOLE PRD, decides if ANY
                       clarification is needed, asks ONE batched
                       round only if so — else passes straight through
```

It runs once per loop, on the **finished PRD** (not the raw message), so it can
see the full task list and catch ambiguity that's spread across multiple tasks —
the thing per-iteration questions can't see.

### 2.2 Adaptive: ask only when genuinely needed (operator's exact ask)

> Operator: "Decide at the time / based off the initial prompt how much clarity
> was given / how much is needed — if questions need to get asked for clarifying
> stuff. Otherwise if it doesn't need anything, don't ask anything."

So the sweep is **not** an unconditional extra round. It is a single LLM pass that:

1. Reads the finished PRD + the original user message.
2. Judges **how much clarity the user already gave.** If the request was specific
   and the PRD is fully determined → **emit NOTHING, return `needs_clarification:
   false`, and the loop starts immediately.** No card, no push, no speed-bump.
3. Only if there are **material, hard-to-reverse ambiguities** (same bar as the
   loop body's step-12 "irreversible / contradictory / must-invent-a-feature"
   test) → emit ONE `pockethands.question.v1` round (`origin: ralph_preflight`),
   capped at 4 questions, batching ALL of them together.
4. The user answers once; answers are written to `.ralph/questions/answered/`
   **before iter 1 runs**, so later iters read them and never re-ask.

The judging bar reuses the existing eager-ask threshold (Shared-Spine §5.2) and is
gated behind the same `ralph_mode_ask_if_ambiguous` flag — so "ask vs. don't" is a
single coherent policy across synthesis AND the sweep, dial-able by one flag.

### 2.3 Why a sweep AND synthesis questions (not redundant)

- **Synthesis questions** fire when the *raw message* is too vague to even write a
  good PRD (e.g. "build me a thing"). They shape WHAT the PRD says.
- **The pre-flight sweep** fires on the *finished PRD* — catching ambiguities that
  only become visible once the full task list exists (cross-task naming, an API
  shape referenced by task 5 but defined in task 2, an irreversible schema choice
  buried in one task). It's the "now that I see the whole plan, here's what I'd
  ask before grinding" pass.
- In the common case where synthesis already clarified everything, the sweep
  finds nothing and is a cheap no-op. They are **complementary, not duplicate** —
  and the same anti-spam principle (one batched round) governs both.

### 2.4 Pre-seeding the answered/ directory (the mechanism that kills drip-feed)

The sweep's answers are written to `.ralph/questions/answered/` using the SAME
file format the in-loop oracle uses (`loop_body.md` step 11 already says "check
`.ralph/questions/answered/` for prior answers… don't re-ask"). So:

- The pre-flight answers are indistinguishable from oracle/human answers to a
  grinding iteration — **no loop-body change required**; the existing "read
  answered/ first" behaviour does the work.
- An iteration that would have raised question Q now finds Q already answered and
  proceeds silently. That's the whole drip-feed fix: **move the questions earlier,
  pre-seed the answers, let the existing read-answered path absorb them.**
- The sweep also records its Q→A pairs via the existing `/api/v1/oracle/record`
  endpoint so the Learned Oracle keeps learning the user's style from upfront
  answers too (not just mid-loop ones).

### 2.5 What the user sees

- **Clear PRD:** nothing. Loop starts. First notification they get is "✅
  Autopilot — finished" (or a genuine unforeseeable blocker, rare).
- **Ambiguous PRD:** exactly ONE question card up front (labelled
  `❓ Autopilot — Setup question before starting`, the `ralph_synth_question` kind
  from Shared-Spine §5.3), then quiet until done.

Either way: **answer-once-then-walk-away**, which is the product promise.

## 3. Part B — notification coalescing (REVISED 2026-06-09: build on the new gate)

> **REVISED.** The original Part B (coalesce N `ralph_question` pushes → one) is
> now **mostly redundant**: the Notify Human-Gating PRD demoted `ralph_question`
> to a **never-push** info kind, so those pings no longer fire at all. The
> remaining, still-valuable Part B is narrower and MUST build on the new gate.
> Read §0.1 guardrails before implementing.

**What's left to coalesce:** genuine, **already-push-worthy human-needed events**
(`ralph_halted`/`awaiting_human`, `paused_max_failures`, `ralph_synth_question`,
`ralph_completed`). If two distinct such events land close together (e.g. a setup
question AND a halt-needs-human within seconds), that's two pings — Part B
debounces *same-kind* push-worthy events into ONE "N items need you" push.

### 3.1 The coalescing rule

- **Runs INSIDE `_gate_and_dispatch`, AFTER the gate (guardrail §0.1.2).** Only
  events that have already passed push-worthiness + foreground-suppression +
  stall-state checks are eligible. Coalescing can NEVER resurrect a suppressed or
  demoted notification.
- **Debounce window.** A push-worthy event isn't dispatched immediately; hold for
  a short window (`ralph_notify_coalesce_window_secs`, default e.g. 90s), keyed on
  `(user, project, kind)`.
- **Coalesce same-kind only.** Additional push-worthy events of the SAME kind
  within the window join the pending dispatch. When the window closes, fire ONE
  push:
  - 1 event → today's single-event copy (unchanged).
  - N≥2 → `⚠️ Autopilot — N items need you` (body lists them; tap opens the
    dashboard). Distinct kinds (`ralph_halted` ⚠️ vs `ralph_synth_question` ❓)
    NEVER merge — they stay separate, distinctly-labelled events (Shared-Spine
    §5.3 + Notify-Gating push-worthiness).
- **The dashboard is the source of truth.** Coalescing only changes how many
  *push* notifications fire — never loses an event; everything still lands on the
  dashboard / on disk.

### 3.2 Where it lives (the new single gate, NOT the old path)

Coalescing is implemented as an **additive layer inside `_gate_and_dispatch`**
(the single shared gate the Notify Human-Gating PRD created, run by BOTH
`/api/v1/notify/send` and `/api/v1/ralph/notify`). It does **NOT** live in the old
`ralph_events.send_ralph_event` / `fire_async_push` path (that path is superseded
by the gate). This satisfies Notify-Gating INV-4 (one classifier) and Shared-Spine
INV-3 (one notification path). The debounce state is per-`(user, project, kind)`,
separate from the stall state machine (guardrail §0.1.3), so users never
cross-coalesce (isolation preserved).

### 3.3 Interaction with `user_blocking` halts

A `user_blocking` halt (human-only blocker — secret paste, hardware, second
account) fires its push **immediately**, never held by the coalesce window
(guardrail §0.1.4). The loop is fully stopped; the user must act. Coalescing only
batches non-halting push-worthy events that arrive close together.

## 4. Acceptance tracker (Ralph checklist)

<!-- TASKS_START -->
- [ ] (T1) Pre-flight sweep stage: add a new step between synthesis and the first grind iteration in the shared spawn path that reads the WHOLE finished PRD + original message and returns `{needs_clarification: bool, questions?: pockethands.question.v1}`. Lives in the shared spine so all entry points inherit it.
- [ ] (T2) Adaptive skip-if-clear: the sweep emits NOTHING (no card, no push, no speed-bump) when the PRD is already fully determined; gated behind `ralph_mode_ask_if_ambiguous` (shared with Shared-Spine §5.2 eager-ask). Tests: fully-specified PRD → no sweep round + loop starts immediately; ambiguous PRD → one batched round.
- [ ] (T3) Batched round + cap: when it asks, the sweep emits ONE `pockethands.question.v1` round (`origin: ralph_preflight`), capped at 4 questions, batching ALL material ambiguities together (never drip). Test: a PRD with 3 scattered ambiguities yields ONE card with ≤4 questions, not 3 cards.
- [ ] (T4) Pre-seed answered/: the sweep writes answers to `.ralph/questions/answered/` in the existing oracle file format BEFORE iter 1, and records Q→A via `/api/v1/oracle/record`. Test: an iter that would raise pre-answered question Q finds it in answered/ and proceeds without escalating (drip-feed eliminated).
- [ ] (T5) Surface as `ralph_synth_question` push on detached paths (reuses Shared-Spine §5.3 kind, emoji ❓, `autopilot:"true"`); no double-fire when the app shows the card inline. NOTE: `ralph_synth_question` MUST already be in `PUSH_WORTHY_KINDS` (Notify-Gating T-S1) — verify, do not re-add `ralph_question`.
- [ ] (T6) Notification coalescing (REVISED): add a debounce window (`ralph_notify_coalesce_window_secs`, default 90) INSIDE `_gate_and_dispatch` (the Notify-Gating shared gate), running AFTER push-worthiness + presence + stall-state checks. N≥2 SAME-KIND already-push-worthy events within the window fire ONE "N items need you" push; 1 → today's single-event copy. State keyed on `(user, project, kind)`, SEPARATE from the stall state machine. Pytest: 2 distinct `ralph_halted` within window → 1 push; a demoted `ralph_question` is NEVER coalesced or pushed (it was gated out upstream).
- [ ] (T6b) NO-REGRESSION (guardrail §0.1): all Notify Human-Gating pytest suites (push-worthiness, foreground suppression, stall edge-trigger) stay GREEN unmodified; `ralph_question` stays NON-push; coalescing never resurrects a gate-suppressed event. Pytest asserts the full Notify-Gating matrix still passes alongside the new coalesce tests.
- [ ] (T7) `user_blocking` exemption: human-only blockers fire immediately, never coalesced/delayed (loop is fully halted). Test asserts a `user_blocking` push is not held by the debounce window.
- [ ] (T8) Spine inheritance test: assert the pre-flight sweep + coalescing apply identically to an app-launched and (skip-with-TODO) an IDE-launched loop — same code path (the single `_gate_and_dispatch`), not per-entry. Aligns with Shared-Spine INV-1/INV-3 + Notify-Gating INV-4.
- [ ] (T9) Docs: update `GOCODE_FEATURE_CATALOG.md` (front-loaded clarification + coalescing under the Autopilot section); write a `/docs` summary of the question lifecycle (synthesis → pre-flight sweep → in-loop oracle → coalesced escalation).
- [ ] `flutter analyze` clean; server `pytest` (sweep + coalescing tests) green; isolation tests RED-on-leak and currently green; Sentinel pass.
<!-- TASKS_END -->

## 5. Risks / open questions

- **Don't over-ask.** The sweep must default to silence. The failure mode to avoid
  is turning every loop into a quiz. The bar is the loop body's step-12
  "irreversible / contradictory / must-invent" test, NOT "anything I'm 100% sure
  about." Tune via `ralph_mode_ask_if_ambiguous` and watch real runs.
- **Latency.** The sweep is one extra LLM pass before grinding. For a clear PRD it
  should be a fast "no questions" judgment. Keep its prompt tight; consider a cheap
  model for the judge step if the user's profile allows.
- **Coalescing must never lose a question.** The dashboard is the source of truth;
  the debounce only batches *pushes*. A crash mid-window must still leave the
  pending questions on the dashboard (they're already on disk in `pending/`).
- **Window tuning.** 90s is a guess. Too long delays a genuine blocker; too short
  defeats coalescing. Make it a flag and revisit with real telemetry.
- **Sequencing.** Reuses the `ralph_synth_question` push kind from Shared-Spine
  §5.3. If this PRD lands first, add that kind here; if Shared-Spine lands first,
  just consume it. Tracker T5 references it either way.

## 6. Estimated effort

Small–medium (~1.5–2 days). The pre-flight sweep is one new stage reusing the
existing question schema + answered/ mechanism (most of the plumbing exists). The
coalescing is a debounce wrapper around the one existing push call. The bulk of the
value is the *adaptive skip-if-clear* judgment (so we don't add friction to clear
PRDs) and the tests proving drip-feed is eliminated. Payoff: the literal
"answer-once-then-walk-away" experience the operator is asking for.
