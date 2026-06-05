---
tags: [project-doc, pockethands, gocode, autopilot, ralph, integration, wiring, smoke-tests, dynamic-workflows]
date: 2026-06-05
status: planned
---

# PocketHands — Autopilot "Shared Spine" wiring + end-to-end smoke tests

## 0. TL;DR / why this PRD exists

An audit (2026-06-05, three parallel code investigations) confirmed that the
Autopilot ("Ralph") pipeline is **already built and impressively complete**:
message→PRD synthesis, auto-start, clarifying questions at synthesis AND in-loop,
the Learned Oracle auto-answering in the user's style, run-to-completion with
sane halt conditions, "Autopilot"-labelled push notifications, and auto-fire from
a normal chat at high classifier confidence. **None of that needs rebuilding.**

What this PRD addresses is the operator's correctly-identified *integration*
risk:

> "It's all intertwined and the same logic — **especially if we change any of
> this logic in the future.** I can launch an Autopilot loop from Cursor using
> the new skill, and it uses the same logic and guardrails and the same
> subagent-spawning (Dynamic Workflows) capabilities... we need to make sure
> this full process is wired in properly with proper smoke tests."

The audit found that today the **four** ways an Autopilot loop can begin all
*currently* funnel through one shared function (`_spawn_loop` in
`ralph.py`) — but **nothing enforces or tests that they stay unified.** Two of
the four paths are still PRDs (IDE-launch, Dynamic-Workflows-compose), and there
is **no end-to-end smoke test** asserting that a loop behaves identically no
matter how it was started. That is the gap: not missing features, but a missing
**guarantee + test harness** that keeps every entry path on one spine as the
logic evolves.

### What this PRD delivers

1. A documented, enforced **"single spine" principle**: every way of starting an
   Autopilot loop MUST go through the one shared spawn/synthesis path, inherit
   the same oracle, the same notifications, the same guardrails, and (once built)
   the same Dynamic-Workflows subagent capability — with a test that fails if a
   path forks.
2. **End-to-end smoke tests** across all entry paths (app auto-fire, app
   `/synthesize`, IDE `/notify/launch`, and the queued composition with Dynamic
   Workflows) asserting identical downstream behaviour.
3. **Copy/correctness + UX fixes** the audit surfaced: (a) notification base
   titles still say "Ralph"; (b) `/synthesize` returns a hard-coded
   `asked_questions:False`; (c) **ask more eagerly at synthesis** (operator
   decision — confirm intent upfront whenever genuinely unsure, not only on
   material ambiguity); (d) a **dedicated, distinctly-labelled push for
   synthesis-time questions** (`ralph_synth_question`) so the user can tell a
   "setup question before starting" apart from an in-loop question, a halt, and a
   completion — every Autopilot event is labelled so they always know what's what.
4. A **Dynamic-Workflows inheritance guarantee**: when DW ships (separate queued
   PRD), an IDE-launched loop and an app-launched loop must gain the
   subagent-spawn capability **for free**, because they share the same per-user
   MCP set + microagent rules — verified by a test, not assumed.

> **This PRD is integration + verification, not new product surface.** It should
> be sequenced AFTER the Remote-Autopilot-Launch PRD and the Dynamic-Workflows
> PRD (both already queued), because its smoke tests assert their behaviour. If
> it runs before them, the tests for not-yet-built paths are written as
> `skip`-with-TODO and flipped on as each lands.

## 1. The audit findings this PRD builds on (evidence, so we don't re-litigate)

All verified against the actual codebase on 2026-06-05:

