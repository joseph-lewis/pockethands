---
tags: [project-doc, pockethands, homer, autopilot, ralph, oracle-prime, cost, tuning]
date: 2026-06-10
status: complete
---
# Oracle Prime Handback Tightening (Homer + Autopilot)

## Summary

Telemetry from a real Homer run showed **Oracle Prime grinding to its round
cap instead of handing control back** to the cheap worker: ~21 in-iter
takeovers but only ~9 voluntary `handback()` calls, with Prime (the expensive
"big gun" model — e.g. `cp/claude-opus-4-8-high`) consuming **~35% of
wall-time and ~30% of tokens** for a fraction of the iterations. Prime's job
is to *unblock* the cheap worker and immediately return — not to finish the
task. It was doing too much because (a) the hard rounds cap was a loose **12**
and (b) the takeover prompt never told it to minimise scope.

This change **lowers the Prime hard rounds cap 12 → 8** and **sharpens every
takeover prompt** with explicit "scope discipline": *do the minimum to break
THIS blocker, then `handback()` immediately — ideally 2-4 rounds; do not keep
working just because rounds remain.* Applied to **both Homer (global) and
GoCode Autopilot** (project-local Ralph + the live WSL deploy).

## Why this is more cost-effective (the diagnosis)

- Nemotron (the live cheap worker) is **not "weak"** — it passes the worker
  gate and handles most rounds fine. It struggles only with complex multi-step
  reasoning blockers, which is exactly when Prime *should* step in. So the
  cheap-tries-first → Prime-rescues design is correct.
- The inefficiency was **Prime's scope**, not the architecture. With a cap of
  12 and no "minimise + hand back" instruction, Prime treated a takeover as
  license to keep going until it hit the cap. ~12 of 21 takeovers hit the cap
  rather than handing back voluntarily.
- The current hybrid (cheap worker + Prime rescues) was already ~60-65% cheaper
  than running everything on Opus. Tightening Prime's handback pushes that
  toward ~80% by returning control to the cheap worker sooner.
- **8 is the chosen cap** (user suggested 6-8): still enough rounds to break a
  genuinely hard blocker (diagnose → fix → verify → record lesson → hand back),
  but a firm backstop so a non-handing-back Prime can't grind a whole iter.

## What Changed

### Homer (global — `~/.cursor/skills/homer/`)

- **`scripts/_loop_inner.sh`** — `PRIME_MAX_ROUNDS` default **12 → 8** (the
  loop-level rescue cap; passed to the runner as `--prime-max-rounds`). This is
  the value the running loop froze at startup; the global default now seeds 8
  for all future loops. The running loop also had its live
  `.homer/config.json → oracle_prime.prime_max_rounds` set to 8, which takes
  effect on its next restart (the value is read once at loop init, not per-iter).
- **`scripts/homer_runner.py`** — BOTH in-iter takeover prompts (the
  same-action **spiral** site and the semantic **progress_stall** site) gained:
  - A `SCOPE DISCIPLINE` paragraph near the top: *"you are an EXPENSIVE model on
    a short leash. Do the MINIMUM to break THIS blocker, then hand back
    IMMEDIATELY. Do NOT keep going to 'finish the task' — that's the cheap
    worker's job."*
  - A rewritten closing step: *"The MOMENT the blocker is broken and the worker
    can take the next concrete step, call `handback()`. Hand back EARLY — you
    have a hard budget of N rounds but the GOAL is to use as FEW as possible
    (ideally 2-4). Holding control is expensive; do not keep working just
    because rounds remain."*

### Autopilot / Ralph (project-local + Mac global + live WSL)

- **`.cursor/skills/ralph/scripts/ralph_runner_openhands.sh`** (the production
  `openhands-conversation` worker driver):
  - `OH_PRIME_MAX_ROUNDS` default `${OH_PRIME_MAX_ROUNDS:-12}` → `:-8`.
  - `oh_main` config read `jq '.oracle_prime.prime_max_rounds // 12'` → `// 8`
    and the non-numeric guard `|| OH_PRIME_MAX_ROUNDS=12` → `=8`.
  - `oh_prime_takeover` **briefing** rewritten with the same SCOPE DISCIPLINE +
    early-handback language, now interpolating the resolved
    `${OH_PRIME_MAX_ROUNDS}` so the model sees its actual budget. (The variable
    is set at the global default line 85 and re-read from config in `oh_main`
    *before* the takeover function builds the briefing, so it always resolves.)
- **`.cursor/skills/ralph/scripts/_loop_inner.sh`** — `PRIME_MAX_ROUNDS`
  default **12 → 8** (loop-level rescue cap; mirrors Homer).
- **`.cursor/skills/ralph/templates/config.json.tmpl`** — scaffold
  `"prime_max_rounds": 12` → `8`, so **newly created** Autopilot loops inherit
  the tighter cap (the comment documents the 12→8 rationale).
