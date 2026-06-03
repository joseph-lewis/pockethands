---
tags: [project-doc, openhandapp, ralph, reliability, quota]
date: 2026-06-03
status: complete
---
# Ralph — Quota / Rate-Limit Blocks Never Count As Failures

## Summary

A quota / rate-limit block (Claude Max session limit, "currently overloaded",
OpenAI/endpoint HTTP 429, `insufficient_quota`) is **not a failure** — it is a
"come back later" signal, exactly like the box being offline for a few hours.
Before this fix, Ralph's main loop counted each quota-blocked iteration as a
**consecutive failure** and, after 5 in a row, halted the whole run with
`status: paused_max_failures`. On 2026-06-03 this wasted ~4 hours of overnight
runtime: the loop burned its 5 "failures" in ~85 seconds the moment it hit the
Claude Max session limit, then sat paused for hours while quota was available
again.

The loop now treats a quota block like an outage: it **sleeps and retries the
SAME task indefinitely**, never incrementing the failure counter, never tripping
`paused_max_failures`, and never wasting an iteration number. When quota returns
the loop resumes exactly where it left off.

## The Bug (root cause)

The quota path was **half-implemented**. The runner side was correct; the loop
side never finished the contract.

1. **Runner side (correct).** `ralph_runner_claude.sh` detects the Claude Max
   banner mid-iter via `QUOTA_FINGERPRINT_RE`, prints a `QUOTA_FAST_FAIL` line,
   and `exit 124`. Its own comments say the outer loop is supposed to
   "reclassify to RALPH_API_OFFLINE, sleep 60s, and try again — the standard
   offline-retry behavior … indefinite retry, no upper bound." It even
   references a function named `_iter_log_indicates_quota_blocked()`.

2. **Loop side (missing).** `_loop_inner.sh` **never implemented** that
   reclassification. `run_one_iter()` ignores the runner's exit code entirely —
   it only `grep`s the iter log for a `RALPH_*` marker. A quota block produces
   **no** `RALPH_*` marker, so:
   - `marker` is empty,
   - `ITER_HUNG` is 0 (the runner exited on its own; the watchdog didn't kill
     it), so no hang-question is synthesized,
   - the code falls through to `marker="RALPH_UNKNOWN"`.

3. **The fatal default case.** Back in the main loop, `RALPH_UNKNOWN` matches the
   `*)` catch-all in the marker `case`, which does:
   ```bash
   consecutive_failures=$((consecutive_failures + 1))
   ...
   if (( consecutive_failures >= MAX_CONSECUTIVE_FAILURES )); then
     json_set "$STATE" "status" "paused_max_failures"
     break
   fi
   ```
   So every quota-blocked iter counted as a failure, and 5 of them halted the
   run. Because quota fast-fail is *fast* (~10–17s/iter), all 5 happened in
   under two minutes — the loop paused almost instantly and stayed paused.

## The Fix

A **quota guard** in `_loop_inner.sh`, evaluated **before** the iter counter is
bumped and **before** the marker `case`:

```bash
run_one_iter "$iter"

if _iter_log_indicates_quota_blocked "$ITER_LOG"; then
  _qb="$(quota_backoff_seconds)"            # default 300s, tunable
  warn "  ⏳ iter $iter hit a QUOTA / rate-limit block (not a failure). Sleeping ${_qb}s, then retrying the SAME task. consecutive_failures unchanged ($consecutive_failures)."
  json_set "$STATE" "status" "waiting_on_quota"
  json_set "$STATE" "last_quota_block_at" "\"$(timestamp)\""
  ralph_notify ralph_waiting "iter $iter waiting on quota/rate-limit — will auto-resume when available"
  iter=$((iter - 1))                        # roll back so the SAME task retries
  sleep "$_qb"
  json_set "$STATE" "status" "running"
  continue                                  # re-enter loop; no failure counted
fi

json_set "$STATE" "total_iters_run" "$iter"
case "$ITER_MARKER" in
  ...
```

Key properties:

- **Never a failure.** `consecutive_failures` is left untouched — it can never
  reach `MAX_CONSECUTIVE_FAILURES` from quota blocks, so `paused_max_failures`
  can never fire on a quota block.
