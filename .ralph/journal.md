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

### iter-001 @ 2026-05-28 12:50
- Task picked: T-DV-P0 — Mac pre-flight + write `.ralph/DEPLOY-READY-v22.txt` marker
- Result: success
- Tests: pass (configured gate trivial; flutter analyze 0 errors / 4 pre-existing warnings, 3.1s)
- Lint: pass (configured gate trivial)
- Sentinel: pass (runId yncbst159zownuf8iev7afes, verdict=pass, 0 findings)
- Files changed: .ralph/DEPLOY-READY-v22.txt, .ralph/tracker.md
- Commit: (this iter)
- Notes: Tracker was re-scaffolded mid-session (commit 24f77d4) from manual-checklist lines to real T-DV-P* phase tasks — re-read fresh before acting. Overlay count=78 (>=70 OK). Adapted self-referential `state.json==completed` check to "build batch merged (1e1ad8e)"; deferred full `flutter test` per long-running hazard rule (no Dart code changed since green-at-merge).

### iter-002 @ 2026-05-28 12:53
- Task picked: T-DV-P1A — Snapshot WSL `patches/v0/` + `patches-part2/v0/` before mutation
- Result: success
- Tests: pass (configured gate trivial — echo no-op)
- Lint: pass (configured gate trivial — echo no-op)
- Sentinel: pass (runId ysdpe78nqt0183iqtl8s396b, verdict=pass, 0 critical)
- Files changed: .ralph/tracker.md, .ralph/journal.md (deliverable is remote — no local code diff)
- Commit: (this iter)
- Notes: SSH+WSL reachable (claude@WS2022, ConnectTimeout=12). `cp -a` snapshot on WSL: patches→patches.bak-pre-v22-20260528T125348Z (59 files, matches orig 59), patches-part2→patches-part2.bak-pre-v22-20260528T125348Z (29 files, matches orig 29). No prior v22 backups existed. Used heredoc-piped-script pattern (PRD §0.3) after nested-quote attempt failed with "unexpected EOF". TS generated inside the remote script for atomicity.
