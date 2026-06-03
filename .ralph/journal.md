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

### iter-001 @ 2026-06-03 11:30
- Task picked: Create `pockethands/lib/features/conversations/autopilot_routing.dart` (AutopilotRoute, AutopilotRoutingThresholds, AutopilotHeuristicResult, classifyHeuristically, resolveRoute) — §3.1/§3.2.
- Result: success
- Tests: skipped (config test cmd is a no-op; dedicated unit test is the next tracker task)
- Lint: pass (flutter analyze on the new file: No issues found)
- Sentinel: unreachable (provider 401 token_invalidated; 10/10 modules failed → skip_if_unreachable=true → gate passed)
- Files changed: pockethands/lib/features/conversations/autopilot_routing.dart
- Commit: pending
- Notes: Pure-Dart, no Flutter/network imports. very-strong = >=2 distinct big-job signals (skipLlm+auto); single signal = suggest+LLM-confirm; fail-safe degrade in resolveRoute on unknown route.