- **Never wastes an iter.** `iter=$((iter - 1))` rolls the counter back so the
  same tracker task gets a fresh attempt and we don't burn `MAX_ITER` on retries.
- **Indefinite.** There is no retry cap. The loop waits as long as the quota
  window lasts (could be minutes or hours) and auto-resumes — identical to how a
  multi-hour network outage would be ridden out.
- **Visible.** `status` is set to `waiting_on_quota` (with `last_quota_block_at`)
  so `/ralph-progress` and the app show the real reason instead of a scary
  "paused/failed" state. A best-effort `ralph_waiting` push notification is sent.

## The Detector

`_iter_log_indicates_quota_blocked()` returns 0 (blocked) only when the iter log
shows a quota/rate-limit fingerprint **and** the iter produced no successful
`RALPH_*` completion marker — so a real iter that merely *mentions* the word
"quota" in passing (e.g. while editing quota-handling code and finishing with
`RALPH_ITER_OK`) is never misclassified:

```bash
_iter_log_indicates_quota_blocked() {
  local log="$1"
  [[ -f "$log" ]] || return 1
  # A clean completion marker means the iter actually finished — never a block.
  if grep -qE 'RALPH_(ITER_OK|ALL_DONE|QUESTION|BLOCKED|WRONG_BRANCH)' "$log"; then
    return 1
  fi
  grep -qiE "$QUOTA_BLOCK_RE" "$log"
}
```

### Fingerprints (`QUOTA_BLOCK_RE`) — covers every runner kind

| Runner | Fingerprints matched |
|---|---|
| `claude-tmux` | `QUOTA_FAST_FAIL`, `hit your session limit`, `session limit · resets`, `/usage-credits to finish`, `Claude is currently overloaded`, `currently overloaded` |
| `python` / `openhands-conversation` | `rate.?limit`, `rate_limit_error`, `insufficient_quota`, `HTTP 429`, `"status": 429`, `Too Many Requests`, `quota … exceeded`, `exceeded your current quota` |

## Tunable

```jsonc
// .ralph/config.json
{
  "loop": {
    "quota_backoff_seconds": 300   // default; how long to sleep between quota retries
  }
}
```

Re-read live from `config.json` on every iteration via `quota_backoff_seconds()`,
so you can edit it mid-run without a restart. Default **300s (5 min)** — long
enough not to hammer the endpoint, short enough to resume promptly after a reset.

## New / changed states

| state.json field | meaning |
|---|---|
| `status: waiting_on_quota` | Loop is asleep waiting for quota; will auto-resume. **Not** an error. |
| `last_quota_block_at` | ISO timestamp of the most recent quota block. |

`/ralph-progress` renders `waiting_on_quota` as an informational ⏳ line
("sleeping and will auto-resume … no failure counted, nothing to do"), not as a
🔴 attention item.

## Files Changed (global + project-local copies kept in sync)

- `~/.cursor/skills/ralph/scripts/_loop_inner.sh` — quota detector
  (`_iter_log_indicates_quota_blocked`), `QUOTA_BLOCK_RE`,
  `quota_backoff_seconds()`, and the pre-`case` quota guard.
- `~/.cursor/skills/ralph-progress/scripts/report.sh` — `waiting_on_quota`
  informational attention line.
- `OpenHandApp/.cursor/skills/ralph/scripts/_loop_inner.sh` — synced copy.
- `OpenHandApp/.cursor/skills/ralph-progress/scripts/report.sh` — synced copy.

The fix is **global** (in `~/.cursor/skills/…`) so it applies to **every project's
Ralph loop**, not just OpenHandApp.

## Testing / Verification

- 7-case unit test of `_iter_log_indicates_quota_blocked` (all PASS): claude
  quota fast-fail, claude overloaded, OpenAI 429, `insufficient_quota`, real-work
  log that merely mentions "quota" + `RALPH_ITER_OK` (→ not blocked), a normal
  `RALPH_ITER_FAIL` (→ not blocked, handled by the real failure path), and an
  unknown non-quota exit (→ not blocked).
- `bash -n` syntax check on both `_loop_inner.sh` and `report.sh`, global +
  project-local.