| Capability | Status | Where |
|---|---|---|
| Message → checkbox PRD (LLM + deterministic fallback) | ✅ BUILT | `ralph_synthesis.py` (`synthesize_prd_markdown`, `build_fallback_prd`), `ralph_synthesis_prompt.md` |
| Auto-start loop after synthesis | ✅ BUILT | `ralph.py` `/synthesize` → `_spawn_loop` |
| Clarifying questions at synthesis | ✅ BUILT (prompt-driven) | `ralph_synthesis_prompt.md` (`pockethands-question` block) |
| Clarifying questions during the loop | ✅ BUILT | `loop_body.md` (`.ralph/questions/pending`), `/api/v1/ralph/answer` |
| Learned Oracle auto-answer + escalate | ✅ BUILT | `oracle/engine.py`, `calibration.py`, `ralph_answer_question.sh`, wired at `app.py` |
| Run-to-completion; halt only on real blockers | ✅ BUILT | `_loop_inner.sh` (status: `completed`/`paused_max_failures`/`awaiting_human`) |
| "Autopilot"-labelled push on done/halt/question | ✅ BUILT | `ralph_events.py` (`autopilot:"true"`), `dispatcher.py` `_decorated_title`, `firebase_push_notification_service.dart` `decorateNotificationTitle` |
| Auto-fire from a normal chat (no explicit ask) | ✅ BUILT | `autopilot_routing.dart` (auto-fire ≥0.90), `/classify`, `chat_screen.dart` `_send` |
| Dynamic Workflows (fan-out subagents) | ⚠️ ONLY PRD, QUEUED | `docs/POCKETHANDS_DYNAMIC_WORKFLOWS_PRD_2026-06-05.md` (no code) |
| IDE-launch a loop from Cursor/Claude/OpenCode | ⚠️ ONLY PRD, QUEUED | `docs/POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_PRD_2026-06-05.md` (no code) |

**The single most important fact:** the synthesize + spawn logic is centralised
in `_spawn_loop` (`ralph.py`), and `/synthesize` already calls it. The
Remote-Autopilot-Launch PRD §3.2 explicitly calls the SAME `_spawn_loop`. So the
spine exists — this PRD's job is to **lock it in and prove it stays unified.**

## 2. The "single spine" principle (the core requirement)

There are (or will be) **four entry points** that begin an Autopilot loop. They
MUST all converge on ONE shared implementation so that changing the loop's
behaviour in one place changes it for all four — no forks, no copies, no
path-specific drift.

```
          ┌─ (1) App auto-fire (classifier ≥0.90)  ─┐
          ├─ (2) App /synthesize (message→PRD)      ─┤
ENTRY ───►│                                          ├──► synthesize_prd_markdown()
          ├─ (3) IDE /notify/launch (queued)         ─┤        (or supplied PRD)
          └─ (4) Loop-internal compose w/ DW (queued)┘            │
                                                                  ▼
                                                         ┌───────────────────┐
                                                         │   _spawn_loop()    │  ◄── THE SPINE
                                                         │  (ralph.py)        │
                                                         └─────────┬─────────┘
                                                                   ▼
        runner kind/model resolution · RALPH_OH_JWT · owner registration ·
        the .cursor/skills/ralph loop driver · the Oracle · the .ralph/questions
        mechanism · the unified PushDispatcher (Autopilot-labelled) · the same
        per-user MCP set + microagent rules (incl. Dynamic Workflows once shipped)
```

### Hard invariants (testable)

- **INV-1 — one spawn function.** Every entry path that starts a loop calls
  `_spawn_loop` (directly or via `/synthesize`). No path may construct a loop by
  re-implementing the spawn/runner/JWT/owner logic. (Enforced by a test that
  greps for loop-start side effects outside `_spawn_loop` and by asserting each
  entry path's call graph reaches it.)
- **INV-2 — one synthesis function.** Every path that turns a message into a PRD
  calls `synthesize_prd_markdown` (+ the shared `build_fallback_prd`). A path
  must not embed its own synthesis prompt.
- **INV-3 — one notification path.** Every loop lifecycle push goes through
  `send_ralph_event` → the unified `PushDispatcher`, carrying
  `{source:"gocode", autopilot:"true"}`. No path emits a bespoke notification.
- **INV-4 — one oracle.** Every in-loop question resolves through the same
  `.ralph/questions/` + oracle path, regardless of how the loop was started.
- **INV-5 — same capability set.** A loop's per-user MCP set + microagent rules
  (which is what grants Dynamic-Workflows subagent-spawning, Sentinel review,
  etc.) is resolved the same way for all paths — from the bound user's settings,
  not from the entry point. So an IDE-launched loop and an app-launched loop have
  **identical capabilities** by construction.
- **INV-6 — same guardrails.** The loop driver's gates (test → lint → Sentinel
  before checking a box; NO-QUESTIONS rule; halt-only-on-real-blocker) live in
  the shared `.cursor/skills/ralph/` scripts and are not duplicated per path.

### Why this matters for the operator's exact concern

The operator asked: *"it uses the same logic and guardrails and same capabilities
for spawning subagents with dynamic workflows etc? it's all intertwined and the
same logic, especially if we change any of this logic in the future?"*

