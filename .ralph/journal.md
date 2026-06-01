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

### iter-001 @ 2026-06-01 16:50
- Task picked: Scaffold `tools/gocode-notify/` TS package (name `@gocode/notify`, bin `gocode-notify`, zero heavy deps, test runner configured).
- Result: success
- Tests: pass (loop gate no-op exit 0; package `npm test` 5/5 pass on node v24)
- Lint: pass (loop gate no-op exit 0; `npm run typecheck` clean)
- Sentinel: pass (runId ex45efzsswenh3p3ogfoxgzk, verdict pass_with_warnings, 0 Critical; 1 low finding re: bin entrypoint guard — FIXED in-iter via realpathSync+fileURLToPath isMainModule()).
- Files changed: tools/gocode-notify/{package.json,package-lock.json,tsconfig.json,src/cli.ts,src/version.ts,test/smoke.test.ts,README.md,.gitignore}
- Commit: (see below)
- Notes: Zero runtime deps; devDeps typescript+@types/node only; node:test runner. Stale answered/ Qs are from a prior PRD (May), ignored. Left driver runtime files (.ralph/loop.lock,queue.json) untouched rather than stashing the live lock.
