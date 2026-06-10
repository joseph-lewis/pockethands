---
tags: [project-doc, pockethands, gocode, autopilot, ralph, clarification, notifications, oracle, ux]
date: 2026-06-05
revised: 2026-06-09
status: queued
owner: joseph-lewis
sequencing: "Part A only. Build AFTER the Notify Human-Gating PRD (homer-20260609-230931) so it inherits the shipped ralph_synth_question push-worthy kind and the new notification gate. Part B (coalescing) was DROPPED as superseded — see §3. See §0.1 for the no-regression guardrails."
---

# PocketHands — Front-Loaded Clarification (Part A; Part B coalescing dropped)

> **2026-06-09 REVISION NOTE (read first).** This PRD was authored 2026-06-05 and
> never ran. Since then a **Notify Human-Gating PRD** has been built (Homer loop
> `homer-20260609-230931`) which reworks the entire server notification gate. That
> makes Part B largely redundant. This revision:
> 1. **DROPS Part B** (notification coalescing) — it is ~90% subsumed by the
>    Notify Human-Gating work (which silences `ralph_question`, debounces stalls,
>    and adds the genuine halt push). The only remaining sliver (coalescing
>    multiple *distinct* push-worthy events) is a rare edge case not worth editing
>    the dispatcher the Notify work owns. See §3 for the full superseded-by table.
> 2. Adds **§0.1 — no-regression guardrails** so building Part A's one push
>    interaction (`ralph_synth_question`) CANNOT undo the Notify Human-Gating work.
> 3. Leaves **Part A** (the high-value pre-flight clarification sweep) as the sole
>    deliverable — it has zero overlap with the notify work.
> 4. Marks `status: queued` — queued to Homer to auto-advance AFTER the Notify
>    Human-Gating loop finishes cleanly, so Part A inherits the shipped gate +
>    `ralph_synth_question` kind and never runs concurrently.

## 0.1 Dependency + NO-REGRESSION guardrails (2026-06-09)