The answer this PRD guarantees: **YES, by construction + by test.** Because all
four entry paths converge on `_spawn_loop` and inherit the user's MCP/microagent
set (INV-1/INV-5), a future change to the loop body, the oracle, the
notification copy, or the Dynamic-Workflows rule automatically applies to *every*
way a loop can start — including from Cursor. INV-1..INV-6 are encoded as tests
(§4) so a future refactor that accidentally forks a path **fails CI**, not
silently in production.

## 3. Dynamic-Workflows inheritance guarantee (the "spawn N subagents" part)

The operator wants a loop to be able to **spawn as many subagents as it needs via
Dynamic Workflows, automatically, based on the task** — and for that capability
to be identical whether the loop was started from the app or from Cursor.

Today Dynamic Workflows is **not built** (only a queued PRD). When it ships, it
arrives as: (a) a registered `run_workflow` MCP tool in the user's per-user MCP
set, and (b) a microagent rule that tells the agent when to fan out. This PRD
adds the **inheritance guarantee + test**:

- **G-DW1 — capability is user-scoped, not entry-scoped.** Because a loop's MCP
  set + microagents come from the bound user's settings (INV-5), the moment a
  user has the Dynamic-Workflows MCP enabled, **every** loop they start — app or
  IDE-launched — can call `run_workflow` mid-iteration. No per-path wiring.
- **G-DW2 — the loop body already permits mid-iteration tool calls.** The shared
  `loop_body.md` lets an iteration call any available MCP tool, so `run_workflow`
  needs no special loop-driver change to be callable from inside a running loop
  (the composition the DW PRD §0 describes). This PRD adds a test asserting a
  loop iteration CAN invoke a stubbed `run_workflow` and continue.
- **G-DW3 — auto-apply is the DW microagent's job, shared by all paths.** The
  "fan out when the task is wide" decision lives in the DW microagent rule
  (Lane A), which is part of the user's microagent set — so it applies to every
  loop regardless of entry path. This PRD does NOT re-implement that rule; it
  asserts the rule is loaded for an IDE-launched loop just as for an app loop.

> **Sequencing note:** G-DW1..G-DW3 tests are written `skip`-with-TODO until the
> Dynamic-Workflows PRD lands, then flipped on. They are the contract that keeps
> DW from being a special case only the app benefits from.

## 4. End-to-end smoke tests (the heart of this PRD)

The audit's core finding: the pieces work, but **nothing tests them together,
end-to-end, across entry paths.** This section defines that harness. Each smoke
test drives a path from its trigger to its observable downstream effects and
asserts the SAME effects regardless of path (proving the spine).

### 4.1 The behaviour matrix every path must satisfy

For a given task message, ALL of these must hold no matter which entry path
started the loop:

| Observable | Expected |
|---|---|
| A checkbox PRD is produced | via `synthesize_prd_markdown` (or supplied), passes `_require_checkboxes` |
| A loop is spawned | via `_spawn_loop`, status reachable through `/status` |
| Owner is registered | `owner.json` == bound user (so `/notify` is authorized) |
| In-loop question → oracle | resolves through `.ralph/questions/` + oracle, not a bespoke branch |
| Completion push | `send_ralph_event(ralph_completed)` with `autopilot:"true"` |
| In-loop question push | `send_ralph_event(ralph_question)` with `autopilot:"true"` |
| Halt push | `send_ralph_event(ralph_halted)` with `autopilot:"true"` |
| Synthesis-question push (detached) | `send_ralph_event(ralph_synth_question)` with `autopilot:"true"` (§5.3) |
| Every push is distinctly labelled | distinct `kind` + emoji + "Autopilot" badge; user can tell setup-question / in-loop-question / halt / done apart |
| Capability set | the bound user's MCP set + microagents (incl. DW once shipped) |

### 4.2 Per-path smoke tests

- **SM-1 — App `/synthesize` path:** POST a vague message → assert a checkbox PRD
  comes back, a loop starts (`_spawn_loop` called), owner registered, and a
  completion push is emitted with the Autopilot label. (Mostly assert the EXISTING
  path; this is the baseline the others are compared against.)
- **SM-2 — App auto-fire path:** simulate a chat send whose classifier confidence
  ≥0.90 → assert it drives the SAME `/synthesize`/`_spawn_loop` as SM-1 (not a
  separate code path) and the Undo snackbar gate fires. (Flutter widget/unit test
  + a thin server assertion.)
