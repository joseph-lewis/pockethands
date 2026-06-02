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
