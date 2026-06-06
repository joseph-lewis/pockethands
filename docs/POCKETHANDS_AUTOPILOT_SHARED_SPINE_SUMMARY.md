---
tags: [project-doc, pockethands, gocode, autopilot, ralph, shared-spine, smoke-tests, invariants, integration, summary, shipped]
date: 2026-06-06
status: shipped
purpose: "Maintainer's map of the Autopilot 'single spine' — every way a loop can start, the one shared spawn/synthesis/notify path they all funnel through, the six hard invariants (INV-1..INV-6) and the smoke tests (SM-1..SM-7) that fail CI if a path forks. The 'if you change the loop, here's everything it affects' reference. Companion to POCKETHANDS_AUTOPILOT_SHARED_SPINE_PRD_2026-06-05.md."
---

# Autopilot "Shared Spine" — Maintainer Summary

> **Read this before you change anything about how an Autopilot (Ralph) loop
> starts, synthesizes a PRD, notifies the user, answers a question, or resolves
> its capabilities.** Every entry path is *supposed* to behave identically; this
> doc tells you which one shared function each concern lives in, and which test
> will go RED if you accidentally fork a path. Change the spine once → it changes
> for every trigger. That is the whole guarantee.
>
> Design rationale: `POCKETHANDS_AUTOPILOT_SHARED_SPINE_PRD_2026-06-05.md`.
> Marketing framing: `GOCODE_FEATURE_CATALOG.md` §3 + §12.

---

## 1. The one fact to remember

**There are four ways to start an Autopilot loop. They all converge on ONE
shared spawn function.** A future change to the loop body, the oracle, the
notification copy, the guardrails, or the Dynamic-Workflows capability
automatically applies to *every* entry path — because no path re-implements the
spawn/synthesis/notify logic; they call the shared seam. The smoke tests below
fail CI (not production) if a refactor forks a path.

```
          ┌─ (1) App auto-fire (classifier ≥0.90)  ─┐
          ├─ (2) App /synthesize (message→PRD)      ─┤
ENTRY ───►│                                          ├──► synthesize_prd_markdown()
          ├─ (3) IDE /notify/launch (Remote-Launch)  ─┤        (or a supplied PRD)
          └─ (4) Loop-internal compose w/ Dynamic WF) ┘            │
                                                                   ▼
                                                         ┌───────────────────┐
                                                         │   _spawn_loop()    │  ◄── THE SPINE
                                                         │  (routes/ralph.py) │
                                                         └─────────┬─────────┘
                                                                   ▼
        runner kind/model resolution · RALPH_OH_JWT · owner registration ·
        the .cursor/skills/ralph loop driver · the Learned Oracle · the
        .ralph/questions mechanism · the unified PushDispatcher (Autopilot-
        labelled) · the same per-user MCP set + microagent rules
        (incl. Dynamic Workflows)
```

---

## 2. Every entry path → where it enters the spine

| # | Entry path | Trigger surface | Funnels through | Status |
|---|---|---|---|---|
| 1 | **App auto-fire** | A normal chat send the classifier scores ≥0.90 (`autopilot_routing.dart` → `_startAutopilot` → `RalphApi.synthesize`) | `/synthesize` → `synthesize_prd_markdown` → `_spawn_loop` | ✅ shipped |
| 2 | **App `/synthesize`** | Explicit "Run on Autopilot" / message→PRD (`manual_autopilot_action.dart`, `ralph_prd_sheet.dart`) | `POST /api/v1/ralph/synthesize` → `synthesize_prd_markdown` → `_spawn_loop` | ✅ shipped (baseline) |
| 3 | **IDE `/notify/launch`** | Desktop IDE hands a build to the server (`@trygocode/notify` ≥0.2.0; `gocode-notify launch`, `gocode_launch_autopilot` MCP) | `POST /api/v1/notify/launch` → mint short-TTL OH-JWT → (synthesize or supplied PRD) → `_spawn_loop` (stamps `origin: ide-launch`) | ✅ shipped (Remote-Autopilot-Launch) |
| 4 | **Loop-internal compose (Dynamic Workflows)** | A running iteration fans out worker agents via the shared `run_workflow` MCP | Same `_spawn_loop`-spawned loop body; `run_workflow` is just an MCP tool in the bound user's set (INV-5) | ✅ DW shipped; SM-6 inheritance test still `skip`-with-TODO (see §5) |

