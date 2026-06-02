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

### iter-001 @ 2026-06-02 18:55
- Task picked: Home screen has a `NavigationBar` with Home / Projects / Ralph / Settings tabs. Projects IconButton is gone from the app bar.
- Result: success
- Tests: pass (flutter test test/home_screen_test.dart — 14/14)
- Lint: pass (flutter analyze on touched files — no issues)
- Sentinel: unreachable (reviewer provider 401 token_invalidated, 10/10 modules failed — infra outage; skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/home/home_screen.dart, pockethands/test/home_screen_test.dart
- Commit: (see below)
- Notes: NavigationBar with 4 tabs; Home=persistent body, Projects/Ralph/Settings=pushed routes (selectedIndex stays 0). Ralph tab → ActiveRunsScreen (no per-project context on home yet; richer picker is a later PRD step). Left .ralph/ driver runtime state (loop.lock/queue.json/state.json) untouched; scoped commit to task files only.
