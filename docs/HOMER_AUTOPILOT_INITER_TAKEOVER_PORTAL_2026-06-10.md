---
tags: [project-doc, pockethands, homer, autopilot, ralph, observability, oracle-prime]
date: 2026-06-10
status: complete
---
# In-Iter Prime Takeovers — Portal Wiring (Homer + Autopilot)

## Summary
The Homer dashboard's "Rescues — Prime takeovers" panel showed **0 rescues**
even though the new semantic detectors had escalated to Oracle Prime **24+
times in one run**. Root cause: the in-iteration SPIRAL / PROGRESS-STALL
takeovers were only written to `agent.log`, never to the SQLite `rescues`
ledger the portal reads (that ledger was written *only* by the loop-level
`_verify_complete.sh` Prime-on-REOPEN path). This doc records the fix — a typed
breadcrumb → ingest → split-panel pipeline on Homer, and the data-capture
parity port to GoCode Autopilot (`state.json` counters → `get_status()`).

It also documents two **non-bugs** the user reported that turned out to be the
portal being *correct*, so future sessions don't "fix" working behaviour.

## The three reported discrepancies — verdicts

| # | User observation | Verdict | Action |
|---|---|---|---|
| A | Portal says `nemotron` active, agent said `opus` | **Portal CORRECT/live** | None — agent's earlier "opus is worker" was a misread of a Prime-takeover log line. The pill reads live `__HOMER_CALL__` breadcrumbs. |
| B | Portal `0 rescues` despite 20+3 takeovers | **Real gap — FIXED** | Wire in-iter takeovers into the `rescues` ledger + split the GUI panel. |
| C | "Why opus before paid-sonnet / cc 9router?" | **CORRECT by design** | None — `opus` had 69 calls, ALL under `oracle_prime`, ZERO as worker. Opus is the Prime "big gun"; the worker cascade (sonnet→deepseek→haiku→nemotron) is untouched. |

The ledger proof for A & C (from `usage.db`, one run):

```
role          served_model                 calls
oracle_prime  cp/claude-opus-4-8-high        69   <- opus is PRIME ONLY
worker        cc/claude-sonnet-4-6          292
worker        oc/deepseek-v4-flash-free     180
worker        kr/claude-haiku-4.5           160
worker        oc/nemotron-3-ultra-free       48   <- the live worker
```

## What Changed

### Homer (the live, visible bug) — `~/.cursor/skills/homer/`

1. **`scripts/homer_runner.py`** — added `_emit_rescue_breadcrumb(kind,
   round_num, worker_model, prime_model, *, detail)` which writes a
   `__HOMER_RESCUE__ {json}` line to stderr (→ `agent.log`). Called at BOTH
   in-iter takeover sites (`spiral` and `progress_stall`), capturing the WEAK
   `active_model` **before** `_enter_prime()` swaps it.

2. **`scripts/homer_usage.py`** — `cmd_ingest` now also scans each log for
   `__HOMER_RESCUE__` (and a legacy `RE_RESCUE_LEGACY` matcher for the
   pre-fix human-readable `TAKING OVER at round N` lines) and writes a
   `rescues` row with `reason=<kind>`. Deduped by
   `(project, run_id, iter, reason, IFNULL(round,-1))` so re-ingest is
   idempotent and **backfills historical takeovers**. Added a nullable
   `round` column to `rescues` (loop-level rows leave it NULL → never
   collides with in-iter rows).

3. **`dashboard/server.py`** — `project_rescues()` adds a `by_reason` split:
   `in_iter_takeovers` (= spiral + progress_stall), `loop_reopens`
   (= verify_reopen + loop_fail), plus `spiral_takeovers` /
   `progress_stall_takeovers`.

