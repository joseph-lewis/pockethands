---
tags: [pockethands, gocode, ralph, oracle, llm-profiles, isolation, model-split, wsl]
date: 2026-06-01
status: v1 — T10 doc for the Ralph Oracle/Worker Model Split PRD
related:
  - ../../.ralph/prd.md                                    # the PRD this doc documents
  - RALPH_ON_POCKETHANDS.md                                # /ralph onboarding README
  - POCKETHANDS_DEPLOY_RUNBOOK.md                          # §2.5 image rebuild (T11 deploy)
  - ~/.cursor/skills/homer/docs/ORACLE_WORKER_MODEL_SPLIT.md  # the Mac-side sibling (Homer)
---

# Ralph — Oracle / Worker Model Split (GoCode / WSL)

> **Added 2026-06-01.** A GoCode user can now pick **two** per-user models for
> their server-side Ralph loop: a cheap/fast **worker** that does the bulk
> per-iter coding, and a (typically stronger) **oracle** that runs ONLY when the
> loop escalates — a hang, repeated failures, a raised question, or a
> scope-fence override. Fully backwards compatible: with no oracle profile set,
> behaviour is byte-for-byte today's (oracle = worker).

This is the **server-side (WSL OpenHands) sibling** of the Mac-side
[Homer oracle/worker split](~/.cursor/skills/homer/docs/ORACLE_WORKER_MODEL_SPLIT.md)
shipped the same day. The two share a *concept* but differ in *mechanism* — see
[§ The Homer parallel](#the-homer-parallel). The full spec is
[`.ralph/prd.md`](../../.ralph/prd.md).

---

## Why this exists

Reviewing real Ralph runs on this repo (Agent-Provisioning v2: 82 iters / 33
oracle questions; stream-start-fix: 6 iters / 2 questions), the **oracle never
wrote code**. Its interventions were always one of:

1. **"This task is too big — split it."** (Most common, most valuable — it stops
   a weak model from thrashing on an atomically-uncompletable task.)
2. **"This is a human-only blocker — defer/halt, don't retry."**
3. **Architectural tie-breaks** (schema/port/DI/redaction decisions).

That is *reasoning + scope control*, not coding throughput. So the economical
division of labour is: a cheap/local worker doing the 80–90% bulk edits, plus a
strong oracle consulted only when the worker gets stuck — maybe 1–5 calls per
overnight job. Small cost, disproportionate decision quality. It also buys
**trust**: users hesitant to let a weak model self-certify "task complete" gain
a strong-model overseer that gates escalations.

---

## The two-profile model

Both selections are per-user **`LlmProfile` NAMES** — the same namespace the LLM
Profiles tab manages. Each `LlmProfile` already carries its own `model` +
`base_url` + `api_key` (server-side, per-user), so picking a different oracle
profile inherently selects a different model/endpoint/key for the oracle, with
**no new credential plumbing**. (This is why the WSL design selects *profiles*,
not raw endpoints the way Homer does.)

| Setting key (`agent_settings`) | Meaning | Default |
|---|---|---|
| `default_ralph_runner_profile` | **Worker** profile name (existing field, unchanged wire shape) | `null` = use the user's active profile |
| `default_ralph_oracle_profile` | **Oracle** profile name (NEW) | `null` = **fall back to the worker profile** (today's behaviour exactly) |

Both live in the same per-user `~/.openhands/users/<user_id>/settings.json`
`agent_settings` blob, written via the shared accessors in
`.pockethands-patches/v0/openhands/app_server/ralph_runner_profile.py` (T1) and
surfaced top-level on `GET /settings` / accepted in the `agent_settings_diff`
deep-merge on `PUT /settings` (T2).

---

## Resolution rule (server is the single source of truth)

Applied both when the supervisor starts a loop and when the oracle arm runs:

> **Worker model** = `default_ralph_runner_profile` if set, else the user's
> active profile (unchanged).
>
> **Oracle model** = `default_ralph_oracle_profile` if set, else
> `default_ralph_runner_profile` if set, else the user's active profile.

So with NO oracle profile configured, behaviour is identical to today's. A
configured oracle profile ONLY affects the oracle arm — never the worker iters.

The resolution is persisted into the loop's config at init
(`runner.openhands.oracle_profile_name`, plus a separate
`runner.openhands.oracle_conversation_id` initialised to null) by `ralph_init.sh`
(T3), and the supervisor plumbs both settings through via `--model-override`
(worker) and the new `--oracle-model-override` (oracle) flags (T9). An
unknown/deleted oracle profile **falls back per the rule above — it never
crashes the loop** (§7.4; covered by `test_ralph_supervisor.py`).

---

## How the oracle uses its own profile

- The oracle's conversation/turn is created with
  `llm_model: <oracle_profile_name>` (in `ralph_oracle.sh`, T4) so OpenHands
  resolves the oracle profile's model + base_url + api_key for that turn —
  inside the SAME per-user JWT-isolated sandbox/identity. Only the model the
  turn uses changes.
- A **dedicated oracle conversation_id** is persisted separately
  (`runner.openhands.oracle_conversation_id`) so oracle turns don't pollute the
  worker conversation's transcript and vice-versa.
- The `RALPH_OH_JWT` is the SAME user JWT — the oracle is still *that user's*
  oracle. Per-user isolation is by JWT, not by model.
- The confidence-engine predict/record pre-step in `ralph_answer_question.sh` is
  **unchanged** by the split (it runs before any LLM-oracle arm).

### The oracle's context

So a strong oracle overseeing a weak worker has the full picture, the composed
oracle prompt (`$FULL_PROMPT` in `ralph_answer_question.sh`, verified in T5)
includes all six slices: **PRD + the question + the tracker + the last ~30
journal entries + the guardrails + `<USER_PAST_DECISIONS>`** (the latter injected
from the confidence engine's `nearest_refs`).

---

## Isolation guarantees (non-negotiable)

1. **Same per-user store, same guard.** `default_ralph_oracle_profile` is stored
   in the SAME per-user `settings.json` under `agent_settings`, with the SAME
   path-traversal guard (`\A[a-z]+:[0-9]+\Z`) and atomic write as the worker
   field — reusing `ralph_runner_profile.py`'s helpers, not duplicating the path
   logic.
2. **One JWT, never another's.** The oracle JWT is the user's own JWT — never
   another user's, never a service token — and is NEVER logged (the existing
   JWT-redaction discipline holds).
3. **No cross-user profile selection.** The profiles list is per-user-namespaced
   server-side; the picker only ever shows the caller's own profiles.
4. **No-crash fallback.** The oracle profile, like the worker, is validated at
   loop-start; an unknown/deleted profile falls back per the resolution rule and
   never crashes the loop.

Worker and oracle both run under the same user's JWT + Docker sandbox. Two users
NEVER share a sandbox, profile, or oracle history (AGENTS.md rule #3). This split
adds a model-selection knob, **not** a new isolation surface.

---

## Learning-transfer property

The per-user confidence engine (`POST /api/v1/oracle/predict|record`) is keyed by
`user_id` (the JWT `sub`), stored server-side, and **model-independent**.
Swapping the oracle profile (Opus → Sonnet → a local-bridge model) leaves the
recorded decision history intact and continues to feed `nearest_refs` /
auto-answers. T6 is a regression test that proves exactly this: records written
under oracle-model A are still returned by `/predict` after the oracle profile is
changed to model B.

> **This PRD does not change the confidence engine's storage or keying.** That
> guarantee is the whole point — a user can upgrade or swap their oracle model
> without losing a single learned decision.

---

## Flutter UI (GoCode app)

On the LLM Profiles screen (`llm_profiles_screen.dart`, T8) the single
"Default Ralph Wiggums Loop Model" tile is split into a **"Ralph loop models"**
group with two pickers:

- **Ralph worker model** — bound to `default_ralph_runner_profile` (existing
  field; relabelled + regrouped).
- **Ralph oracle model (overseer)** — bound to `default_ralph_oracle_profile`.
  The picker offers a top **"Same as worker"** entry that writes `null`; any
  other selection writes the profile's name. Subtitle explains it answers the
  loop's escalated questions and decides when a task is too big.

Plus a one-line cost-model helper (§5.3): *"Tip: pick a cheap/fast worker and a
stronger oracle. The oracle only runs when the loop gets stuck, so it costs
little but improves decisions a lot."*

The settings service (`settings_service.dart`, T7) parses
`default_ralph_oracle_profile` with the same forgiving normalization as the
worker field (non-empty trimmed string wins, else `null`), exposes both on
`UserSettings`, and writes via
`PUT { agent_settings_diff: { default_ralph_oracle_profile: <name|null> } }`.

---

## Session self-healing

On top of the model split, the loop now **self-heals around stalls and timeouts**
without waking a human. The chain runs worker → watchdog → oracle → guardrails →
next iter, and each link is independently tested:

| Step | What it does | Where |
|---|---|---|
| **T12 — timeout floor** | `DEFAULT_SHELL_TIMEOUT_SEC` is read from `loop.default_shell_timeout_sec` (default 600) and exported as `RALPH_DEFAULT_SHELL_TIMEOUT_SEC` into the runner env, so the worker applies a sane floor to every shell call. | `.cursor/skills/ralph/scripts/_loop_inner.sh` · `test_shell_timeout.sh` |
| **T13 — smart hang-extension** | The hang watchdog distinguishes a *true stall* (no `$ITER_LOG` growth for `HANG_STALL_SEC`) from *slow-but-alive* (log still growing). A growing log extends the iter by ½·`HANG_TIMEOUT_SEC` (max 2 extensions) instead of killing productive work. | `_loop_inner.sh` · `test_hang_extension.sh` |
| **T14 — stall fingerprints** | The composed oracle prompt carries a `## Detecting stall patterns` section (five fingerprints: timed-out-after-N, command-repeated-3+-times, Gradle/`assembleDebug` silence, build-mid-compile, analysis-paralysis), spliced in **before** `## Decision principles` so it takes priority. | `ralph_answer_question.sh` · `test_oracle_context_completeness.sh` |
| **T15 — oracle-written guardrails** | When the oracle diagnoses a *systematic* mistake it emits the `RALPH_ORACLE_GUARDRAIL_LESSON:` sentinel + a `## Lesson <ISO-date> (oracle)` block; the driver parses it out of the oracle's stdout, atomically appends it to `.ralph/guardrails.md`, and flags `oracle_lesson_appended: true` on the answer file — so the very next iter sees the lesson. | `ralph_answer_question.sh` · `test_oracle_guardrail_lesson.sh` |
| **T16 — timeout-escalation rule** | A standing guardrail (in the `ralph_init.sh` template *and* every running `guardrails.md`): a "timed out after N s" error means the command needs a **longer timeout, not a different approach** — double it once, then raise a question; 3 identical failures → always escalate before a 4th try. | `ralph_init.sh` template + `guardrails.md` · `test_timeout_escalation_guardrail.sh` |

**Worked example (the timeout loop the chain dissolves):** a `flutter test`
times out at 30 s during `assembleDebug`. T13's watchdog sees the log is still
growing and extends rather than killing. If it genuinely stalls and the worker
escalates, T14's fingerprints in the oracle prompt let the oracle recognise the
pattern and answer *"retry with `timeout_sec` doubled — the build was
mid-compile, not broken"* (per the T16 rule). T15 lets the oracle bank that as a
guardrail lesson so the **next** iter never repeats the mistake. The whole chain
is exercised end-to-end against one timeout-scenario fixture by
[`test_session_healing.sh`](../../.pockethands-patches/v0/tests/scripts/test_session_healing.sh)
(T17).

This is the file-based, in-session counterpart to the per-user confidence engine
above: the confidence engine learns *across* jobs (keyed by `user_id`), while the
guardrail-lesson loop heals *within* a single running job. For the Homer-side
treatment of how the oracle learns and transfers that learning across model
swaps, see
[`ORACLE_LEARNING.md`](~/.cursor/skills/homer/docs/ORACLE_LEARNING.md).

---

## The Homer parallel

Homer shipped the analogous split on the Mac the same day. The **concept is
identical** — cheap worker + strong oracle, with the oracle's learning
transferring across model swaps. The **mechanism differs** and the two must NOT
be conflated:

- **Homer (Mac):** worker + oracle are each a raw OpenAI-compatible
  `endpoint + model + key` in a local `config.json`. No containers, no per-user
  isolation — a single-user Mac loop. Its "memory" is file-based
  (`guardrails.md`, `questions/answered/`, `journal.md`).
- **WSL Ralph (this doc):** the worker is a **user-turn into a per-user
  OpenHands conversation in that user's JWT-isolated Docker sandbox**, and
  "model" is a per-user **`LlmProfile`** (name → model + base_url + key) stored
  server-side. The split is "worker profile vs oracle profile", and it ALSO has
  the richer per-user *confidence engine* (`/oracle/predict|record`, keyed by
  `user_id`) on top of file-based memory.

See [`ORACLE_WORKER_MODEL_SPLIT.md`](~/.cursor/skills/homer/docs/ORACLE_WORKER_MODEL_SPLIT.md)
for the Homer side. Keep the two conceptually in sync; do **not** copy Homer's
raw-endpoint shape into the server.

---

## Rollback

The oracle field is additive + optional. To disable: ship a client build that
hides the oracle picker (worker tile unchanged) and/or have the server ignore
`default_ralph_oracle_profile` (resolution falls back to worker = today). No data
migration; no destructive change. Image rollback is the standard "redeploy
previous `:patches-vN` tag" per
[`POCKETHANDS_DEPLOY_RUNBOOK.md`](POCKETHANDS_DEPLOY_RUNBOOK.md).
