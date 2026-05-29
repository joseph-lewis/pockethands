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

### iter-001 @ 2026-05-30 02:25
- Task picked: FIRST_TASK — decompose the PRD into real, independently-verifiable tasks
- Result: success
- Tests: skipped (no test cmd configured — config.json no-op, exit 0)
- Lint: skipped (no lint cmd configured — config.json no-op, exit 0)
- Sentinel: pass (runId wnv861axjxuxkmqh9slduwad, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md
- Notes: Bootstrap iter. Tracker had only the placeholder FIRST_TASK. Decomposed PRD (MCP Add Redesign) into 22 tasks T1–T22 across the 5 build-order phases (§10.1), each mapped to a §10.2 test. Flipped FIRST_TASK to [x]; added new [ ] boxes (sanctioned by FIRST_TASK itself). questions/answered/ holds only stale entries from a prior unrelated PRD run — none consulted. Driver files (loop.lock, queue.json) left uncommitted on purpose.

### iter-002 @ 2026-05-30 02:30
- Task picked: T1 (§4.2) — implement shared pure `classifyMcpEntry(entry) -> {transport, portable, reason}` (Dart) + unit truth table
- Result: success
- Tests: pass (flutter test test/mcp_classify_test.dart --timeout=30s → 15/15; config no-op test cmd exit 0)
- Lint: pass (flutter analyze on both files → No issues; config no-op lint cmd exit 0)
- Sentinel: pass (runId y2g1yj8t8ju17pmtqw09q6zy, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp/mcp_classify.dart, pockethands/test/mcp_classify_test.dart
- Commit: (this iter)
- Notes: New stand-alone pure module (no Flutter/Riverpod deps) so T2/T4/T7 can reuse it. Remote url=portable; stdio non-portable on host-path//home//C:\\/C:/, localhost/127.0.0.1 in cmd/args/env, denylist launchers (node/python/dart/flutter/marionette_mcp, @playwright/mcp); portable only for allowlist runners (uvx/npx/bunx/pipx); conservative non-portable default. No existing code modified.

### iter-003 @ 2026-05-30 02:35
- Task picked: T2 (§4.1 Mode C) — Paste-JSON parser accepting Cursor/Claude `mcpServers` + OpenHands `*_servers` shapes, normalising for `classifyMcpEntry`
- Result: success
- Tests: pass (flutter test test/mcp_paste_parser_test.dart test/mcp_classify_test.dart --timeout=30s → 28/28; config no-op test cmd exit 0)
- Lint: pass (flutter analyze on both new files → No issues; config no-op lint cmd exit 0)
- Sentinel: pass (runId icrzv6tf5mjokzdifrkbieo4, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/mcp/mcp_paste_parser.dart, pockethands/test/mcp_paste_parser_test.dart
- Commit: (this iter)
- Notes: New pure module (dart:convert only, no Flutter/Riverpod) exposing parseMcpPasteJson(String) + parseMcpConfigMap(Map) → McpPasteResult{entries,error,ok}. Each ParsedMcpEntry.entry is shaped for T1 classifyMcpEntry ({url,headers} | {command,args,env}). Total/never-throws: blank, malformed JSON (FormatException caught), non-Map top level, wrong mcpServers type, unrecognised object → failure+reason; bad nested items skipped. OpenHands api_key → Authorization Bearer header; nameless entries get host-derived or sse/shttp/stdio-N names. Shared path for §4.1 Mode C + §7.2 paste import. No existing code modified.