4. **`dashboard/static/app.js`** — header shows split chips ("N in-iter
   takeovers" with a spiral/stall hover, + "N loop reopens"); the ledger maps
   the raw `reason` enum to friendly labels ("same-action spiral", "progress
   stall") with the `detail` breadcrumb on hover.

**Live result:** one re-ingest backfilled **24 rescues** (21 progress_stall +
3 spiral), exactly matching the agent's reported counts. Re-ingest adds 0
(idempotent). The live `/api/project/<id>/rescues` endpoint returns the split.

### Autopilot parity (GoCode WSL, `openhands-conversation` runner)

Autopilot has **no SQLite ledger and no web dashboard** — its only status
surface is `state.json`, read by `ralph_supervisor.get_status()` → the GoCode
Flutter app. So the parity move is data-capture, not a ledger:

5. **`.cursor/skills/ralph/scripts/ralph_runner_openhands.sh`** — added
   `oh_bump_takeover <kind>` which atomically increments
   `prime_takeovers_spiral` / `prime_takeovers_progress_stall` / a combined
   `prime_takeovers_total` in `state.json` via `jq` + `mktemp`/`mv`.
   `oh_prime_takeover()` gained a `kind` 5th param; both call sites pass
   their kind. `OH_STATE_FILE` is set in `oh_main`.

6. **`.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`**
   — `get_status()` payload exposes the three `prime_takeovers_*` fields
   (default 0 for loops that predate the runner change).

7. **`.pockethands-patches/v0/tests/ralph/test_ralph_supervisor.py`** — +2
   tests (surfaces counts; defaults to 0).

## Architecture / Design Decisions

- **Why a breadcrumb, not a direct DB write in `homer_runner.py`?** The runner
  (`run_agent`) doesn't receive project/run/iter — those are known only by the
  ingestion layer (`homer_usage.py`) which already scans `__HOMER_CALL__`. So
  the runner emits a typed line; ingest (which has the context) writes the row.
  This mirrors the existing token-attribution pipeline exactly.

- **Two event classes, one ledger.** Loop reopens (`verify_reopen`) and in-iter
  takeovers (`spiral`/`progress_stall`) mean different things, so the panel
  splits them by `reason` rather than merging into one misleading number.

- **Legacy backfill.** Logs written before the breadcrumb existed only have the
  human-readable `TAKING OVER` lines, so `RE_RESCUE_LEGACY` parses them too —
  letting one re-ingest surface a run's entire takeover history.

- **Double-count safety.** Post-fix, a single takeover emits BOTH a
  `__HOMER_RESCUE__` line AND a legacy `TAKING OVER` line. Both carry the SAME
  `round_num`, and dedup is on `(iter, round, reason)`, so the second match is
  collapsed. No double-count.

- **Autopilot: counter, not ledger.** Building a full SQLite ledger + Flutter
  panel for Autopilot is a larger piece. The minimal, correct parity is to
  capture the data server-side (`state.json` + `get_status()`) so the GoCode
  app *can* render "Prime stepped in N times" in a follow-up. The runner change
  is deployed; the supervisor overlay is staged for the next image rebuild.

## Key Files
- `~/.cursor/skills/homer/scripts/homer_runner.py` (breadcrumb emit)
- `~/.cursor/skills/homer/scripts/homer_usage.py` (`_ingest_rescues`, schema)
- `~/.cursor/skills/homer/dashboard/server.py` (`project_rescues` split)
- `~/.cursor/skills/homer/dashboard/static/app.js` (chips + labels)
- `.cursor/skills/ralph/scripts/ralph_runner_openhands.sh` (`oh_bump_takeover`)
- `.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`

## Testing / Verification
- `pytest test_ralph_supervisor.py` → **68 passed** (66 + 2 new).
- OH prime/spiral/handback/disabled-parity suites → **PASS**.
- `bash -n` + `shellcheck -S error` clean on the runner; `python ast` + `node -c` clean.
- Live ingest: backfilled 24, re-ingest idempotent (0), live endpoint returns split.
- **Known pre-existing failure:** `test_loop_spiral_detection.sh` fails with
  `PROJECT_ROOT: unbound variable` at `_loop_inner.sh:25` — identical on HEAD,
  a harness-setup bug, unrelated to this change.

## Deployment
- **Homer:** edited directly in the global `~/.cursor/skills/homer/` — the live
  loop runs the global `_loop_inner.sh`/`homer_runner.py`, so the next iteration
  picks up the breadcrumb automatically. Dashboard restarted.
- **WSL Autopilot runner:** patched at `/home/claude/openhands-ralph/bin/`
  (5/5 pieces verified, `bash -n` OK, no loop running). 1 patch hunk landed via
  direct sed due to file divergence; all call sites confirmed.
- **WSL supervisor overlay:** staged into
  `/home/claude/openhands-build/current/patches/v0/` — baked on the next
  `systemctl --user restart openhands-app` image rebuild (runbook §2.5).

## Dependencies / Side Effects
- The `rescues` table gains a nullable `round` column (idempotent migration).
- `homer_usage.py ingest` output now also reports "N new in-iter rescue row(s)".
- No behaviour change to the loops themselves — this is purely observability.
- Sentinel review was attempted but hit a transient 429 quota on all 9 modules
  (non-blocking); self-verified via the tests above. Re-run when quota recovers.
