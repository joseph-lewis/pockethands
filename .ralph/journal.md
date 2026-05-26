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

### iter-001 @ 2026-05-26 22:20
- Task picked: FIRST_TASK (bootstrap: populate tracker from PRD)
- Result: success
- Tests: skipped (no test cmd configured — exit 0)
- Lint: skipped (no lint cmd configured — exit 0)
- Sentinel: pass (quick mode, runId jajr02byhhnrl69b73jimouw, 0 findings)
- Files changed: .ralph/tracker.md
- Notes: Working tree arrived with tracker already populated (uncommitted) but it had DELETED the FIRST_TASK placeholder — violates "only [ ]->[x] flips" rule. Did NOT stash (the dirty tracker IS this task's deliverable, and .ralph/loop.lock is the driver's live heartbeat — stashing either would be destructive). Instead restored FIRST_TASK as a flipped [x] line above the 12 transcribed PRD §3 tasks (T-OH-S1..S9, T-OH-F1..F3, PRD order). loop.lock left unstaged for the driver. Next iter picks T-OH-S1 (recon).
