# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-001 @ 2026-06-02 14:05
- Task picked: T1 — Idle-age helper (pure logic + unit tests). Add `sandbox_idle_age_seconds(...)` + §4.2 precedence resolver in overlay.
- Result: success
- Tests: pass (9/9 pytest on Mac; py_compile clean)
- Lint: skipped (no lint cmd configured)
- Sentinel: unreachable (reviewer provider 401 token_invalidated, 8/8 analyzers failed — infra outage; skip_if_unreachable=true → gate passed per step 15)
- Files changed: .pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py, .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper.py
- Commit: (see next)
- Notes: NEW import-safe module (stdlib-only) so tests run on the Mac; deliberately separate from already-deployed docker-status `idle_sandbox_reaper.py` (PRD §8 makes that redundant later, untouched now). should_reap/loop/config deferred to T2-T4.

### iter-001 (concurrent observer) @ 2026-06-02 14:06
- Task picked: T1 — Idle-age helper (pure logic + unit tests).
- Result: question_raised (severity: user_blocking)
- Tests: pass (my own ttl_sandbox_reaper: 10/10 pytest on Mac, py_compile clean) — then REVERTED
- Lint: pass (no lint cmd configured)
- Sentinel: not run (halting before gate)
- Files changed: none committed (removed my ttl_sandbox_reaper.py + test; did NOT touch the concurrent agent's sandbox_reaper.py)
- Commit: none
- Notes: RUNAWAY MULTI-SPAWN. 3 live tmux iters (ralph-iter-001-73593=me, iter-002-11226, iter-003-4145) on the SAME branch/tree/shared git index for OpenHandApp; loop.lock was DELETED at session start. A 2nd agent independently built the identical T1 (sandbox_reaper.py) and wrote a "success" journal entry above mine. Shared index = commit race / branch corruption. Halted via Q-20260602T040624Z-iter1-concurrent-multi-spawn.md for a human to kill redundant loops + reconcile to ONE T1 module before resuming. See guardrail lesson.

### iter-002 @ 2026-06-02 14:10
- Task picked: T2 — Reaper decision function (pure logic + unit tests). Add `should_reap(sandbox, idle_age, *, ttl, execution_status)` encoding §4.2/§4.3.
- Result: success
- Tests: pass (21/21 pytest scoped to tests/sandbox/test_sandbox_reaper.py — 9 T1 + 12 new T2; py_compile clean)
- Lint: skipped (no lint cmd configured)
- Sentinel: unreachable (reviewer provider 401 token_invalidated, 9/9 analyzers failed — infra outage; skip_if_unreachable=true → gate passed per step 15; runId llahosftlpdn03q4zqjaw2dp)
- Files changed: .pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py, .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper.py
- Commit: (see next)
- Notes: Added `should_reap` + private `_is_actively_executing` normaliser to the canonical T1 module (sandbox_reaper.py). Fail-safe: keeps when ttl<=0, idle_age None, or status=='running' (any of enum/.value/dotted-repr/bare-string forms); reaps only idle_age>=ttl & non-executing. Found + stash-cleared a stray uncommitted duplicate (ttl_sandbox_reaper.py) left by iter-001's concurrent observer — environment had already removed it; built on the committed sandbox_reaper.py, not the dup.

### iter-003 @ 2026-06-02 14:11
- Task picked: T3 — Reaper loop task (logic + unit test with a fake service/clock). Periodic task: enumerate via page-iterator, apply should_reap, delete_sandbox winners, emit reaper_tick log; inject service/clock/sleep.
- Result: success
- Tests: pass (31/31 pytest scoped to tests/sandbox/test_sandbox_reaper.py — 9 T1 + 12 T2 + 10 new T3; py_compile clean)
- Lint: skipped (no lint cmd configured; configured echo gate exit 0)
- Sentinel: skipped — infra outage (reviewer provider cx/gpt-5.5-review 401 token_invalidated, 8/8 analyzers failed; runId f2sjobc0bipdcqb9ac1szepr). skip_if_unreachable=true → gate passed per step 15.
- Files changed: .pockethands-patches/v0/openhands/app_server/sandbox/sandbox_reaper.py, .pockethands-patches/v0/tests/sandbox/test_sandbox_reaper.py
- Commit: (see next)
- Notes: Added reaper_tick + reaper_loop + SandboxActivity + ReaperTickSummary to canonical sandbox_reaper.py. _iter_sandboxes follows next_page_id with anti-infinite-loop guard. No-raise per sandbox (probe/delete raise → errors, tick continues); delete_sandbox False (already-gone §4.6) is benign, not an error; loop survives a raising tick and re-raises CancelledError clean. All externals (service/clock/sleep/probe) injected; tests use asyncio.run() (no pytest-asyncio). Real events-store probe wiring deferred to T4. Verified single live OpenHandApp iter (tmux ralph-iter-003 only; iter-004 is a different project) — no shared-index race; scoped commit to my files only, did NOT touch driver loop.lock/state.json.