**Hard dependency:** the **Notify Human-Gating PRD** must be SHIPPED before this
runs (it's queued to auto-advance after that loop). It introduces these primitives
in `.pockethands-patches/v0/openhands/server/push/dispatcher.py`; Part A **consumes
them as-is and must not modify them**:

- `PUSH_WORTHY_KINDS` frozenset + `_is_push_worthy(kind)` — which **demotes
  `ralph_question` + `ralph_advanced` to NON-push info kinds** (logged, never FCM'd)
  and keeps `ralph_synth_question` push-worthy.
- `_gate_and_dispatch` — the SINGLE shared gate run by BOTH `/api/v1/notify/send`
  and `/api/v1/ralph/notify` (Notify-Gating INV-4: no second classifier).
- A per-`(user, project)` offline/quota-stall state machine (edge-triggered).
- Foreground-presence suppression (`POST /api/v1/notify/presence`).

Part A's ONLY interaction with the notification surface is that the pre-flight
sweep emits a `ralph_synth_question` push when (and only when) it asks a round.
That kind is ALREADY push-worthy and gated correctly by the Notify work — so Part A
just emits it and lets the gate decide delivery.

**NO-REGRESSION GUARDRAILS (no caveats — these are acceptance criteria):**

1. **Do NOT modify `PUSH_WORTHY_KINDS` or `_is_push_worthy`.** In particular, NEVER
   re-promote `ralph_question` to a push kind — the Notify-Gating PRD deliberately
   made Oracle questions silent. The sweep uses the existing, already-push-worthy
   `ralph_synth_question` kind; it adds NO new push kinds.
2. **Do NOT touch `_gate_and_dispatch`, the foreground-presence store, or the
   offline/quota-stall state machine.** Part A is a synthesis→spawn-time stage; it
   has no business editing the dispatcher's delivery logic. Emit the existing kind
   and stop.
3. **All Notify-Gating pytest suites must stay GREEN, unmodified** (push-worthiness,
   foreground suppression, stall edge-trigger). If any Notify-Gating test would
   need to change, STOP and raise a question — that's a regression signal.
4. **No double-fire.** When the app shows the sweep's question card inline, don't
   also push redundantly — reuse the existing `ralph_synth_question` no-double-fire
   behaviour the Notify/Shared-Spine work already established.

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
2. **Tie it to the single spine.** The sweep lives in the shared spawn path (per
   the Shared-Spine PRD invariants), so every entry point (app, IDE-launch,
   Dynamic-Workflows) inherits it for free.

> ~~**Notification coalescing/debounce.**~~ **DROPPED 2026-06-09** — superseded by
> the Notify Human-Gating PRD (which silences `ralph_question`, edge-debounces
> stalls, and adds the genuine halt push). See §3 for the full breakdown.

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

## 3. Part B — notification coalescing — **DROPPED 2026-06-09 (superseded)**

> **DROPPED.** Part B is removed from this PRD. After verifying against the
> **Notify Human-Gating PRD** (Homer loop `homer-20260609-230931`, shipped before
> this runs), Part B is ~90% subsumed and the remaining sliver is a rare edge case
> that isn't worth operating inside the dispatcher.py blast radius the Notify work
> owns. Decision locked with the operator 2026-06-09.

**Why dropped — what the Notify-Gating PRD already covers:**

| Part B's original promise | Status |
|---|---|
| Stop `ralph_question` pushes (the main drip-feed) | ✅ **Covered** — Notify-Gating demotes `ralph_question` to a **never-push** info kind (T-S1, double-defense: caller stops emitting + server demotes). The drip is already gone. |
| Debounce repeated offline/quota stall pings | ✅ **Covered** — Notify-Gating's edge-triggered `ralph_waiting` stall state machine (§6): one push on the stall edge, silent until recovery→re-stall. |
| `user_blocking` halts fire immediately | ✅ **Covered** — Notify-Gating ADDS the previously-missing halt push (§4.2). |
| Coalesce N *distinct push-worthy* events landing together → ONE "N items need you" push | ❌ **Not covered** — but this is the only gap, and it's a **rare** case (a loop almost always halts on ONE thing; with `ralph_question` silenced and stalls debounced, 2+ distinct push-worthy events in the same window is uncommon). **Not worth the regression risk** of editing the gate the Notify work owns. |

**If multi-event coalescing is ever wanted**, it should be a **separate, later PRD**
that builds purely additively on the *shipped* `_gate_and_dispatch` — never bundled
with other work that has to touch the same file. For now: **out of scope.**

This PRD is therefore **Part A only** — the adaptive pre-flight clarification sweep,
which has **zero overlap** with the notification work.

## 4. Acceptance tracker (Ralph checklist)

<!-- TASKS_START -->
- [ ] (T1) Pre-flight sweep stage: add a new step between synthesis and the first grind iteration in the shared spawn path that reads the WHOLE finished PRD + original message and returns `{needs_clarification: bool, questions?: pockethands.question.v1}`. Lives in the shared spine so all entry points inherit it.
- [ ] (T2) Adaptive skip-if-clear: the sweep emits NOTHING (no card, no push, no speed-bump) when the PRD is already fully determined; gated behind `ralph_mode_ask_if_ambiguous` (shared with Shared-Spine §5.2 eager-ask). Tests: fully-specified PRD → no sweep round + loop starts immediately; ambiguous PRD → one batched round.
- [ ] (T3) Batched round + cap: when it asks, the sweep emits ONE `pockethands.question.v1` round (`origin: ralph_preflight`), capped at 4 questions, batching ALL material ambiguities together (never drip). Test: a PRD with 3 scattered ambiguities yields ONE card with ≤4 questions, not 3 cards.
- [ ] (T4) Pre-seed answered/: the sweep writes answers to `.ralph/questions/answered/` in the existing oracle file format BEFORE iter 1, and records Q→A via `/api/v1/oracle/record`. Test: an iter that would raise pre-answered question Q finds it in answered/ and proceeds without escalating (drip-feed eliminated).
- [ ] (T5) Surface the pre-flight sweep's question round as a `ralph_synth_question` push on detached paths (reuses the Shared-Spine §5.3 / Notify-Gating kind, emoji ❓, `autopilot:"true"`); no double-fire when the app shows the card inline. NOTE: `ralph_synth_question` is ALREADY in `PUSH_WORTHY_KINDS` (Notify-Gating T-S1) — just emit it; do NOT modify the dispatcher's push-worthiness set, and NEVER re-add `ralph_question` as push-worthy (guardrail §0.1.1).
- [ ] (T8) Spine inheritance test: assert the pre-flight sweep applies identically to an app-launched and (skip-with-TODO) an IDE-launched loop — same shared spawn path, not per-entry. Aligns with Shared-Spine INV-1.
- [ ] (T9) Docs: update `GOCODE_FEATURE_CATALOG.md` (front-loaded clarification under the Autopilot section); write a `/docs` summary of the question lifecycle (synthesis → pre-flight sweep → in-loop oracle). Note Part B was dropped as superseded by the Notify Human-Gating PRD.
- [ ] `flutter analyze` clean; server `pytest` (pre-flight sweep tests + ALL Notify-Gating suites still green per §0.1) ; isolation tests RED-on-leak and currently green; Sentinel pass.
<!-- TASKS_END -->

## 5. Risks / open questions

- **Don't over-ask.** The sweep must default to silence. The failure mode to avoid
  is turning every loop into a quiz. The bar is the loop body's step-12
  "irreversible / contradictory / must-invent" test, NOT "anything I'm 100% sure
  about." Tune via `ralph_mode_ask_if_ambiguous` and watch real runs.
- **Latency.** The sweep is one extra LLM pass before grinding. For a clear PRD it
  should be a fast "no questions" judgment. Keep its prompt tight; consider a cheap
  model for the judge step if the user's profile allows.
- **Sequencing.** Reuses the `ralph_synth_question` push kind — which is now SHIPPED
  and push-worthy via the Notify Human-Gating PRD. Just consume it (do NOT modify
  the dispatcher's push-worthiness set — guardrail §0.1.1). Tracker T5 references it.
- **(Part B coalescing removed.)** The original coalescing risks (lose-a-question,
  window tuning) no longer apply — Part B was dropped as superseded. If multi-event
  coalescing is ever revisited, it gets its own PRD on top of the shipped gate.

## 6. Estimated effort

Small (~1–1.5 days now that Part B is dropped). The pre-flight sweep is one new
stage reusing the existing question schema + answered/ mechanism (most of the
plumbing exists). The bulk of the value is the *adaptive skip-if-clear* judgment
(so we don't add friction to clear PRDs) and the tests proving drip-feed is
eliminated. Payoff: the literal "answer-once-then-walk-away" experience the
operator is asking for.
