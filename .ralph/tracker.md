# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [ ] From a phone running Pockethands, typing `/ralph build the auth refactor` + attaching `auth-refactor-prd.md` starts a loop on the server within 5 seconds.
- [ ] Closing the phone app, locking the phone, walking away for 30 min, then re-opening the app shows the loop has progressed (≥3 iters done).
- [ ] **Typing `/ralph-stream` (or "show me what ralph is doing") opens an SSE stream within 2 seconds. The chat then renders a continuous, ever-growing log of the current iter's tmux pane (new lines every ~3s). When the iter ends, the stream emits the exit marker, finds the next iter, prints a fresh header with `M/N tasks complete` + first-unchecked task, and keeps going. The render is read-only and does NOT disturb the running iter.**
- [ ] **Closing the Ralph stream screen (or backgrounding the app) closes the SSE connection within ~1s, and the server-side `ralph_stream.sh` subprocess is reaped (verify with `ps aux | grep ralph_stream`).**
- [ ] **Typing `/ralph-progress` (or "morning report" or "how did ralph go") renders the full rich report — tracker, recent activity, questions + oracle answers, failed iters with lessons, sentinel verdicts, commit log, attention items.**
- [ ] **All four Cursor-side ralph skills (`ralph`, `ralph-progress`, `ralph-stream`, `ralph-queue`) work identically on phone (Pockethands) and on Mac (Cursor) — same triggers, same outputs, same per-project isolation, same HALT-on-non-clean-finish policy.**
- [ ] **Queue auto-advance works end-to-end:** start PRD A, queue PRD B, let A finish cleanly → `.ralph-<slug-of-A>/` exists with full archive, new `.ralph/` is on PRD B with the queue propagated, the new `ralph_run.sh` subprocess is alive, and the supervisor's `loops` map reflects the new PID.
- [ ] **Queue HALT works correctly:** if the active loop ends with `paused_max_failures` / `awaiting_human` / `killed` / `stopped`, the queue is NOT advanced; the supervisor reports `queue_halted: true` with the halt reason; a phone push notification fires within 60s.
- [ ] **Queue cumulative-build verified:** queue 2 PRDs where PRD B references files PRD A creates. After A completes and B auto-starts, verify B's first iter can see A's files (i.e. B branched off `dev` which now contains A's commits).
- [ ] **Queue per-project isolation:** with 2 concurrent loops running on different projects, each with a queue, queue ops via slash command in project A's conversation NEVER touch project B's queue (verified by `queue.json` mtimes + content).
- [ ] **Silent-death regression test (§7.4 step 8) passes:** the negative test that reverts `_loop_inner.sh` fix #5 produces `state.json.status=failed_to_start` within 30s and the supervisor / watchdog correctly HALT (do not respawn). Restoring fix #5 returns the system to working order. This locks in the load-bearing root-cause fix forever.
- [ ] **All 5 fixes from §7.4 are present in the installed `/home/claude/openhands-ralph/bin/` scripts** (verified by the install script's grep-check block — `_loop_inner.sh` has `set +e`, `ralph_archive_and_advance.sh` has the portable read loop + smoke-test + `failed_to_start` writer + `ralph_detached_spawn.sh` invocation, `ralph_init.sh` has the Python multi-line checkbox walker, both watchdog scripts include `failed_to_start` in their skip-list).
- [ ] **Smart-extension hang watchdog from §7.5 is present** (verified by the §7.5 install-script grep-checks — `_loop_inner.sh` has `HANG_MAX_TOTAL_SEC=5400`, `HANG_PRODUCTIVE_WINDOW_SEC=60`, `extensions_used` tracking, the `HANG_MAX_EXTENSIONS > 0` gate, and `effective_runner_total` auto-bump). `stream.sh --json-events` emits `extension` events for both granted and denied variants. `report.sh --json` emits enriched `hangs_detected[]` + the optional `extensions_granted_summary` field. The Flutter stream screen renders extension banners and does NOT show "stuck" UI for any iter < 90 min that's still productive.
- [ ] Typing `/ralph-stop` stops the loop cleanly within 1 iter completion (~3 min).
- [ ] When the loop completes, a push notification arrives on the phone within 60s (if push set up — otherwise visible in dashboard).
- [ ] When the loop pauses on a question, push-notify within 60s; tapping the notification opens the Ralph dashboard with the question + "Answer" button.
- [ ] The Ralph dashboard accurately reflects state.json: tracker checkboxes, iter count, runtime, last commit.
- [ ] All commits land on `ralph/<timestamp>-<suffix>` branch, never on `main`.
- [ ] After T-RP-J4 passes, all subsequent phase J/K tasks pass their own per-task acceptance criteria (Ralph itself enforces this when run on its own plan).
- [ ] Brother's GitHub handle can `/ralph` on a project where they have access; cannot see/stop user-A's loops on projects they DON'T have access to (multi-tenant isolation test).
- [ ] Sentinel reviews of all new code pass with no Critical findings.
- [ ] `pockethands/docs/RALPH_ON_POCKETHANDS.md` exists with screenshots + setup instructions.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