- **SM-3 — IDE `/notify/launch` path (queued):** with a `gck_` key, POST a task →
  assert it mints the loop JWT, calls the SAME `_spawn_loop` as SM-1, stamps
  `origin:ide-launch`, registers owner, and the completion push carries BOTH
  `autopilot:"true"` AND the origin label. Assert the produced loop is
  byte-for-byte equivalent (same runner kind/model resolution) to an app loop for
  the same user. (Written `skip` until Remote-Autopilot-Launch lands.)
- **SM-4 — Cross-path equivalence:** start a loop for the same user + same task via
  SM-1 and SM-3 and assert the resulting `state.json` / runner kind / model /
  capability set are identical except for the `origin` label. This is the literal
  "same logic, different trigger" assertion the operator asked for.
- **SM-5 — Oracle parity:** raise an identical in-loop question in an SM-1 loop and
  an SM-3 loop → assert both resolve through the same oracle predict/escalate path
  with the same threshold behaviour.
- **SM-6 — Dynamic-Workflows inheritance (queued):** with the DW MCP enabled for a
  user, assert a loop iteration started via BOTH SM-1 and SM-3 can call a stubbed
  `run_workflow` and continue (G-DW1/G-DW2). (Written `skip` until DW lands.)
- **SM-7 — Isolation:** a loop started by user A (any path) never pushes to user
  B's devices and never appears in user B's active-runs list. (Hard isolation
  invariant; RED-on-leak.)

### 4.3 Where the tests live

- Server: `.pockethands-patches/v0/tests/ralph/` + `.../tests/push/` (existing
  test homes for ralph + push). New file
  `test_autopilot_shared_spine.py` (SM-1, SM-3..SM-7 server slices).
- Flutter: `pockethands/test/features/conversations/` — SM-2 routing/auto-fire
  widget test asserting it reaches the shared API call.
- The `skip`-with-TODO tests (SM-3, SM-6) carry a comment naming the PRD that
  unblocks them, so they're greppable and flipped on when that PRD ships.

## 5. The two copy/correctness fixes the audit surfaced

Small, real, worth fixing so the "Autopilot" experience is clean:

### 5.1 Notification base titles still say "Ralph"

`ralph_events.py` default titles are "Ralph needs your input" / "Ralph loop
halted" / "Ralph loop complete". With the Autopilot prefix this renders e.g.
**"✅ GoCode · Autopilot — Ralph loop complete"** — the user-facing name should be
"Autopilot" throughout (AGENTS.md: user-facing = "Autopilot", internal = "Ralph").
**Fix:** change the default *title strings* (not the internal kind names / source
keys) to the Autopilot vocabulary: "Autopilot needs your input" / "Autopilot
paused" / "Autopilot finished". Keep `RALPH_KINDS` + `source:"gocode"` unchanged
(wire contract). Test: assert the rendered title contains "Autopilot" and not
"Ralph".

### 5.2 `/synthesize` hard-codes `asked_questions:False` + ask-eagerly default

The `/synthesize` endpoint always returns `asked_questions:False`; the ask-first
behaviour relies on the model honoring the prompt. That's acceptable, but the
field is misleading (it says "no questions were asked" even when the prompt did
ask). **Fix (low-risk):** detect whether the synthesis reply was a
`pockethands-question` block (no checkboxes + a question fence) and set
`asked_questions:True` + return the question payload instead of silently falling
back to a deterministic PRD. This makes synthesis-time clarifying questions a
first-class server response, not just prompt-trust. Test: a deliberately vague
message yields `asked_questions:True` + a question block; a clear one yields a
PRD + `False`. **Guardrail:** preserve the never-5xx + always-runnable-fallback
contract — if ambiguity detection is uncertain, synthesize-and-start as today.

**Product decision (operator, 2026-06-05): ask MORE EAGERLY at synthesis.** The
default bar for asking a synthesis-time clarifying question is lowered from "only
when ambiguity *materially* changes what gets built" to **"ask a quick clarifying
question whenever the model is *genuinely* unsure, even on a minor point"** —
safer, confirms intent before a server-side loop runs, at the cost of a small
round-trip. The in-loop Oracle remains the backstop for ambiguities that surface
*after* the loop starts. **Implementation:**
- Update `ralph_synthesis_prompt.md` so the ask-threshold instruction reads
  "ask 1–4 clarifying questions whenever you are genuinely unsure" (down from
  "materially changes what gets built"). Keep the cap at 1–4 questions so it
  never devolves into an interrogation.
