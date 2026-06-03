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

### iter-001 @ 2026-06-03 10:57
- Task picked: FIRST_TASK — populate tracker with real tasks from the PRD (the scaffold's placeholder meta-task)
- Result: success
- Tests: pass (no test cmd configured → exit 0)
- Lint: pass (no lint cmd configured → exit 0)
- Sentinel: skipped (infra — reviewer provider 401 token_invalidated, 8/8 modules unreachable; skip_if_unreachable=true)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: (this commit)
- Notes: Derived 23 tasks (T-S1..T-D3) verbatim from PRD §6 milestones S/C/A/P2/D. Kept FIRST_TASK line, flipped to [x]. T-D3 tagged user-blocking (human WSL smoke test).
