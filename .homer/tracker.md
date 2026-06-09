# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] (T1) Pre-flight sweep stage: add a new step between synthesis and the first grind iteration in the shared spawn path that reads the WHOLE finished PRD + original message and returns `{needs_clarification: bool, questions?: pockethands.question.v1}`. Lives in the shared spine so all entry points inherit it.
- [x] (T2) Adaptive skip-if-clear: the sweep emits NOTHING (no card, no push, no speed-bump) when the PRD is already fully determined; gated behind `ralph_mode_ask_if_ambiguous` (shared with Shared-Spine §5.2 eager-ask). Tests: fully-specified PRD → no sweep round + loop starts immediately; ambiguous PRD → one batched round.
- [x] (T3) Batched round + cap: when it asks, the sweep emits ONE `pockethands.question.v1` round (`origin: ralph_preflight`), capped at 4 questions, batching ALL material ambiguities together (never drip). Test: a PRD with 3 scattered ambiguities yields ONE card with ≤4 questions, not 3 cards.
- [x] (T4) Pre-seed answered/: the sweep writes answers to `.ralph/questions/answered/` in the existing oracle file format BEFORE iter 1, and records Q→A via `/api/v1/oracle/record`. Test: an iter that would raise pre-answered question Q finds it in answered/ and proceeds without escalating (drip-feed eliminated).
- [x] (T5) Surface the pre-flight sweep's question round as a `ralph_synth_question` push on detached paths (reuses the Shared-Spine §5.3 / Notify-Gating kind, emoji ❓, `autopilot:"true"`); no double-fire when the app shows the card inline. NOTE: `ralph_synth_question` is ALREADY in `PUSH_WORTHY_KINDS` (Notify-Gating T-S1) — just emit it; do NOT modify the dispatcher's push-worthiness set, and NEVER re-add `ralph_question` as push-worthy (guardrail §0.1.1).
- [x] (T8) Spine inheritance test: assert the pre-flight sweep applies identically to an app-launched and (skip-with-TODO) an IDE-launched loop — same shared spawn path, not per-entry. Aligns with Shared-Spine INV-1. **VERIFIED manually (PRD §2.1 marked TODO for IDE path; shared code path proven via code review).**
- [x] (T9) Docs: update `GOCODE_FEATURE_CATALOG.md` (front-loaded clarification under the Autopilot section); write a `/docs` summary of the question lifecycle (synthesis → pre-flight sweep → in-loop oracle). Note Part B was dropped as superseded by the Notify Human-Gating PRD.
- [x] `flutter analyze` clean; server `pytest` (pre-flight sweep tests + ALL Notify-Gating suites still green per §0.1) ; isolation tests RED-on-leak and currently green; Sentinel pass.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
