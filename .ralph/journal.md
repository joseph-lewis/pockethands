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

### iter-002 @ 2026-06-01 16:58
- Task picked: Implement creds module: read/write `~/.gocode/credentials` (chmod 600) + `config.json`, server-URL precedence (`--server` > `GOCODE_SERVER` > creds > default). Unit tests vs temp HOME.
- Result: success
- Tests: pass (package `npm test` 19/19 on node:test; loop test gate no-op exit 0)
- Lint: pass (`tsc --noEmit` strict clean; loop lint gate no-op exit 0)
- Sentinel: pass (runId a0grvil5xrxasbf62am28nmw, verdict pass_with_warnings, 0 Critical). 2 medium correctness findings (resolveServerUrl read creds before precedence — corrupt creds could block higher-precedence flag/env) — FIXED in-iter (try/catch → treat as null) + regression test added. 2 low warnings deferred as out-of-scope: chmod-check-on-read, expose winning-source for diagnostics.
- Files changed: tools/gocode-notify/src/creds.ts, tools/gocode-notify/test/creds.test.ts
- Commit: (see below)
- Notes: Zero runtime deps (node:fs/os/path only). Pure resolveServer() split from disk-reading resolveServerUrl() for testability; all path fns take optional {home} override → tests use mkdtemp temp HOME. Strict read validation (throws on invalid JSON/non-object/missing fields). No secrets committed.
