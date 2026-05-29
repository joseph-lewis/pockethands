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

### iter-001 @ 2026-05-30 02:25
- Task picked: FIRST_TASK — decompose the PRD into real, independently-verifiable tasks
- Result: success
- Tests: skipped (no test cmd configured — config.json no-op, exit 0)
- Lint: skipped (no lint cmd configured — config.json no-op, exit 0)
- Sentinel: pass (runId wnv861axjxuxkmqh9slduwad, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md
- Notes: Bootstrap iter. Tracker had only the placeholder FIRST_TASK. Decomposed PRD (MCP Add Redesign) into 22 tasks T1–T22 across the 5 build-order phases (§10.1), each mapped to a §10.2 test. Flipped FIRST_TASK to [x]; added new [ ] boxes (sanctioned by FIRST_TASK itself). questions/answered/ holds only stale entries from a prior unrelated PRD run — none consulted. Driver files (loop.lock, queue.json) left uncommitted on purpose.
