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

### iter-001 @ 2026-05-28 04:45
- Task picked: FIRST_TASK — populate tracker with real, independently-verifiable tasks from the PRD
- Result: success
- Tests: pass (no-op gate, exit 0)
- Lint: pass (no-op gate, exit 0)
- Sentinel: pass (runId z7woag85nlcue278ltx1wwsw, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md
- Commit: (this iter)
- Notes: Bootstrap. Transcribed PRD §2 LLM-Profiles tasks T-LP-1..T-LP-14 across Phases A-H. §2 fully specs T-LP-1..7+14; E/F/G (T-LP-8..13) decomposed from PRD body (AC-3/6/7/8/9, §0.1, §3.2-3.5, §4.4, §6) — matches "~14 commits" footer. answered/ Qs are stale (prior webhook PRD), none applied. Driver files loop.lock/queue.json left untouched (not stashed — active driver state). Next iter picks T-LP-1.

### iter-002 @ 2026-05-28 04:55
- Task picked: T-LP-1 — delete dead `kDefaultProfileBaseUrl` constant + stale comments
- Result: success
- Tests: pass (flutter test test/llm_profiles_screen_test.dart → 27/27; gate stub exit 0)
- Lint: pass (flutter analyze on touched files → No issues found; gate stub exit 0)
- Sentinel: pass (runId rnj1a04samvi3feoi6eat0ed, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart, pockethands/test/llm_profiles_screen_test.dart
- Commit: (this iter)
- Notes: PRD's "verified dead via grep" was optimistic — grep found 2 live refs. Reworded the line-571 comment to drop the symbol name; inlined the literal 'https://ai2.jeltechsolutions.com/v1' in the widget-test assertion so it keeps its intent (old default URL not rendered) without the deleted symbol. No behavior change. NAV_OVERHAUL assumed landed per tracker note.
