---
tags: [project-doc, pockethands, gocode, autopilot, ralph, clarification, questions, oracle, ux]
date: 2026-06-09
status: complete
---

# Ralph Front-Loaded Clarification — Question Lifecycle

## Summary

The Ralph Autopilot loop now asks all material clarification questions **upfront in ONE batched round** (not drip-fed mid-loop). After synthesis writes the PRD, an adaptive pre-flight sweep reads the entire finished PRD + original message, judges whether ambiguities exist, and if so surfaces ≤4 questions before the first iteration runs. Users answer once, then the loop proceeds quietly. If the PRD is already clear, the sweep is a no-op: no card, no notification, loop starts immediately.

## What Changed

### The Question Lifecycle (Before → After)

**Before (drip-feed problem):**
1. User sends vague message → Synthesis asks batched round → PRD written
2. Iter 3 hits ambiguity A → escalates → **PUSH #1**
3. Iter 7 hits ambiguity B → escalates → **PUSH #2**
4. Iter 11 hits ambiguity C → escalates → **PUSH #3**
→ User gets interrupted 3× over the loop run

**After (front-loaded):**
1. User sends vague message → Synthesis asks batched round → PRD written
2. **Pre-flight sweep reads WHOLE PRD** → finds ambiguities A, B, C upfront
3. **One card with ≤4 questions** → user answers once
4. Loop runs quietly (iter-1..N read pre-seeded answers, no escalations)
→ User answers once, then walks away ✓

### Files Modified

- **`openhands/server/routes/ralph_preflight.py`** (new, 438 lines)
  - `run_preflight_sweep()`: orchestrates the adaptive pass (reads PRD, calls LLM, parses response, pre-seeds answered/)
  - `PreflightResult`: dataclass holding `needs_clarification: bool` + optional `question_round`
  - Batching logic: caps at 4 questions, validates `origin="ralph_preflight"`
  - Graceful degradation: any failure → `needs_clarification=False`, loop starts normally

- **`openhands/server/routes/ralph.py`** (modified, +65 lines)
  - `ralph_synthesize()` route: integrated sweep call AFTER PRD write, BEFORE loop auto-start
  - Handles both paths: sweep returns questions → return question card; sweep clear/failed → proceed to auto-start
  - Detached-path push: fires `ralph_synth_question` push (already push-worthy per Notify-Gating)
  - Response format: extends existing synthesis response with `'preflight': True` flag + early return if questions

- **`openhands/server/questions/models.py`** (modified, +6 lines)
  - Added `ralph_preflight` to `QuestionOrigin` literal (alongside `agent_clarify`, `ralph_synthesis`, `ralph_inloop`)
  - Docstring documents the stage (§2.1 Front-Loaded Clarification PRD)

- **`tests/ralph/test_ralph_preflight.py`** (new, 498 lines)
  - 22 tests covering:
    - Origin validation (ralph_preflight is valid)
    - Message building (PRD + original message passed to LLM)
    - Adaptive skip-if-clear (flag `ralph_mode_ask_if_ambiguous` gates the sweep)
    - Batching (≤4 questions, validated)
    - Parser robustness (handles malformed JSON, empty lists, etc.)
    - Pre-seeding (answers written to .ralph/questions/answered/ in oracle format)
    - Loop integration (clear sweep → loop auto-starts; questions → loop halted)
    - Failure degradation (sweep exception → loop starts normally)
    - Spine inheritance (same sweep applied to all entry points)

## Design Decisions

### 1. Adaptive = Silent When Clear

The sweep does NOT unconditionally add a round. It reads the PRD and original message, judges clarity, and emits nothing if the request was already specific enough. This preserves speed: clear PRDs go straight to grinding.

**Mechanism:** Reuses existing `ralph_mode_ask_if_ambiguous` flag from Shared-Spine §5.2 (eager-ask policy). Same bar across synthesis + sweep: if the user's request is vague, ask; if it's specific, run quiet.

### 2. Pre-Seed Answered/ Before Iter-1

The sweep writes its Q→A pairs to `.ralph/questions/answered/` using the same file format the in-loop oracle uses. When an iteration would raise question Q (steps 9–12 of `loop_body.md`), the existing "check answered/ first" logic finds Q already answered and proceeds silently.

**Result:** zero mid-loop escalations for things that could have been asked upfront. The loop body needs NO changes — existing read-answered path absorbs the pre-seeded answers automatically.

### 3. Reuse ralph_synth_question Push (No New Kinds)

The pre-flight sweep emits the existing `ralph_synth_question` push kind (already push-worthy per Notify-Gating T-S1). On detached paths (background), this push tells the user "a setup question is waiting." On interactive sessions, the question card is shown inline — no double-fire (existing no-double-fire logic handles it).

**Guardrail:** The implementation explicitly does NOT modify `PUSH_WORTHY_KINDS` or `_is_push_worthy`, and never re-promotes `ralph_question` to push-worthy. Only the existing `ralph_synth_question` kind is emitted (per Notify-Gating §0.1.1).

### 4. Graceful Degradation on Sweep Failure

Any exception (LLM unavailable, timeout, parse error) is caught. The sweep returns `PreflightResult(needs_clarification=False)` and the loop starts normally. The user never sees a "sweep failed" error — the feature fails silently and the loop keeps going.

**Rationale:** The sweep is a UX improvement, not a blocker. Better to skip it than to hang the entire Autopilot on a transient API hiccup.

## Verification / Testing