**The single most important invariant:** paths 1–4 differ ONLY in their trigger
and (for path 3) an additive `origin`/`ide` label. Runner kind, model, JWT
threading, owner registration, oracle, notifications, guardrails, and capability
set are all resolved *inside the spine from the bound user* — never from the
entry point.

---

## 3. The six hard invariants (INV-1..INV-6) — what each protects

Authoritative reference lives in the module docstring of
`.pockethands-patches/v0/tests/ralph/test_autopilot_shared_spine.py`.

| Inv | Guarantee | The one shared seam | If you fork it, this goes RED |
|---|---|---|---|
| **INV-1** | One spawn function | `_spawn_loop` (`routes/ralph.py`); the *actual* spawn is `supervisor.start_loop`, called from exactly one place | `test_inv1_*` (AST fork-guard: `start_loop` appears once, inside `_spawn_loop`; endpoint spies prove `/start` + `/synthesize` reach it) |
| **INV-2** | One synthesis function | `synthesize_prd_markdown` (+ `build_fallback_prd`) in `ralph_synthesis.py`; no path embeds its own prompt | `test_inv2_*` (single-definition + `/synthesize` reaches the seam; `/start` does NOT re-synthesize a supplied PRD) |
| **INV-3** | One notification path | `send_ralph_event` → unified `PushDispatcher`, always carrying `{source:"gocode", autopilot:"true"}` | `test_inv3_*` (single exported sender; tag pair rides every push; one title/body map per kind; `/notify` reaches the sender) |
| **INV-4** | One oracle | `.ralph/questions/` + `oracle/engine.py predict(user_id, question, …)` — keyed on the bound user + question, never the entry path | SM-5 (`test_sm5_*`): `predict` signature carries no entry-path input; identical question resolves byte-identically app vs IDE |
| **INV-5** | Same capability set | Per-user MCP set + microagent rules resolved from the bound user's settings, not the entry point | SM-4 / SM-6 (cross-path equivalence; DW inheritance) |
| **INV-6** | Same guardrails | The test→lint→Sentinel gates + NO-QUESTIONS + halt-only-on-real-blocker live in the shared `.cursor/skills/ralph/` scripts | SM-4 cross-path equivalence (one shared loop driver, no per-path copy) |

---

## 4. The smoke tests (SM-1..SM-7) — the behaviour matrix, proven

The audit's core finding was "the pieces work, but nothing tests them together,
end-to-end, across entry paths." This harness closes that. Each test drives a
path from trigger → observable downstream effects and asserts the SAME effects
regardless of path.

| Test | Asserts | Where | Live? |
|---|---|---|---|
| **SM-1** | Baseline: vague `/synthesize` message → checkbox PRD + real `_spawn_loop` + owner registered (`owner.json`) + Autopilot-labelled completion push | `test_autopilot_shared_spine.py` (server) | ✅ live |
| **SM-2** | App auto-fire (≥0.90) drives the SAME `RalphApi.synthesize` spine (not a bespoke path) + the "Building this on Autopilot — Undo" snackbar gate fires only when a loop actually started | `pockethands/test/features/conversations/sm2_autopilot_auto_fire_test.dart` (Flutter) | ✅ live |
| **SM-3** | IDE `/notify/launch` reaches the SAME `_spawn_loop`, mints the loop JWT, stamps `origin: ide-launch`, completion push carries BOTH `autopilot:"true"` AND the origin label; loop equivalent to an app loop | `test_autopilot_shared_spine.py` (server) | ✅ live (Remote-Launch landed) |
| **SM-4** | Cross-path equivalence: same user + task via app and IDE → identical runner kind / model / capability set, modulo the `origin` label | `test_autopilot_shared_spine.py` (server) | ✅ live |
| **SM-5** | Oracle parity (INV-4): identical in-loop question resolves through the same predict/escalate path with the same threshold behaviour, app vs IDE | `test_autopilot_shared_spine.py` (server) | ✅ live |
| **SM-6** | Dynamic-Workflows inheritance (G-DW1..G-DW3): a loop iteration started via BOTH app and IDE can call a stubbed `run_workflow` and continue; the DW microagent rule is loaded for an IDE-launched loop | `test_autopilot_shared_spine.py` (server) | ⏸️ `skip`-with-TODO (greppable `_SM6_SKIP_REASON`) |
| **SM-7** | Isolation (RED-on-leak): a loop started by user A (any path) never pushes to user B's devices and never appears in user B's active-runs list; A's oracle never reads B's decisions | `test_autopilot_shared_spine.py` (server) | ✅ live |

