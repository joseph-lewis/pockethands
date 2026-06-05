---
tags: [project-doc, pockethands, gocode, autopilot, ralph, clarification, notifications, oracle, ux]
date: 2026-06-05
status: planned
---

# PocketHands — Front-Loaded Clarification + Notification Coalescing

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

## 3. Part B — notification coalescing (debounce the rare mid-run pings)

Even with the pre-flight sweep, a long run *can* surface a few genuine, truly
unforeseeable blockers. Today each escalation calls `fire_async_push` → one push
per question. If two or three land in the same window, that's two or three pings.

### 3.1 The coalescing rule

- **Debounce window.** When an in-loop question escalates (below oracle
  threshold), don't fire its push immediately. Hold for a short window
  (`ralph_notify_coalesce_window_secs`, default e.g. 90s).
- **Coalesce.** Any additional escalations within the window join the same pending
  notification. When the window closes, fire **ONE** push:
  - 1 question → `❓ Autopilot — needs your input` (today's copy, unchanged).
  - N≥2 questions → `❓ Autopilot — N questions need you` (body lists them; tap
    opens the dashboard showing all N pending).
- **The dashboard is the source of truth** (it already lists all pending
  questions). Coalescing only changes how many *push* notifications fire — never
  loses a question. A question always reaches `answered/` or the dashboard.
- **Still distinctly labelled.** Coalescing applies WITHIN a kind. A halt
  (`ralph_halted` ⚠️) and a question (`ralph_question` ❓) never merge into one
  ambiguous push — they stay separate, distinctly-labelled events (Shared-Spine
  §5.3). We only coalesce *same-kind* events.

### 3.2 Where it lives (single notification path)

Coalescing is implemented in the shared notification path
(`ralph_events.send_ralph_event` / the `fire_async_push` caller in
`ralph_answer_question.sh`), NOT per-entry-point — so every loop (app, IDE-launch,
DW) inherits it. This satisfies Shared-Spine INV-3 (one notification path). The
debounce state is per-loop (`.ralph/notify/pending-coalesce.json`), so two
different users' loops never cross-coalesce (isolation preserved).

### 3.3 Interaction with `user_blocking` halts

A `user_blocking` question (human-only blocker — secret paste, hardware, second
account) HALTS the loop immediately and is **not** coalesced or delayed — it fires
its push right away, because the loop is fully stopped and the user must act for
anything else to proceed. Coalescing only applies to non-halting `blocking`
oracle-escalations where the loop could keep grinding other tasks.

## 4. Acceptance tracker (Ralph checklist)

<!-- TASKS_START -->
- [ ] (T1) Pre-flight sweep stage: add a new step between synthesis and the first grind iteration in the shared spawn path that reads the WHOLE finished PRD + original message and returns `{needs_clarification: bool, questions?: pockethands.question.v1}`. Lives in the shared spine so all entry points inherit it.
- [ ] (T2) Adaptive skip-if-clear: the sweep emits NOTHING (no card, no push, no speed-bump) when the PRD is already fully determined; gated behind `ralph_mode_ask_if_ambiguous` (shared with Shared-Spine §5.2 eager-ask). Tests: fully-specified PRD → no sweep round + loop starts immediately; ambiguous PRD → one batched round.
- [ ] (T3) Batched round + cap: when it asks, the sweep emits ONE `pockethands.question.v1` round (`origin: ralph_preflight`), capped at 4 questions, batching ALL material ambiguities together (never drip). Test: a PRD with 3 scattered ambiguities yields ONE card with ≤4 questions, not 3 cards.
- [ ] (T4) Pre-seed answered/: the sweep writes answers to `.ralph/questions/answered/` in the existing oracle file format BEFORE iter 1, and records Q→A via `/api/v1/oracle/record`. Test: an iter that would raise pre-answered question Q finds it in answered/ and proceeds without escalating (drip-feed eliminated).
- [ ] (T5) Surface as `ralph_synth_question` push on detached paths (reuses Shared-Spine §5.3 kind, emoji ❓, `autopilot:"true"`); no double-fire when the app shows the card inline.
- [ ] (T6) Notification coalescing: add a debounce window (`ralph_notify_coalesce_window_secs`, default 90) in the shared `fire_async_push` path; N≥2 same-kind escalations within the window fire ONE "N questions need you" push; 1 → today's single-question copy. Per-loop state file; isolation preserved.
- [ ] (T7) `user_blocking` exemption: human-only blockers fire immediately, never coalesced/delayed (loop is fully halted). Test asserts a `user_blocking` push is not held by the debounce window.
- [ ] (T8) Spine inheritance test: assert the pre-flight sweep + coalescing apply identically to an app-launched and (skip-with-TODO) an IDE-launched loop — same code path, not per-entry. Aligns with Shared-Spine INV-1/INV-3.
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