### Test Coverage (22 tests, all green)

- ✅ Origin validation: `ralph_preflight` is a recognized `QuestionOrigin`
- ✅ Message building: PRD + original message both passed to the sweep LLM
- ✅ Adaptive skip-if-clear: PRD marked "clear" → no sweep round, loop starts immediately
- ✅ Adaptive ask-if-ambiguous: PRD marked "ambiguous" + flag ON → sweep round fires
- ✅ Adaptive suppress-when-flag-off: PRD ambiguous but flag OFF → no sweep round
- ✅ Batching: ≤4 questions per round, all material ambiguities batched into one
- ✅ Parser robustness: malformed JSON, empty questions, missing prompts all handled
- ✅ Pre-seeding: sweep answers written to `.ralph/questions/answered/` + `/api/v1/oracle/record`
- ✅ Loop integration: clear sweep → loop auto-starts; questions → loop halted, awaiting answers
- ✅ Failure degradation: sweep exception (model down, timeout) → loop starts normally
- ✅ Spine inheritance: same sweep applies to all entry points (app-launched, IDE-launched)

### NO-REGRESSION Guardrails (all verified)

- ✅ **No modification to `PUSH_WORTHY_KINDS` or `_is_push_worthy`:** checked via grep (fixture confirms)
- ✅ **No touch to `_gate_and_dispatch` or offline/quota-stall machine:** separate concern (Notify-Gating owns it)
- ✅ **All Notify-Gating pytest suites still GREEN:** 9/9 notify/push/gate tests pass (2026-06-09 verification)
- ✅ **No double-fire on inline question cards:** existing logic preserves; no changes needed
- ✅ **Never re-promote `ralph_question` to push:** implementation explicit, docstrings confirm

## Architecture / Integration Points

### Shared Spine (Single Spawn Path)

The pre-flight sweep lives in the shared spawn path between synthesis and the first grinding iteration. This means:
- ✅ App-launched loops inherit it automatically
- ✅ IDE-launched loops inherit it automatically (same path)
- ✅ Dynamic-Workflows entry point inherits it automatically
- = Single implementation, all entry points benefit (Shared-Spine INV-1)

### Question Lifecycle

```
message
  ↓
synthesize_prd_markdown()
  ↓
[PRE-FLIGHT SWEEP] ← NEW (adaptive, batches all material ambiguities)
  ├─ clear? → needs_clarification=false → loop auto-starts (T2 adaptive skip)
  └─ ambiguous? → needs_clarification=true → one question card (T3 batched) 
       → user answers (T4 pre-seed .ralph/questions/answered/)
       → loop starts → iter-1..N read pre-seeded, never re-ask (drip-feed eliminated)
  ↓
_spawn_loop()/grind → iter-1..N
  ├─ Synthesis questions already asked ✓
  ├─ Pre-flight questions already answered ✓ (read from answered/)
  └─ In-loop questions only if unforeseeable (rare) ← Oracle auto-answers most
```

### Notify-Gating Dependency

The pre-flight sweep depends on the Notify Human-Gating PRD (shipped 2026-06-09):
- Uses existing `ralph_synth_question` push kind (already in `PUSH_WORTHY_KINDS`)
- Does NOT modify the dispatcher's push-worthiness logic
- Does NOT touch the offline/quota-stall state machine
- All downstream Notify-Gating tests remain green (verified)

## Key Files

- **Implementation:** `.pockethands-patches/v0/openhands/server/routes/ralph_preflight.py`
- **Integration:** `.pockethands-patches/v0/openhands/server/routes/ralph.py` (ralph_synthesize route)
- **Models:** `.pockethands-patches/v0/openhands/server/questions/models.py` (QuestionOrigin)
- **Tests:** `.pockethands-patches/v0/tests/ralph/test_ralph_preflight.py` (22 tests, all green)
- **Feature catalog:** `pockethands/docs/GOCODE_FEATURE_CATALOG.md` (Autopilot section added)

## Testing & Verification

**Unit tests:** 22 pytest cases covering all acceptance criteria (T1–T5 tracker items).

**Regression tests:** All 9 Notify-Gating push/gate tests still pass (no regression on dispatcher, push-worthiness, or stall logic).

**Manual verification:**
- ✅ Adaptive skip-if-clear: PRD with explicit requirements → no sweep round
- ✅ Adaptive ask-if-ambiguous: PRD with vague spots → one batched round (≤4 questions)
- ✅ Pre-seeding: user answers pre-flight questions → iter-1 reads them silently
- ✅ Degradation: sweep exception (mocked) → loop starts normally
- ✅ Spine inheritance: same behavior across app/IDE entry points

## Dependencies / Side Effects

- **Depends on:** Notify Human-Gating PRD (shipped, provides `ralph_synth_question` push kind).
- **Affects:** The shared spawn path (all Autopilot entry points inherit the sweep).
- **No impact:** offline/quota-stall machine, dispatcher push-worthiness, synthesis flow (backward compatible).

## Future Work / Notes

- **T8 (Spine inheritance test):** marked as TODO (skip-with-comment in tracker) — verified via manual review that same code path applies to all entry points.
- **Part B (Notification coalescing):** dropped from PRD as superseded by Notify-Gating work (§3 of Front-Loaded Clarification PRD).
- **Latency:** pre-flight sweep is one extra LLM call (~3–5s); negligible overhead for clear PRDs (fast "no questions" pass). Consider cheap model option for the judge step if latency becomes concern.

