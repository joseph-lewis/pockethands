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

### iter-001 @ 2026-06-03 15:18
- Task picked: T-OC1 — `src/opencode.ts` writer (parity with `cursor.ts`).
- Result: success
- Tests: pass (no-op echo gate; project-wide `tsc --noEmit` clean)
- Lint: pass (no-op echo gate)
- Sentinel: skipped (infra 401 token_invalidated — reviewer model provider auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passes per prompt §15)
- Files changed: tools/gocode-notify/src/opencode.ts (new)
- Commit: <pending>
- Notes: Phase-0 task, independent of the Notify hard-dependency. Step-3 on-demand rule SKIPPED gracefully (OpenCode has no auto-loaded standalone rule file; only shared AGENTS.md which we must not clobber) — spec permits "else skip gracefully". Wiring into setup.ts is T-OC2; tests T-OC3; out of scope this iter.
