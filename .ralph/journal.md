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

### iter-001 @ 2026-06-02 16:54
- Task picked: Cold-launch chat that was in Ralph mode → orange chrome visible on the FIRST frame, no flicker.
- Result: success
- Tests: pass (108 scoped: composer_mode +4 new, ralph_mode_prewarm new x2, ralph_live_retheme, chat_screen, project_detail)
- Lint: pass (flutter analyze clean on changed files)
- Sentinel: skipped (infra: reviewer provider 401 token_invalidated, 10/10 modules failed — not a code finding; skip_if_unreachable=true → gate PASSED)
- Files changed: pockethands/lib/features/conversations/composer_mode.dart, pockethands/lib/main.dart, pockethands/test/features/conversations/composer_mode_test.dart, pockethands/test/features/conversations/ralph_mode_prewarm_test.dart
- Commit: (see next)
- Notes: warm-sandbox §12 orange theming already landed (f2e0a5a) → only F-A1 boot pre-warm needed. Added frame-0 pre-warm cache + loadAll() + startup warm in main.dart; controller seeds frame-0 from cache (read-and-clear, setMode doesn't write → no test leakage).
