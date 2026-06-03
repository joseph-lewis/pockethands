---
tags: [project-doc, pockethands, ralph, homer, autopilot, loop, infrastructure]
date: 2026-06-03
status: complete
---
# Unified Single-Source Ralph / Homer / AutoPilot Loop

## Summary

`_loop_inner.sh` — the core driver of every autonomous coding loop — is now a
**single prefix-agnostic file shared byte-identically** across all four
installs:

| Install | Path | git repo |
|---|---|---|
| Ralph (Mac global) | `~/.cursor/skills/ralph/scripts/_loop_inner.sh` | `~/.cursor/skills` |
| Ralph (project-local) | `OpenHandApp/.cursor/skills/ralph/scripts/_loop_inner.sh` | `OpenHandApp` |
| Homer (Mac global) | `~/.cursor/skills/homer/scripts/_loop_inner.sh` | `~/.cursor/skills/homer` |
| AutoPilot / GoCode (WSL) | `/home/claude/openhands-ralph/bin/_loop_inner.sh` | vendored (not git) |

All four carry **sha256 `6a26463fdef168cd37a1a0a921aef95c38c48dc29eee5a7868599d1916af08a5`**
(1910 lines). One file, one source of truth.

The file **auto-detects its prefix** (`homer` | `ralph`) from `$SCRIPT_DIR` at
runtime and selects ALL behaviour purely from the project's own `config.json`.
There is nothing host- or tool-specific baked into the loop body any more.

## What Changed

- Picked **Homer's `_loop_inner.sh` as the superset base** (it was the more
  feature-rich of the two — see "Feature inventory" below).
- Genericized every `HOMER_`/`homer_`/`.homer/` literal so the same file runs
  as either tool, driven by a `PFX`/`PFX_UC` pair detected from the skill
  folder name.
- Grafted in the two Ralph-only subsystems Homer lacked (4-arm runner dispatch
  + `push_notify`).
- Normalized agent-emitted markers at the single extraction point so **no
  prompt templates had to change** (ralph prompts still emit `RALPH_*`, homer
  prompts still emit `HOMER_*`; the loop accepts both and rewrites to its own
  prefix internally).

## Architecture / Design Decisions

### Prefix auto-detection (the key to "one file")

```bash
case "$SCRIPT_DIR" in
  */homer/scripts|*/homer)                    PFX="homer"; PFX_UC="HOMER" ;;
  */ralph/scripts|*/ralph)                    PFX="ralph"; PFX_UC="RALPH" ;;
  */openhands-ralph/bin|*/openhands-ralph/*)  PFX="ralph"; PFX_UC="RALPH" ;;  # WSL/AutoPilot
  *)                                          PFX="ralph"; PFX_UC="RALPH" ;;  # safe default
esac
```

Everything downstream is derived from `PFX`:
- prompt dir: indirect read of `${PFX_UC}_PROMPTS` (exported by `<pfx>_run.sh`)
- API key fallback: indirect read of `${PFX_UC}_API_KEY`
- sibling scripts: `${SCRIPT_DIR}/${PFX}_runner.py`, `${PFX}_answer_question.sh`, …
- state dir: `.${PFX}/` (questions, queue.json, loop.lock, journal.md, …)
- git author identity, `synthesized_by:` tags, restart hints, watchdog plist refs

### Marker normalization (why prompts didn't have to change)

The agent prints an exit marker (`RALPH_ITER_OK`, `HOMER_QUESTION`, …) that the
prompt template tells it to emit. The loop extracts it with a **prefix-agnostic
grep, then normalizes to the install's own prefix**:

```bash
marker="$(grep -oE '(RALPH|HOMER)_(ITER_OK|ITER_FAIL|ALL_DONE|WRONG_BRANCH|BLOCKED|QUESTION)' "$ITER_LOG" | tail -1 || true)"
[[ -n "$marker" ]] && marker="${PFX_UC}_${marker#*_}"
```

