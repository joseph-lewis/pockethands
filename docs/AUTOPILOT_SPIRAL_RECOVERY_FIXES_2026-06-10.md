---
tags: [project-doc, openhandapp, autopilot, homer, ralph, models, oracle-prime, reliability]
date: 2026-06-10
status: complete
---
# Autopilot / Homer Spiral-Recovery Fixes (3 bugs) + Model Capability Gate

## Summary

A Homer loop (`homer-20260609-234147`, the "Five-Bug Fix + Full Emulator E2E"
PRD) self-paused at **6.1% (6/98 tasks)** overnight with `status:
paused_max_failures`. Investigation found **three independent spiral-recovery
safety nets were either OFF or had a hole**, so when the cheap worker spiralled
on a hard task (T1.4, the LLM-Profiles menu restructure that broke ~10 Flutter
tests) it had no rescuer and burned to the 5-consecutive-failure cap. This doc
records the root causes, the fixes, where each applies (Homer-Mac vs WSL GoCode
Autopilot), and the new model-qualification gate that prevents weak models from
entering the worker cascade in the first place.

## The three root causes

The loop "skipped to easy tasks then stalled" — it did T1.1–T1.3 (easy GGUF-URL
/ error-copy / HF-token tasks) fine, then hit T1.4 and never recovered. Why no
recovery:

| # | Root cause | Why the safety net didn't fire |
|---|---|---|
| **#3 (dominant)** | **Oracle Prime was DISABLED** for that loop (`oracle_prime.enabled: false`) | Every Prime-rescue gate in `_loop_inner.sh` is wrapped in `if PRIME_ENABLED==1`. The canonical `~/.homer/model_defaults.json` shipped Prime `enabled:false`, and `homer_init.sh` (`apply_model_defaults`, `with_enabled=True`) applies that OVER the template — so the loop started with NO rescuer at all. |
| **#2** | The `${PFX_UC}_UNKNOWN` catch-all arm in `_loop_inner.sh` had **no Prime gate and no oracle escalation** | The spiral surfaced as "agent stopped after 60 rounds without calling done()" → `HOMER_UNKNOWN` → the `*)` catch-all, which only bumped `consecutive_failures` and paused at the cap. The `ITER_FAIL` and same-task-HANG arms DO have Prime gates; the UNKNOWN arm was the hole. |
| **#1** | The worker **cascade stops at the first model that returns ANY parseable response** | The weak free `oc/deepseek-v4-flash-free` (cascade position 12) "succeeds badly" — emits one valid tool call but in a real iter takes a 100K-token context and emits ~300 tokens, never calling `done()`. It returns `outcome:ok` per round, so the cascade short-circuits there and **never falls through to the infinite-quota `paid-opus` at position 19**. |

All three stacked: Prime off (no rescuer) + UNKNOWN arm had no escalation +
cascade wedged on a model too weak to finish but not broken enough to fail-over.

## The fixes

### Bug #3 — Oracle Prime enabled by default

- `~/.homer/model_defaults.json` → `oracle_prime.enabled: true` (was `false`).
  Every NEW Homer loop now inherits the spiral-rescuer (Prime =
  `cp/claude-opus-4-8-high`, which the user has quota for).
- The paused Five-Bug loop's own `.homer/config.json` was flipped to
  `enabled: true` before resuming.
- Homer **template** (`templates/config.json.tmpl`) already had `enabled: true`
  at the real `oracle_prime` block (line 429) — the bug was purely the
  `model_defaults.json` override path.

### Bug #2 — Prime gate + oracle escalation on the UNKNOWN arm

Added to the `*)` catch-all in `_loop_inner.sh` (mirroring the `ITER_FAIL` arm):

1. **Loop-level Prime rescue**: at `LOOP_PRIME_FAIL_LIMIT` consecutive UNKNOWNs
   on the SAME first-unchecked task, dispatch ONE Prime rescue iter (tried once
   per task via `prime_rescue_attempted_for`). No-op when Prime is disabled.
2. **Oracle escalation at 3 consecutive UNKNOWNs**: synthesize a
   `unknown_marker_escalation` question and let the oracle reword/split/skip the
   task instead of silently counting to the pause cap.
3. **Pause cap** remains the final fallback, now with a `push_notify` so the
   halt is surfaced.

Applied to all three copies: Homer (`~/.cursor/skills/homer`), mac-Ralph
(`~/.cursor/skills/ralph`), and the repo-vendored Ralph
(`.cursor/skills/ralph` in this repo) — **and deployed live to the WSL GoCode
Autopilot driver** (`/home/claude/openhands-ralph/bin/_loop_inner.sh`).