- **`.cursor/skills/ralph/scripts/tests/test_oracle_prime_config_scaffold.sh`**
  — the scaffold-default assertion updated `12` → `8` to match the template.
- **Mac global `~/.cursor/skills/ralph/scripts/_loop_inner.sh`** — same 12→8
  (kept consistent with project-local so a global-install Ralph behaves the
  same).

## Architecture / Design Decisions

- **One number, three layers (Autopilot).** `OH_PRIME_MAX_ROUNDS` governs
  *in-iter* takeovers (the runner's `oh_poll_loop`); `PRIME_MAX_ROUNDS` in
  `_loop_inner.sh` governs *loop-level* rescue iters; the config template seeds
  the value a fresh loop reads. All three lowered to 8 so the behaviour is
  consistent regardless of which path escalates to Prime.
- **Prompt + cap together.** Lowering the cap alone would just truncate Prime
  mid-thought at round 8 (a hard backstop). The prompt change makes Prime *want*
  to hand back early (target 2-4 rounds), so the cap is rarely the thing that
  stops it — it's a safety net, not the primary mechanism. Both are needed.
- **Why 8, not 6.** A full Prime rescue legitimately needs: read context →
  diagnose the real root cause → apply + verify the fix → append a durable
  guardrail lesson → hand back. That's ~4-6 rounds in the worst genuine case;
  8 leaves margin without inviting a grind. 6 risked truncating a real fix.
- **Running loops vs new loops.** Homer/Autopilot read `prime_max_rounds` at
  loop init, not per-iteration, so an already-running loop keeps its startup
  value until restart. The global script + template defaults guarantee every
  *future* loop starts at 8; the one running Homer loop had its live config set
  to 8 for its next restart.

## Key Files

- `~/.cursor/skills/homer/scripts/_loop_inner.sh` — Homer Prime cap default.
- `~/.cursor/skills/homer/scripts/homer_runner.py` — both Homer takeover prompts.
- `.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` — OH cap default +
  config read + `oh_prime_takeover` briefing.
- `.cursor/skills/ralph/scripts/_loop_inner.sh` — Autopilot loop-level cap.
- `.cursor/skills/ralph/templates/config.json.tmpl` — scaffold default for new
  loops.
- `.cursor/skills/ralph/scripts/tests/test_oracle_prime_config_scaffold.sh` —
  updated assertion.

## Testing / Verification

- `bash -n` clean on all edited shell scripts (project-local + WSL + Mac global).
- `shellcheck -S error ralph_runner_openhands.sh` → **0 errors**.
- `ast.parse homer_runner.py` → OK.
- OH Prime suites **PASS**: `test_oracle_prime_takeover_handback.sh`,
  `test_oracle_prime_spiral_detection.sh`, `test_oracle_prime_disabled_parity.sh`.
- `test_oracle_prime_config_scaffold.sh`: fails 12/20 **identically on HEAD**
  (a pre-existing `FileNotFoundError` harness-env issue in the `-high` variant
  block, unrelated to this change). The `prime_max_rounds default 8` assertion
  itself is correct against the new template.
- Sentinel review submitted (run `q0pkq4xee…`); reviewer model hit a transient
  **429 usage-limit** on 8/8 modules (same upstream quota as the prior phase,
  ~8 min reset) — non-blocking, not a code defect. Re-run once quota recovers.

## Deployment

Mac is source-of-truth; WSL is the deploy target. **No Autopilot loop was
running** at deploy time (verified `pgrep _loop_inner.sh` empty).

- **Homer:** edited directly in global `~/.cursor/skills/homer/` (the live loop
  runs the global scripts) — the prompt changes take effect on the next
  iteration; the cap default takes effect on the next loop restart.
- **WSL Autopilot** (`/home/claude/openhands-ralph/bin/` + `../templates/`): all
  3 files patched via targeted, idempotent Python string-replace (not whole-file
  copy — `_loop_inner.sh` has diverged across installs). Backups created
  (`.bak-handback-20260610-162025`); `bash -n` + template JSON parse verified
  clean; anchors confirmed present (`OH_PRIME_MAX_ROUNDS:-8`, `SCOPE
  DISCIPLINE`, `PRIME_MAX_ROUNDS=8`, `"prime_max_rounds": 8`).

## Dependencies / Side Effects

- **Behaviour change (intended):** Oracle Prime now hands back to the cheap
  worker after far fewer rounds. If a future task genuinely needs Prime to do
  more, raise `oracle_prime.prime_max_rounds` in that loop's config — the cap is
  per-loop overridable; only the *default* changed.
- **No change to the worker cascade or which model is Prime** — this only tunes
  how long Prime holds control once it takes over.
- Running loops keep their startup cap until restart (see "Running loops vs new
  loops" above).
- If you edit `_loop_inner.sh` again, the four installs (Homer global, Ralph
  global, project-local, WSL) have **diverged** — apply targeted patches, never
  whole-file copy.