After this one line, every downstream `case`/`==`/`!=` stays literal
`${PFX_UC}_…`. Consequence: **ralph keeps its `RALPH_*` prompts, homer keeps its
`HOMER_*` prompts** — both are accepted, neither file needed editing. This was
the single most important design choice for a zero-regression merge.

### Behaviour is config-driven, not code-driven

The two tools' `config.json` key namespaces are **disjoint**, so a single loop
reading both sets has no collisions:

- **Homer-only keys** (inert under a Ralph config): `oracle_prime.*`,
  `runner.fallback_models`, `runner.insecure_tls`, `runner.mcp.*`,
  `runner.context.*`, `runner.temperature`, `loop.fallback_models`,
  `loop.oracle_model`.
- **Ralph-only keys** (inert under a Homer config): `runner.claude_*`,
  `runner.openhands.*`.

Each tool sets only the keys it uses; the other tool's subsystems stay dormant.

## Feature inventory (everything in the unified loop)

### Runner dispatch — 4 kinds (`case "$RUNNER_KIND"`)

| Kind | Drives | Notes |
|---|---|---|
| `openai` \| `python` | `<pfx>_runner.py` (self-contained OpenAI-compatible tool-using agent) | Full flag set: `--api-key --temperature --insecure --mcp-config --context-config --prime-* --fallback-models`. Drives local models, hosted models, AND Claude exposed via an OpenAI-compatible **bridge** URL (the "3 endpoints" path). |
| `claude-tmux` | Claude Code interactively in tmux | Mac/Anthropic; `--chrome` on by default. |
| `openhands-conversation` | the user's per-user OpenHands conversation | curl+jq, JWT-isolated; no claude binary. |
| *(default)* | falls back to `openai`/`python` | unknown kinds warn + degrade gracefully. |

### Resilience & recovery

- **Indefinite network-offline retry** (`_wait_for_api`): probes the endpoint
  before each iter; on outage, sleeps `loop.network.retry_interval_sec` and
  re-probes forever (honors STOP file mid-wait). No max-wait cap — overnight
  outages don't kill the loop, don't count as failures.
- **Quota / rate-limit handling**: a 2-pass detector (`QUOTA_BLOCK_RE` verbatim
  strings + anchored keyword regex, plus reset-hint parsing) reclassifies
  quota blocks as `*_API_OFFLINE` → sleep-and-retry, **never** a failure.
- **`_derive_check_url`**: derives the probe URL (`scheme://host[:port]/`) from
  the configured endpoint, so the network probe matches whatever endpoint the
  worker actually uses.
- **Smart-extension watchdog**: instead of killing at `hang_timeout_seconds`,
  extends the budget while the agent's `agent.log` is demonstrably growing
  (productive), up to `hang_max_extensions` × `hang_productive_extend_seconds`,
  capped at `hang_max_total_seconds`. Live-editable mid-loop via config.json.
- **Same-task hang spiral detector**: counts consecutive hangs on the same
  first-unchecked tracker line; escalates (chunk / increase-budget / guardrail)
  rather than re-trying the same too-big task forever.

### Oracle Prime (from Homer)

- **In-iter takeover** (`<pfx>_runner.py`): when the in-process spiral detector
  sees the same `(tool, arg)` repeated `oracle_prime.spiral_threshold` rounds,
  it swaps to the stronger Prime model mid-conversation, breaks the blocker,
  then hands back to the cheap worker.
- **Loop-level takeover** (the loop): when the SAME task fails iter-after-iter
  (consecutive-failure or same-task-hang escalation), the loop runs the **entire
  next iter** with the Prime model as the worker from round 1, then hands back.
  Gated on `oracle_prime.enabled` + `oracle_prime.loop_fail_limit`. Inert under
  a Ralph config that has no `oracle_prime.*` block.

### Model failover (from Homer)