- Gate it behind the existing `ralph_mode_ask_if_ambiguous` host flag so an
  operator can dial it back to material-only later without a code change. Default
  the flag to the eager setting.
- **Guardrail (unchanged):** still never 5xx; if the model returns neither a
  clean question block nor checkboxes, fall back to the runnable PRD. Eager-ask
  changes *how often* a question is returned, not the safety net.
- Test: a *mildly* ambiguous message (one that today would synthesize-and-start)
  now yields `asked_questions:True` + a question block; a fully-specified message
  still yields a PRD + `False`; the flag flipped off restores material-only.

### 5.3 Distinct, labelled notifications for EVERY question/halt/done type

The operator's requirement: *"during these questions from normal chats, or
questions from synthesis from autopilot, or questions/halts from autopilot
oracle/autopilot itself, it all notifies the user with specific labels so we
know what is what."* The audit found the **in-loop** events are already distinctly
labelled, but **synthesis-time questions have no dedicated push kind** — a gap
that matters now that §5.2 makes synthesis ask eagerly (and synthesis can run
server-side via IDE-launch / app, where the user may not be watching the screen).

**What's already built (verified):** every loop-lifecycle push is a distinct
`kind` with its own status emoji + the `Autopilot` decoration, riding the one
unified `PushDispatcher`:

| Event | `kind` | Emoji | Rendered tray title (after 5.1 copy fix) |
|---|---|---|---|
| In-loop Oracle escalated a question | `ralph_question` | ❓ | `❓ Autopilot — Autopilot needs your input` |
| Loop halted (non-clean stop) | `ralph_halted` | ⚠️ | `⚠️ Autopilot — Autopilot paused` |
| Loop finished cleanly | `ralph_completed` | ✅ | `✅ Autopilot — Autopilot finished` |
| Queue advanced | `ralph_advanced` | ✅ | `✅ Autopilot — Autopilot queue advanced` |

**The gap to close:** a **synthesis-time** clarifying question (§5.2) — raised
*before* the loop spawns — must also fire a distinctly-labelled push when the
synthesis ran on a server-side / detached path (IDE-launch, or app where the user
backgrounded the app). **Fix:** add a new push kind `ralph_synth_question`
(emoji ❓), wired through the SAME `send_ralph_event` path (INV-3) with
`{source:"gocode", autopilot:"true"}`, rendering e.g.
**`❓ Autopilot — Setup question before starting`**. Its body carries the question
text. This is emitted by the `/synthesize` (and `/notify/launch`) path when it
detects an `asked_questions:True` result AND the caller is detached (not an
interactive app session already showing the question card inline).