Plus the §5.1/§5.2/§5.3 copy/correctness coverage in the same module
(`test_fix_5_1_*`, T6/T6b synthesis-question surfacing, T6c distinct
`ralph_synth_question` labelling — all four tray states render distinct
"Autopilot"-labelled titles).

> **Note on SM-3/SM-4:** the tracker line predates the Remote-Autopilot-Launch
> PRD landing, so it says `skip`-with-TODO. Per PRD §7 ("if sequenced AFTER both,
> the skips can be live immediately") those PRDs DID land, so SM-3/SM-4 are
> written **live**, not skipped. Only SM-6 / G-DW1..G-DW3 remain skipped, pinned
> on the greppable `_SM6_SKIP_REASON` until the DW inheritance stub is wired.

---

## 5. "If you change the loop, here's everything it affects"

A change-impact checklist for the next maintainer. Touch the left column → you
have changed it for **all four entry paths at once**; re-run the test in the
right column to prove you didn't fork a path.

| If you change… | …you've changed it for | Re-run |
|---|---|---|
| `_spawn_loop` (runner kind, model, JWT, owner reg) | app auto-fire, `/synthesize`, IDE launch, DW compose | INV-1 + SM-1 + SM-3 + SM-4 |
| `synthesize_prd_markdown` / `build_fallback_prd` / the synthesis prompt | every message→PRD path | INV-2 + SM-1 + T6/T6b |
| `send_ralph_event` / `PushDispatcher` / a `ralph_*` title | every lifecycle push on every path | INV-3 + T6c + SM-1 push leg |
| `oracle/engine.py predict` signature or thresholds | in-loop question resolution on every path | SM-5 (parity) + SM-7 (store isolation) |
| The per-user MCP set / microagent resolution | the capability set of every loop (incl. DW) | SM-4 + SM-6 |
| `.cursor/skills/ralph/` guardrail scripts | the gates of every loop, every path | SM-4 (one shared driver) |
| The ownership boundary (`owner.json`, `/notify` gate, `/active` filter) | which user a loop can push to / appears for | SM-7 (RED-on-leak) |

**Hard rule for a refactor:** prefer renaming-but-preserving the seam over
adding a second call site. The AST fork-guards (INV-1..INV-3) fire only when a
*new* `start_loop` / synthesis / `send_ralph_event` site appears — a rename that
keeps one seam stays green. If you genuinely need a new entry path, route it
through `_spawn_loop`; do not re-implement the spawn/JWT/owner logic.

---

## 6. Where it all lives (quick index)

- **Spine:** `.pockethands-patches/v0/openhands/server/routes/ralph.py` (`_spawn_loop`)
- **Synthesis:** `.../routes/ralph_synthesis.py` (`synthesize_prd_markdown`, `build_fallback_prd`)
- **Notifications:** `.../push/ralph_events.py` (`send_ralph_event`) + `.../push/dispatcher.py` (`PushDispatcher`, `RALPH_KINDS`, `_decorated_title`)
- **Oracle:** `.../oracle/engine.py` (`predict`), `calibration.py`, `store.py` (per-user `decisions.jsonl`)
- **Guardrails / loop driver:** `.cursor/skills/ralph/` (shared scripts; `_loop_inner.sh`, `loop_body.md`)
- **IDE launch:** `.../routes` `POST /api/v1/notify/launch` + `GET /api/v1/ralph/active` (see `POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_SUMMARY.md`)
- **Tests:** `.pockethands-patches/v0/tests/ralph/test_autopilot_shared_spine.py` (server INV/SM) + `pockethands/test/features/conversations/sm2_autopilot_auto_fire_test.dart` (Flutter SM-2)