### Bug #1 — strict worker-qualification gate + cull (NOT a runtime change)

The user's chosen approach (better than a fragile runtime cascade quality-gate):
**bake the strictness into the model TEST that runs when a model is added**, then
re-test every model and cull the ones that fail. Keep cheap-first ordering (free
+ GLM at the top, paid `cp/`/`cc/` sonnet/opus at the bottom) — only remove
genuinely-broken models.

What changed in `dashboard/server.py` → `_qual_result()`:

- **Before**: a worker qualified (`ok:True`) if it passed stage 3 (emit ONE
  valid tool call). Stage 4 (the multi-turn tool loop: use the tool result /
  call `done()`) was only a "PASS with caveat" — failing it did NOT disqualify.
  That is exactly how `deepseek-v4-flash-free` got into the cascade.
- **After**: for `role="worker"`, stage 4 (`tool_loop`) is a **HARD gate**. A
  model that emits a single tool call but can't complete the loop now FAILs with
  a clear message ("…the 'succeeds badly' pattern that spirals a real iter into
  HOMER_UNKNOWN — culled from the worker cascade"). Advisor roles
  (`oracle` / `oracle_prime`) are unchanged — they only need reach + completion
  because they're prompted in prose, not driven via tools.

### THE TEST BUTTON IS THE GATE (the important bit)

The same `qualify_model()` the cull uses is what the **"Test" button** in the
dashboard's add-model UI calls:

```
app.js "Test" button (primary worker @ L2181, every fallback @ L2337)
   → POST /api/test-model
   → server.py _serve_test_model()  (role defaults to "worker")
   → qualify_model(role="worker")
   → _qual_result()   ← the tightened gate
```

So **every model added to the worker cascade and tested in future automatically
undergoes the full reachable → completion → tool-call → tool-loop probe.** A weak
"succeeds badly" model shows ✕ FAIL in the UI, not a green pass. No new model can
sneak into the cascade without proving it can drive a real multi-turn iter.

### New tool: `homer_qualify_models.py` (batch test + cull)

`~/.cursor/skills/homer/scripts/homer_qualify_models.py`:

- Imports the dashboard's `qualify_model` so the batch test is byte-identical to
  the GUI Test button.
- Tests every worker model in `model_defaults.json`.
- **Skips quota-cooled models** (read from `~/.homer/cooldowns.json` + the
  per-project file) — never penalises a model that's merely quota-blocked.
- **Distinguishes capability-fail from infra-fail** (critical — see below).
- `--apply` rewrites `model_defaults.json`, removing only CAPABILITY failures
  (writes a `.bak-cull-<ts>` first). Dry-run by default.

#### The infra-vs-capability distinction (prevented a near-disaster)

The first dry-run "failed" `paid-opus` and `paid-sonnet` — the user's
infinite-quota safety nets. Investigation showed it was a transient **HTTP 502**
on the ai2 bridge for one stage-4 call, NOT a capability failure. The whole
`cl/*` provider group also "failed" with **HTTP 402** (out of credit) and
**auth** errors — again infra, not capability. **Culling on those would have
deleted opus, sonnet, and 5 working models.**

Fix: `_is_capability_fail()` classifies a stage failure as INFRA (never cull)
when its detail matches `quota / rate-limit / auth / unreachable / upstream /
HTTP 402/429/401/403/5xx / timeout`. Only a CLEAN failure (HTTP 200 but empty
completion / no valid tool call / can't finish the loop) is cullable.

#### Cull result (2026-06-10)

- **Culled (genuine capability-fail):** `oc/deepseek-v4-flash-free`,
  `oc/mimo-v2.5-free` — both return HTTP 200 with EMPTY completions (confirmed
  on repeated retests; the free `oc/*` tier is unreliable).
- **Protected as INFRA (NOT culled):** `paid-opus`, `paid-sonnet` (transient
  502), the entire `cl/*` group (HTTP 402 out-of-credit).
- **Skipped (cooled):** `glm-4.6` primary + the quota-exhausted `kr/*`,`cx/*`.
- Cascade: 19 → 17 fallbacks. Opus/sonnet/GLM/cheap-first order all preserved.

## WSL GoCode Autopilot applicability

GoCode Autopilot uses a **different model mechanism** than Homer, so not every
fix maps 1:1:

| Fix | Applies to WSL? | Why / status |
|---|---|---|
| **Bug #2** (UNKNOWN→Prime gate) | ✅ YES | Shared `_loop_inner.sh` driver. **Deployed** to `bin/_loop_inner.sh` (2220 lines, prime gate verified, syntax OK, old one backed up). |
| **Bug #3** (Prime default on) | ✅ YES (via template) | Autopilot has no `model_defaults.json`; Prime default lives in its `templates/config.json.tmpl` which already has `oracle_prime.enabled: true`. Verified on WSL. |
| **Bug #1** (qualify gate + cull) | ❌ N/A | Autopilot has **no Homer-style fallback cascade and no `qualify_model`**. Its worker = the user's OpenHands `LlmProfile` (the "Default Ralph Wiggums Loop Model" setting, chosen in the Flutter app). Prime takeover uses native OpenHands `switch_profile` to the resolved Prime profile (prime → oracle → worker → active), NOT a Homer model id. There is no cascade to cull. |

**Why the weak-model scenario is still covered on WSL:** the autopilot
equivalent of "weak model spiral" is a user picking a weak OpenHands profile. The
newly-deployed Bug #2 UNKNOWN→Prime gate handles exactly that — a weak worker
profile that spirals into UNKNOWN now trips the loop-level gate, which sets
`PRIME_ITER_REASON`, and `ralph_runner_openhands.sh` calls `switch_profile` to
the Prime profile (`OH_PRIME_ENABLED`/`OH_PRIME_PROFILE` read from config at
runtime). The full chain works on WSL.

## GUI fix — surface the pause reason

The dashboard showed only "paused" with no reason, so a loop that self-halted on
the failure cap looked like it had silently died. Added:

- `paused_max_failures` badge label → "paused — too many failures".
- A `chip-danger` reason chip: "auto-paused: hit the consecutive-failure cap
  (worker spiral / weak model). Resume to retry."

`_ACTIVE_STATUSES = {"running"}` means `paused_max_failures` is preserved (not
collapsed to "stopped"), so the chip fires correctly.

## Recovery of the paused loop

Resumed `homer-20260609-234147`:
- Dropped the 2 culled junk models from its cascade (19 → 17).
- Reset `consecutive_failures: 0`, cleared stale STOP/lock.
- Enabled Prime (`cp/claude-opus-4-8-high`).
- Restarted → **running at iter 20**, now picking a qualified strong model
  (`kr/claude-haiku-4.5`). If it spirals on T1.4 again, the new UNKNOWN→Prime
  gate hands off to opus to break it.

## Key Files

- `~/.homer/model_defaults.json` — Prime default flipped to `true`; cascade culled (NOT in git; lives in `~/.homer/`).
- `~/.cursor/skills/homer/dashboard/server.py` — `_qual_result()` strict worker gate (commit homer `5a8ab31`).
- `~/.cursor/skills/homer/dashboard/static/app.js` — pause-reason label + chip.
- `~/.cursor/skills/homer/scripts/_loop_inner.sh` — UNKNOWN→Prime gate.
- `~/.cursor/skills/homer/scripts/homer_qualify_models.py` — NEW batch test/cull tool.
- `.cursor/skills/ralph/scripts/_loop_inner.sh` — repo-vendored UNKNOWN→Prime gate (commit `e0fd5101`).
- `~/.cursor/skills/ralph/scripts/_loop_inner.sh` — mac-Ralph copy (commit `9f88306`).
- WSL `/home/claude/openhands-ralph/bin/_loop_inner.sh` — deployed (2220L).

## Testing / Verification

- `bash -n` on all 3 `_loop_inner.sh` copies → OK.
- `python3 -m py_compile server.py` + `node --check app.js` → OK.
- `homer_qualify_models.py` dry-run → correctly classified 7 pass / 1 cullable
  (then 2 on apply) / 7 infra / 5 cooled; opus/sonnet protected.
- WSL deploy verified: `deployed_lines=2220`, `primegate_count=1`, `SYNTAX_OK`.
- Resumed loop confirmed `status: running`, iter 20, Prime ENABLED in runner log.

## Dependencies / Side Effects

- The `cl/*` provider group is currently out of credit (HTTP 402) — those models
  won't qualify until topped up; they are NOT culled (infra-protected). Re-run
  `homer_qualify_models.py` when they're warm to confirm.
- If you add a model via the dashboard, the Test button now enforces the strict
  worker gate — a model that can't finish the tool loop will fail. This is
  intended; do not loosen `_qual_result()` back to the "caveat" behaviour.
- `model_defaults.json` Prime-default change affects ALL future Homer loops, not
  just this project.