## Operational Note — Live Loops

`_loop_inner.sh` is sourced once at supervisor launch; a **running** loop keeps
the old in-memory behaviour until its next (re)start. The fix takes effect for:
- any loop started/restarted after this change, and
- the next queue-advance spawn.

If a long-running loop is mid-flight when you apply this, restart it once
(`ralph_stop.sh` → `ralph_run.sh --unlimited`) to pick up the new quota handling.

## Why This Matters

Overnight autonomy is the whole point of Ralph. A quota window is the single most
common "transient unavailability" event for a Claude Max / hosted-endpoint loop,
and it was the one event guaranteed to silently kill a run. With this fix a quota
block is now indistinguishable from a network blip: the loop waits it out and
resumes, so a Claude Max session-limit reset (or an endpoint 429 storm) in the
middle of the night no longer wastes hours of would-be work.

## Related

- `docs/RALPH_QUEUE_REPOP_BUG_FIX.md` — the queue state-machine fix (different
  bug, same "don't silently waste an overnight run" theme).
- `AGENTS.md` rule 5/6 — Ralph state-file fragility and the queue state machine.

## WSL Server-Side Ralph (GoCode / openhands-conversation) — Already Protected

**Question:** does the WSL Windows-server Ralph (the server-managed
`openhands-conversation` loops, e.g. GoCode) need this same fix?

**Answer: No — it was already protected, and more thoroughly than the Mac.**

Investigation (2026-06-03):

- The server-side `ralph_supervisor.py` (overlay) is only a thin manager: it runs
  `ralph_init.sh` then spawns `ralph_run.sh --unlimited`. **The actual iteration
  loop on WSL is the same bash `_loop_inner.sh`**, vendored to
  `/home/claude/openhands-ralph/bin/` (per audit `T-RP-J6.5`), just with
  `runner.kind: openhands-conversation`.
- The **WSL copy of `_loop_inner.sh` is 1462 lines** vs the Mac's ~580 — it is a
  substantially newer version. It already contains a full quota-aware watchdog,
  built 2026-05-25 (see the `_loop_inner.sh.bak-quota-*` backups in the WSL bin):
  - `_iter_log_indicates_quota_blocked()` — a 2-pass detector (Pass A: verbatim
    Claude TUI banners; Pass B: HTTP error envelope `401/403/429/529` +
    quota-shaped keyword `rate_limit` / `quota exceeded` / `insufficient_quota` /
    `too many requests` / `tokens remaining: 0`). This covers the
    `openhands-conversation` runner's endpoint errors (429 / rate-limit) too.
  - `_iter_log_quota_reset_hint()` — parses the reset time from the log.
  - A post-iter guard that **reclassifies any quota-blocked iter to
    `RALPH_API_OFFLINE`**, writes a forensic `quota_detection.log`, and
    auto-resolves any hang-synthesized question.
  - The `RALPH_API_OFFLINE` case handler: **does NOT bump `consecutive_failures`,
    rolls the iter counter back, and the next loop pass calls `_wait_for_api`**
    which sleeps `loop.network.retry_interval_sec` (60s) and waits
    **indefinitely** until the API/endpoint is reachable again.
- Live check: the supervisor systemd unit is `active`; the one server project
  (`openhandapp`) was in `awaiting_human` with `consecutive_failures: 0` — a clean
  deliberate halt, not a quota-pause. Nothing was wrongly stuck.

**Net:** a usage/quota-limit event on the GoCode/OpenHands server loop already
keeps retrying forever and resumes when quota returns. The WSL box does **not**
hit the 4-hours-wasted bug and needs **no redeploy** for this.

### The real gap was the opposite direction

The richer quota+network-offline handling was built on **WSL** and never
back-ported to the **Mac** `~/.cursor/skills/`. Today's Mac fix closes the quota
half of that gap with a simpler equivalent. The Mac copy still **lacks** the
WSL's indefinite **network-offline** retry (`_wait_for_api` / `RALPH_API_OFFLINE`)
— a separate, pre-existing divergence. Recommended follow-up (not done here to
avoid a large risky merge mid-run): align the Mac `_loop_inner.sh` to the WSL
1462-line version (or vice-versa) so both hosts share one source of truth for
transient-unavailability handling.