- **`fallback_models`**: a CSV of sibling models (`runner.fallback_models` →
  `loop.fallback_models`) the runner reaches for when the primary model's worker
  pool 429s out / has no live workers. Survives a single model variant going
  workerless instead of hard-failing.

### Push notifications (from Ralph)

- **`push_notify()`** (formerly `ralph_notify`): best-effort phone push to the
  OpenHands `/api/v1/ralph/notify` endpoint. Fires on:
  - `ralph_question` — an iter raised a question (needs human/oracle)
  - `ralph_halted` — consecutive failures hit the cap (loop paused)
  - `ralph_completed` — all tasks done / iter reported ALL DONE
  - `ralph_waiting` — endpoint unreachable (network/quota) → waiting, auto-resume
  - Credentials from `runner.openhands.*` (`base_url`, `jwt` / `${PFX_UC}_OH_JWT`,
    `conversation_id`). **Silent no-op** when unconfigured (Homer configs lack
    these keys). JWT is never echoed to the log.

### Queue state machine + auto-advance

- Marks the running PRD `completed`/`failed` in `.${PFX}/queue.json` at loop end.
- On a clean finish with a queued `pending` PRD: archives `.${PFX}/` and spawns
  the next PRD (`--from-queue-advance`). Self-healing + a safety net that refuses
  to re-pop an already-shipped PRD (see `RALPH_QUEUE_REPOP_BUG_FIX.md`).

### Learning / guardrails

- Auto-skip after N same-task hangs (writes a FOLLOW-UP + journal entry +
  guardrail lesson), with an `auto_skip_allowed` interlock so loop-level Prime
  gets first refusal before auto-skip pre-empts it.
- `synthesized_by:` question files for hang / blocked / consecutive-failure
  escalations so the oracle has full context.

## Key Files

- `_loop_inner.sh` (all 4 locations) — the unified driver.
- `<pfx>_runner.py` / `ralph_runner_claude.sh` / `ralph_runner_openhands.sh` —
  the per-runner-kind sibling scripts (resolved by `${PFX}_…`).
- `<pfx>_run.sh` — exports `${PFX_UC}_PROMPTS` + the env the loop needs.
- `/tmp/build_unified_loop.py` — the deterministic, re-runnable transform that
  produced the unified file from Homer's base (kept for auditability).

## Testing / Verification

- `bash -n` clean on all copies.
- `shellcheck -S error`: **0 errors** (same as the pre-merge ralph baseline);
  no NEW warnings introduced (the 7×SC2254 + 1×SC2034 are pre-existing Homer
  style, benign).
- Prefix detection smoke-tested across all 4 install paths
  (homer/scripts→homer; ralph/scripts→ralph; OpenHandApp ralph→ralph;
  WSL `openhands-ralph/bin`→ralph).
- Confirmed the runner-dispatch `case` (with its `local` decls) sits inside
  `run_one_iter()` so `local` is valid.
- WSL copy transferred via checksum-verified chunked base64; installed sha256
  **matches the Mac copies exactly**.
- Confirmed both prompt template sets (`RALPH_*` and `HOMER_*`) match the
  prefix-agnostic extraction grep.

## Dependencies / Side Effects

- **If you edit `_loop_inner.sh`, edit it once and re-deploy to all 4 locations**
  (re-run the transform or copy the file + verify sha256). They MUST stay
  identical — that's the whole point.
- Backups were taken at each location as `_loop_inner.sh.bak-unified-<ts>` for
  rollback. They are NOT committed (local safety only).
- WSL `openhands-ralph/bin` is vendored (not a git repo) — its copy is tracked
  only by this doc + the Mac repos.
- No prompt templates, runner scripts, `_run.sh`, or `_archive_and_advance.sh`
  were changed — only `_loop_inner.sh`. The runner sibling scripts must continue
  to exist under each skill folder with their `<pfx>_` names (they already do).
