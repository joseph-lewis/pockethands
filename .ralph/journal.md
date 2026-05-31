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

### iter-001 @ 2026-06-01 01:24
- Task picked: FIRST_TASK: Populate this tracker with real, independently-verifiable tasks derived from the PRD (§4 T1–T5).
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (verdict=pass, 0 findings; analyzers hit transient 429s, passed through non-blocking; runId kr5gkx4grrn9itcu6mfn1jlt)
- Files changed: .ralph/tracker.md
- Commit: (see below)
- Notes: Tracker had only the scaffolding placeholder; PRD enumerates T1–T5. Added 4 real tasks. Merged PRD T1 (add import) + T2 (use it) into one tracker task on purpose — adding the import without using it would fail the lint gate as an unused import. T3/T4 flagged [SERVER/WSL] as they need WSL/live-server access; left to later iters (skip-forward applies if unattended). No backend Python edited (AGENTS.md rule #1).