## Follow-up (same day): Unified `_loop_inner.sh` — one source of truth

After the quota fix, we unified the divergent Mac and WSL loop bodies into a
single superset deployed identically to all hosts (user-requested).

### Why they had diverged

The Mac (`claude-tmux`) and WSL (`openhands-conversation`) copies of
`_loop_inner.sh` had drifted in **both** directions since 2026-05-25 — neither
was a clean superset:

| Feature | Mac (before) | WSL (before) |
|---|---|---|
| Quota no-fail retry | ✅ (simple, added earlier today) | ✅ (richer: 2-pass detector + reset-hint + forensic dump) |
| Network-offline indefinite retry (`_wait_for_api`/`RALPH_API_OFFLINE`) | ❌ | ✅ |
| Phone push notifications (`ralph_notify`) | ✅ (×9 call sites) | ❌ |
| Smart-extension watchdog | ✅ | ✅ |
| Queue auto-advance | ✅ | ✅ |
| Runner kinds (python/claude-tmux/openhands-conversation) | ✅ | ✅ |

### The merge

- **Base:** the WSL 1462-line version (has offline-retry + the richer quota
  detector). It is already runner-agnostic — it dispatches on `runner.kind` and
  still supports `claude-tmux`; helpers come from `_common.sh`; no hardcoded
  `/home/claude` paths; the network-probe URL defaults to `api.anthropic.com`
  and is overridable via `loop.network.check_url`.
- **Ported in:** the Mac's `ralph_notify` function (env block + definition) plus
  5 lifecycle call sites — `ralph_completed` (tasks done / ALL_DONE),
  `ralph_waiting` (quota block), `ralph_halted` (3-consecutive-failure
  escalation), and `ralph_question` (question raised). All best-effort
  (`2>/dev/null || true`) so a push can never break the loop.
- **Result:** a 1523-line file, **sha256 `57fdcf57…`**, deployed byte-identical
  to: Mac project-local (`.cursor/skills/ralph/scripts/`), Mac global
  (`~/.cursor/skills/ralph/scripts/`), and WSL
  (`/home/claude/openhands-ralph/bin/`). `bash -n` clean everywhere.

### Single source of truth — the caveat answered

The PTY-vs-endpoint difference lives entirely in the separate
`ralph_runner_*.sh` files (`ralph_runner_claude.sh` for tmux/PTY,
`ralph_runner_openhands.sh` for the OpenHands endpoint), **not** in
`_loop_inner.sh`. The loop only cares about the shared prompt-file / exit-marker
contract. So one `_loop_inner.sh` can drive all runner kinds with **no caveats**
— which is exactly what we now have.

### Deploy mechanics + a rule-5 gotcha we hit

- WSL has no working scp subsystem from the Mac bridge; the file was transferred
  by chunked base64 over the SSH→`wsl` bridge with per-chunk size verification,
  then decoded on WSL and **sha256-verified equal** before swapping in (backup
  kept as `_loop_inner.sh.bak-premerge-<ts>`).
- **Rule-5 incident (and recovery):** restarting the Mac loop ran
  `ralph_run.sh`, whose git stash/branch dance **stashed the uncommitted
  merged project-local file**, reverting the working tree to the old 811-line
  committed version. The *global* `~/.cursor` copy (untracked) survived and is
  what the running loop actually executes, so the live loop was never affected.
  Recovery: restored project-local from the known-good global copy and
  **committed immediately** (`ae660db`) so the next stash/pop can't revert it,
  then dropped the now-redundant stash. This is precisely the
  "commit overlay/script edits BEFORE any Ralph operation" discipline in
  `AGENTS.md` rules 5/6.

### Verification

- All four locations (Mac project, Mac global, WSL, git `HEAD`) byte-identical
  at sha256 `57fdcf57…`.
- Mac loop restarted on the merged file and **resumed cleanly** — tracker showed
  "4 unchecked, 3 done" (the 3 completed tasks preserved), iter-006 progressing,
  `consecutive_failures: 0`, no false offline/quota triggers.
- WSL had no active loop (project in `awaiting_human`); the merged file is in
  place for its next start.