This gives the operator four visually-distinct tray states they can tell apart at
a glance:
- ❓ **Setup question before starting** (synthesis asked — loop hasn't started)
- ❓ **needs your input** (in-loop Oracle escalated — loop is running, waiting)
- ⚠️ **paused** (loop halted on a real blocker)
- ✅ **finished** (loop completed cleanly)

All four carry the `Autopilot` badge + (for IDE-launched loops) the `origin`/IDE
label, so the user always knows it came from Autopilot and which surface started
it. **Tests:** assert each of the four kinds renders a distinct title containing
"Autopilot"; assert `ralph_synth_question` fires on a detached synthesis-question
and does NOT double-fire when the app is interactively showing the question card.

## 6. Acceptance tracker (Ralph checklist)

> Each box independently verifiable. `skip`-with-TODO tests for not-yet-built
> paths are still "done" when written + correctly skipped (they flip on later).

<!-- TASKS_START -->
- [ ] (T1) Document + assert INV-1..INV-6 (the single-spine invariants, §2): add `test_autopilot_shared_spine.py` with call-graph assertions that each loop-start entry path reaches `_spawn_loop`, each synthesis path reaches `synthesize_prd_markdown`, and each lifecycle push reaches `send_ralph_event`. A path that forks fails the test.
- [ ] (T2) SM-1 baseline smoke test: app `/synthesize` vague message → checkbox PRD + `_spawn_loop` + owner registered + Autopilot-labelled completion push. (Asserts the existing path end-to-end as the comparison baseline.)
- [ ] (T3) SM-2 app auto-fire smoke test (Flutter): a ≥0.90-confidence send drives the SAME shared synthesize/spawn API (not a separate path) + the Undo snackbar gate fires.
- [ ] (T4) SM-5 oracle-parity + SM-7 isolation tests: identical in-loop question resolves through the same oracle path; a user-A loop never pushes to / lists for user B (RED-on-leak).
- [ ] (T5) Fix 5.1 — notification base titles to "Autopilot" vocabulary (keep `RALPH_KINDS`/`source` wire keys unchanged); test asserts rendered title says "Autopilot", not "Ralph".
- [ ] (T6) Fix 5.2 — `/synthesize` surfaces synthesis-time clarifying questions as `asked_questions:True` + a question payload when the model asks, preserving the never-5xx + always-runnable-fallback contract; tests for vague→question and clear→PRD.
- [ ] (T6b) Ask-eagerly default (§5.2): lower the synthesis ask-threshold prompt to "ask whenever genuinely unsure (1–4 questions)", gated behind `ralph_mode_ask_if_ambiguous` (default = eager); test asserts a mildly-ambiguous message now asks, a fully-specified one does not, and flag-off restores material-only.
- [ ] (T6c) Distinct labelled notifications (§5.3): add the `ralph_synth_question` push kind (emoji ❓, via the shared `send_ralph_event`/`PushDispatcher`, `autopilot:"true"`) for synthesis-time questions on detached/server-side paths; test asserts all four kinds (synth-question / in-loop-question / halted / finished) render distinct "Autopilot"-labelled titles and `ralph_synth_question` does NOT double-fire when the app is showing the question card inline.
- [ ] (T7) SM-3 IDE-launch equivalence test (`skip`-with-TODO until Remote-Autopilot-Launch lands): `/notify/launch` reaches the SAME `_spawn_loop`; loop is equivalent to an app loop for the same user except `origin`. Comment names the unblocking PRD.
- [ ] (T8) SM-4 cross-path equivalence test (`skip`-with-TODO): same user + task via app and IDE produce identical runner kind/model/capability set (modulo origin label).
- [ ] (T9) SM-6 + G-DW1..G-DW3 Dynamic-Workflows inheritance tests (`skip`-with-TODO until Dynamic-Workflows lands): a loop iteration from BOTH app and IDE paths can call a stubbed `run_workflow` and continue; the DW microagent rule is loaded for an IDE-launched loop. Comment names the unblocking PRD.
- [ ] (T10) Docs: update `GOCODE_FEATURE_CATALOG.md` to note the shared-spine guarantee + smoke-test coverage; write a `/docs` summary mapping every entry path → the shared spine, for future maintainers ("if you change the loop, here's everything it affects").
- [ ] `flutter analyze` clean; server `pytest` (new spine + smoke tests) green; the `skip` tests are correctly skipped (not failing); Sentinel pass; isolation tests RED-on-leak and currently green.
<!-- TASKS_END -->

## 7. Risks / open questions

- **Sequencing.** SM-3/SM-4/SM-6 assert behaviour of two not-yet-built PRDs
  (Remote-Autopilot-Launch, Dynamic-Workflows). They MUST ship as `skip`-with-TODO
  so this PRD can land independently; whoever builds those PRDs flips the matching
  skip on (and this PRD's tracker references that). If this PRD is sequenced AFTER
  both, the skips can be live immediately.
- **Call-graph assertions are brittle if done by grep.** Prefer asserting via
  actual invocation (drive the endpoint, assert the shared function ran, e.g. via
  a spy/mock on `_spawn_loop`) over static grep, so a refactor that renames but
  preserves the spine doesn't false-fail.
- **The `asked_questions` fix (5.2) must not regress the never-5xx contract.** The
  whole value of synthesis today is it ALWAYS yields a runnable PRD. The ambiguity
  branch must be conservative: when unsure, synthesize-and-start as today.
- **Copy change (5.1) is user-visible.** Coordinate with any marketing/screenshots
  that referenced the old "Ralph loop complete" string (there shouldn't be — it's
  internal — but check).

## 8. Estimated effort

Small–medium. Most of this is **tests, not features** (the features exist). ~1.5
days: ~0.5 day for the two copy fixes (5.1/5.2) + their tests, ~1 day for the
smoke-test harness (SM-1/2/5/7 live now; SM-3/4/6 written as skips). The payoff is
durable: it's the safety net that keeps "change the logic once, it changes
everywhere" true as Remote-Autopilot-Launch and Dynamic-Workflows land on top.
