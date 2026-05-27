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

### iter-001 @ 2026-05-28 03:05
- Task picked: FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop.
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId m6kxjtpvgz9b7bmpl84z2t37, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Commit: <this commit>
- Notes: Bootstrap iter. Transcribed PRD §2 tasks T-FR-1..T-FR-5 verbatim into tracker as new unchecked boxes; flipped FIRST_TASK [ ]→[x] (only allowed mutation). Verified PRD-referenced paths exist (pockethands/lib/core/auth/auth_controller.dart, features/home/home_screen.dart). Did NOT stash dirty .ralph/loop.lock+queue.json (live driver control files, not iter edits); scoped commit to tracker.md+journal.md only.
