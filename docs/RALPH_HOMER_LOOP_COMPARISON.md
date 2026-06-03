---
tags: [project-doc, openhandapp, ralph, homer, autopilot, architecture]
date: 2026-06-03
status: complete
---
# Ralph ↔ Homer ↔ AutoPilot — Loop Comparison & Unification Analysis

## Summary

Investigated whether the three autonomous-loop runners — **Ralph** (Claude-in-tmux,
Mac), **AutoPilot** (the rebranded GoCode loop on the WSL server,
`openhands-conversation` runner) and **Homer** (OpenAI-compatible endpoint, Mac)
— can share a single loop body (`_loop_inner.sh`). Conclusion: Ralph and
AutoPilot **already** share one loop body (unified earlier today, sha
`57fdcf57…`). Homer is a deliberate **sibling** of Ralph that differs only in the
per-iteration runner, but its `_loop_inner.sh` has drifted and is now the
**more feature-rich** of the two. A full single-file merge is possible but
carries real regression risk; the recommended path is to port Homer's superior
features INTO the shared loop as opt-in, config-gated additions.

## How the Mac Ralph oracle actually runs (a common confusion)

On the **claude-tmux** runner the oracle does NOT spin up a second LLM. The flow
in `ralph_answer_question.sh` is:
1. `oracle_prestep` → `POST /predict` to the **per-user confidence/prediction
   engine**, which recalls the user's past decisions (`<USER_PAST_DECISIONS>`)
   and predicts the answer + a confidence score.
2. Confidence ≥ threshold → **auto-answer** (no LLM call). This is the learning
   feature.
3. Below threshold → **escalate to the human** (no LLM round burned).

The legacy `oracle_via_claude_tmux()` arm still exists but is explicitly
**SUPERSEDED** ("no longer on the resolution path"). On the **server**
(`openhands-conversation`) the LLM-oracle arm IS used via `ralph_oracle.sh` with
the user's configured Oracle profile. So: Mac oracle = predict-or-ask-human;
server oracle = real LLM oracle.

## The three loops at a glance

| | Ralph (Mac) | AutoPilot (WSL server) | Homer (Mac) |
|---|---|---|---|
| Per-iter runner | `claude-tmux` (Claude Code in tmux) | `openhands-conversation` (per-user OpenHands sandbox) | `openai` → `homer_runner.py` (stdlib HTTP agent) |
| Loop body | **shared** `_loop_inner.sh` (`57fdcf57…`) | **shared** (same file) | its OWN `_loop_inner.sh` (1731 lines) |
| Model | Claude Max (fixed) | user's LlmProfile (any) | any OpenAI-compatible endpoint |
| On WSL? | no | yes | **no — Mac only** |

**Isolation note:** Homer is NOT deployed on WSL. The AutoPilot/GoCode server loop
uses `ralph_runner_openhands.sh`, never `homer_runner.py`. Per-user docker/JWT
container isolation lives in the server runner + `ralph_supervisor.py`, NOT in
`_loop_inner.sh`. Therefore **any loop-body merge cannot affect container
isolation.**

## Feature-by-feature: shared Ralph loop vs Homer loop

Normalized diff (homer_/ralph_ prefixes stripped) = **650 differing lines**
(Homer +403 unique, Ralph +195 unique). They share the entire spine: oracle,
tracker, guardrails memory, queue auto-advance, hang/stall detection +
smart-extension watchdog, network-offline + quota indefinite retry,
per-project locking, driver crash guard, safety-net auto-commit.

### Homer-only features (the shared Ralph loop currently LACKS these)

1. **Loop-level Oracle Prime takeover.** When the SAME task fails/hangs N iters
   in a row, the ENTIRE next iteration runs with the stronger **Prime** model as
   the worker (distinct from the in-iter same-tool×3 Prime takeover). Config:
   `oracle_prime.{enabled,model,endpoint,api_key_env,spiral_threshold,prime_max_rounds}`
   with null-safe fallback `oracle_prime.model → oracle.model → loop.oracle_model
   → runner.model`. Wired through `run_one_iter` (model/endpoint/key override +
   `--prime-*` flags) AND the consecutive-failure / same-task-hang escalation
   points (`PRIME_ITER_REASON`). ~150 interwoven lines.
2. **Fallback models.** `runner.fallback_models` / `loop.fallback_models` —
   comma-separated sibling models the runner tries when the primary model's
   worker pool is DOWN (the 2026-06-02 "no live workers" incident). Passed to the
   runner as a flag.
3. **`_derive_check_url()`.** Derives the network-probe URL
   (`scheme://host[:port]/`) from `runner.endpoint`, so the offline probe hits
   the RIGHT host (e.g. your local Ollama) instead of a hardcoded
   `api.anthropic.com`.
4. **insecure-TLS handling.** `runner.insecure_tls` + auto-enable for
   localhost/127.0.0.1 https, so self-signed local endpoints Just Work.
5. **Explicit MCP-config + project-context flags** passed to `homer_runner.py`.

### Ralph-only features (Homer LACKS these)

1. **Multi-runner dispatch** — `claude-tmux` + `openhands-conversation` + `python`
   (Homer has only `openai`). This is the whole reason Ralph exists separately.
2. **Push notifications** (`ralph_notify` ×9 lifecycle events → phone).

## Can all three be ONE loop?

**Architecturally yes** — Homer's own SKILL.md states the non-runner machinery is
"identical to Ralph". The PTY-vs-HTTP difference lives entirely in the sibling
runner scripts (`ralph_runner_*.sh` vs `homer_runner.py`), not in the loop.

**But there are real caveats:**
- Homer and Ralph use different sibling-script names and config-key namespaces
  (`homer_*`/`oracle_prime.*` vs `ralph_*`). A shared file must resolve these by
  prefix/config, which is exactly where regressions hide.
- Homer has a live overnight-loop history; destabilizing it is costly.
- **Loop-level Prime only makes sense when the LOOP controls the model**
  (`openai`/`python`/`openhands-conversation`). For `claude-tmux` the loop can't
  swap Claude's model mid-flight, so the override is a no-op there.

## Recommendation (chosen path)

**Do NOT** drop one identical file into both skill folders (high risk, low extra
value). Instead, **port Homer's superior, runner-agnostic features INTO the
shared Ralph `_loop_inner.sh` as opt-in, config-gated additions** so they are
no-ops for existing loops unless enabled:

- ✅ Safe / high-value / benefits all runners: `fallback_models`,
  `insecure_tls`, `_derive_check_url`, + add an `openai`→`homer_runner.py`
  4th runner branch (only if `homer_runner.py` is vendored alongside).
- ⚠️ Invasive / runner-coupled: **loop-level Oracle Prime** (~150 lines across
  `run_one_iter` + escalation points; meaningful only for loop-model-controlled
  runners). Worth doing but should be a deliberate, separately-tested change —
  NOT bolted onto a live-running loop without sign-off.

Leave Homer's own `_loop_inner.sh` untouched until the ported features are
verified in the shared loop; then optionally point Homer at the shared file.

## Status

- Comparison complete; no code merged in this pass (awaiting explicit go-ahead on
  the invasive loop-level-Prime port, since the Mac Ralph loop is live).
- Ralph + AutoPilot already share one loop body (`57fdcf57…`, Mac + WSL).
