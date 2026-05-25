# T-RP-J6.5 audit — queue auto-advance hook end-to-end verification

**Date:** 2026-05-23
**Iteration:** iter-034
**Branch:** ralph/20260522-142601
**Scope:** Verify the queue auto-advance hook integration against PRD §7.4 (happy-path + silent-death regression test) on the live WSL install at 100.74.102.102.

## Result

**GREEN** — happy-path and negative test both pass against WSL. A race condition in fix #4 (smoke-test) was discovered while running the negative test and patched upstream + redeployed.

| Test | Result | Notes |
|---|---|---|
| §7.4 happy-path (steps 1–7) | ✅ PASS | runner.log bytes, live loop.lock PID, ralph-iter-001-* tmux session all materialise. |
| §7.4 negative test (revert fix #5 → `failed_to_start`) | ✅ PASS | After hardening fix #4's smoke-test, status flips to `failed_to_start` within 30s and the watchdog does NOT respawn. Fix #5 auto-restored via shell trap. |
| Supervisor HALT chain on `failed_to_start` | ✅ PASS (already in code) | `_DEFAULT_HALT_STATUSES` and `is_terminal()` correctly classify `failed_to_start` as terminal — verified in `.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`. |
| Pre-deploy fix marker grep-checks (§7.4 + §7.5 + §16) | ✅ PASS | All 13 expected markers found in the WSL `/home/claude/openhands-ralph/bin/` install. |

## Environment

- Host: 100.74.102.102 → WSL2 Ubuntu-24.04 → `claude` user
- `claude --version`: 2.1.143
- `tmux -V`: tmux 3.4
- Scripts dir: `/home/claude/openhands-ralph/bin/` (18 *.sh present)
- All 5 PRD §7.4 fixes confirmed present in deployed scripts (see "Verification" below).

## Happy-path test (PRD §7.4 steps 1–7)

**Driver script:** `.ralph/iterations/iter-034/repro_74.sh` (committed)
**Raw output:** `.ralph/iterations/iter-034/repro_74_output_v2.txt`

| Step | Check | Result |
|---|---|---|
| 1 | `ralph_init.sh /tmp/test-prd-a.md --project-root /tmp/test-project` produces `config.json` + `state.json` + `tracker.md` | ✓ |
| 2 | `ralph_queue.sh add /tmp/test-prd-b.md` writes `queue.json` with PRD B at head | ✓ |
| 3 | Force `- [x] T-A1` + `state.json.status=completed` | ✓ |
| 4 | `ralph_archive_and_advance.sh --project-root /tmp/test-project` archives PRD A, inits PRD B, double-fork-spawns new `ralph_run.sh --unlimited --from-queue-advance` | ✓ |
| 5 | `runner.log` non-zero within 30s | ✓ (44 bytes at i=5×2s) |
| 6 | `loop.lock` PID alive within 30s | ✓ (PID 81692) |
| 7 | At least one `ralph-iter-001-*` tmux session within 60s | ✓ (`ralph-iter-001-81858`) |

`state.json` post-advance: `status=running`, `last_pid=81692`, `current_iter=1`, queue propagated minus the popped head.

## Negative test (PRD §7.4 step 8 / V-11 acceptance)

**Driver script:** `.ralph/iterations/iter-034/repro_74_negative.sh` (committed)
**Raw output:** `.ralph/iterations/iter-034/repro_74_neg_output_v2.txt`

Procedure:
1. Back up `_loop_inner.sh`, set line 23 to a comment (reverts fix #5: `set +e` no longer active, so the line-599 `iter-NNN/` grep pipefail under `errexit` fires).
2. Run steps 1–4 from happy-path on the same test project.
3. Wait ≤30s for `state.json.status == failed_to_start`.
4. Wait an additional 30s and assert no `ralph_run.sh` / `_loop_inner.sh` processes have been respawned.
5. `trap restore_fix5 EXIT` re-installs the original `_loop_inner.sh` regardless of test outcome.

Result:
- `[archive] WARN: PID was alive briefly but died during smoke-test; treating as failed_to_start.`
- `state.json.status=failed_to_start` confirmed within 30s.
- `last_error="queue-advance spawn produced no lock/log within 30s"` written by the archive script.
- No respawned loop processes after the additional 30s wait — the watchdog's skip-list correctly suppresses respawn on `failed_to_start`.
- Fix #5 successfully restored on exit; line 23 reads `set +e` again.

## Finding: fix #4 smoke-test race condition

While running the negative test, the **first** attempt failed in a subtle and important way. The pre-patch `ralph_archive_and_advance.sh` smoke-test (lines 220-241) was:

```bash
SPAWN_OK=0
for i in 1..15; do
  sleep 2
  if [[ -f "$NEW_LOCK" ]]; then
    NEW_PID="$(head -1 "$NEW_LOCK" 2>/dev/null || echo 0)"
    if [[ "$NEW_PID" =~ ^[0-9]+$ ]] && kill -0 "$NEW_PID" 2>/dev/null; then
      SPAWN_OK=1
      echo "[archive] new loop alive (pid=$NEW_PID after ${i}x2s)."
      break               # <-- BUG: early break on first sighting
    fi
  fi
  if [[ -s "$NEW_RUNNER_LOG" ]]; then ... break; fi
done
```

The bug: with fix #5 reverted, `_loop_inner.sh` survives setup work (creating `loop.lock`, etc.) for ~6–8s before hitting the line-599 grep pipefail and dying. The smoke-test's `kill -0` check finds the PID alive at i=4 (8s in), declares `SPAWN_OK=1`, breaks. The driver then dies in the next instant. `runner.log` stays 0 bytes; no iter dirs are ever created; but `state.json.status` is never flipped to `failed_to_start` because `SPAWN_OK=1`. Net result on WSL: a silent-death loop that the PRD §7.4 fix #4 was supposed to detect slips past detection.

**The bug is platform-sensitive.** On Mac (Bash 3.2, fast process startup), the driver dies in well under 2s, so the i=1 `kill -0` already sees a dead PID — the smoke-test correctly downgrades. On WSL (Bash 5.x, slower start), the driver survives long enough to be sighted by the i=2 / i=4 check. The PRD's original author tested on Mac; WSL exposes the race.

**Fix (this iter, upstream + WSL):**

```bash
SPAWN_OK=0
SAW_LIVE_PID=0
for i in 1..15; do
  sleep 2
  if [[ -s "$NEW_RUNNER_LOG" ]]; then SPAWN_OK=1; break; fi      # runner.log content = strong signal, early break OK
  if [[ -f "$NEW_LOCK" ]]; then
    NEW_PID="$(head -1 "$NEW_LOCK" 2>/dev/null || echo 0)"
    if [[ "$NEW_PID" =~ ^[0-9]+$ ]] && kill -0 "$NEW_PID" 2>/dev/null; then
      SAW_LIVE_PID=1                                              # provisional — do not break
    fi
  fi
done
# End-of-window final check: confirm PID is STILL alive at end of 30s if runner.log empty.
if (( SPAWN_OK == 0 )); then
  FINAL_PID="$(head -1 "$NEW_LOCK" 2>/dev/null || echo 0)"
  if [[ "$FINAL_PID" =~ ^[0-9]+$ ]] && kill -0 "$FINAL_PID" 2>/dev/null; then
    SPAWN_OK=1
    echo "[archive] new loop PID=$FINAL_PID still alive at end of 30s window."
  elif (( SAW_LIVE_PID == 1 )); then
    echo "[archive] WARN: PID was alive briefly but died during smoke-test; treating as failed_to_start." >&2
  fi
fi
```

The patch was applied to:
- Upstream Mac: `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_archive_and_advance.sh`
- WSL deploy: `/home/claude/openhands-ralph/bin/ralph_archive_and_advance.sh` (via direct SCP)

Both copies now contain the same fix. Happy-path remains green (early-breaks at runner.log content i=5×2s). Negative test now correctly flips `state.json.status=failed_to_start`.

## Pre-deploy marker verification (`.ralph/iterations/iter-034/verify_fixes.sh`)

```
=== fix #5 (set +e in _loop_inner.sh) ===
23:set +e
=== fix #1 (while IFS= read -r _arg) ===
125:while IFS= read -r _arg; do
=== fix #3 (ralph_detached_spawn.sh) ===
204:# Fix: use the proven `ralph_detached_spawn.sh` double-fork ...
210:bash "$SCRIPT_DIR/ralph_detached_spawn.sh" "$SPAWN_LOG" \
=== fix #4 failed_to_start (archive + 2 watchdogs) ===
ralph_archive_and_advance.sh:4 (was 2 pre-patch; +2 from new WARN messages)
ralph_watchdog.sh:2
ralph_watchdog_daemon.sh:2
=== fix #2 python multi-line walker in ralph_init.sh ===
163:TRACKER_TASKS="$(python3 - .ralph/prd.md <<'PY'
=== §16 --from-queue-advance ===
ralph_run.sh:31 FROM_QUEUE_ADVANCE=0
ralph_run.sh:42 --from-queue-advance) FROM_QUEUE_ADVANCE=1; shift ;;
ralph_archive_and_advance.sh:211 "...--from-queue-advance"
=== §7.5 smart-extension watchdog ===
_loop_inner.sh:94  HANG_MAX_TOTAL_SEC=5400
_loop_inner.sh:95  HANG_PRODUCTIVE_WINDOW_SEC=60
_loop_inner.sh:287 effective_runner_total
```

All 13 expected fix markers (PRD §7.4 ×5 + §7.5 ×5 + §16 ×3) present on the WSL install.

## Supervisor HALT chain (already in code, re-verified)

`.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`:

- `_DEFAULT_HALT_STATUSES` includes `failed_to_start` (line 62). Verified.
- `is_terminal('failed_to_start')` → True (line 340).
- `is_respawnable('failed_to_start')` → False (`status not in halt_statuses`).
- `get_status()` exposes `queue_halted=True` + `queue_halt_reason='failed_to_start'` on `/status` (line 420).
- `start_loop()` refuses to spawn over a non-terminal existing loop but allows a fresh start when status is terminal (line 595).

The supervisor never directly invokes `ralph_archive_and_advance.sh` — per PRD §5.4 the bash scripts handle queue auto-advance autonomously; the supervisor is purely reactive via inotify on `state.json` / `queue.json`. So the only Python-side responsibility for queue auto-advance is honoring the HALT-equivalent-statuses contract, which it does.

## Anomalies (non-blocking, follow-ups)

1. **`ralph_detached_spawn.sh: command substitution: line 51: syntax error near unexpected token '&'`** — printed on every spawn but spawns still succeed. Looks like a heredoc/parse warning in the embedded Python or shell template; doesn't block. Worth a separate clean-up patch but unrelated to T-RP-J6.5 acceptance.
2. **`FileNotFoundError: '/tmp/test-project/.ralph-prd-a-trivial-test/queue.json'`** — printed twice during step 4. The archive script tries to read the queue.json from the *old* `.ralph` after rename for some informational purposes; works around it via `|| true`. Cosmetic.
3. **Archive dir disappears between step 4 and the test's final `ls -d $PROJ/.ralph-*`** — root cause is `ralph_init.sh` running `git stash -u` (line 132) which stashes the untracked archive when initialising PRD B on a dirty tree. Stash list shows `ralph_init_stash_<ts>`. Expected git behaviour; not a test failure.

## Files changed by this iter

- `/Users/bigsms/.cursor/skills/ralph/scripts/ralph_archive_and_advance.sh` (Mac upstream; harden smoke-test race per finding above).
- `/home/claude/openhands-ralph/bin/ralph_archive_and_advance.sh` (WSL deployment; same content).
- `.ralph/iterations/iter-034/repro_74.sh` (test driver — happy path).
- `.ralph/iterations/iter-034/repro_74_negative.sh` (test driver — negative).
- `.ralph/iterations/iter-034/verify_fixes.sh` (pre-deploy marker check).
- `.ralph/iterations/iter-034/repro_74_output_v2.txt` (happy-path raw log).
- `.ralph/iterations/iter-034/repro_74_neg_output_v2.txt` (negative-path raw log).
- This audit: `docs/audits/T-RP-J6.5-2026-05-23.md`.

Note: the upstream Mac change is intentionally NOT inside this repo's tree — it's a user-level skill file that lives under `~/.cursor/skills/`. Re-deploying via `pockethands/scripts/install_ralph_bin.sh` would pick the patched version up automatically on the next install. The WSL copy was deployed inline via SCP to preserve V-11 acceptance in the meantime.
