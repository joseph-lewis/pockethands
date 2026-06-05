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

### iter-027 @ 2026-06-05 18:10
- Task picked: "Claude-running-inside-Cursor produces ONE notification (source = Cursor); two genuinely different chats finishing together still produce two." (PRD §2 / T-N1)
- Result: success
- Tests: pass (8 new dispatcher dedup tests; full push suite 432 passed, 10 pre-existing failures verified identical on baseline via stash — unrelated to dedup)
- Lint: flutter analyze = 10 PRE-EXISTING info-level Dart issues only (change is Python-only, zero new findings; exit 1 is inherited info-debt)
- Sentinel: skipped (infra) — reviewer model 429 usage-limit on 9/9 modules; transient, skip_if_unreachable=true → gate passed (verdict pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/push/dispatcher.py, .pockethands-patches/v0/tests/push/test_dispatcher_cross_source_dedup.py
- Commit: (see ralph(iter-027))
- Notes: server-authoritative dedup keyed (user_id, repo_key=data_extra["project"], kind), 8s window env-tunable GOCODE_NOTIFY_DEDUP_WINDOW_S, TTL-evicted, drop-the-duplicate (first arrival wins; verify matrix orders cursor first). Scoped to /notify/send path so single-source chat/conflict/ralph pushes untouched. Added FOLLOW-UP for T-N2 client fast-path.

### iter-028 @ 2026-06-05 18:10
- Task picked: "Single-source notifications (Cursor / Claude / OpenCode alone) unchanged; subagents still never notify." (DoD item 2 / PRD §2 / guardrail §5)
- Result: success
- Tests: pass (9 new single-source regression tests; full push suite 441 passed, 10 PRE-EXISTING failures identical to iter-027 baseline — notify_routes_isolation/payload_contract/hooks_state_transitions/routes_isolation/token_cleanup, unrelated to this change)
- Lint: flutter analyze = 10 PRE-EXISTING info-level Dart issues only (change is Python-only, zero new findings)
- Sentinel: skipped (infra) — ANALYZER_NO_REPO_ACCESS: Core container can't read .pockethands-patches (parent of registered repoPath, not bind-mounted); not a code finding → skip_if_unreachable=true → gate passed
- Files changed: .pockethands-patches/v0/tests/push/test_dispatcher_single_source_unchanged.py
- Commit: (see ralph(iter-028))
- Notes: Server-side regression proof that the iter-027 dedup coalescer is a no-op for lone IDEs — each source (cursor/claude_code/opencode) delivers one push with its source preserved; independent users/repos all deliver; same-source re-fire after the 8s window delivers again; error/awaiting_input/finished each deliver. Subagent-guard half already covered client-side in tools/gocode-notify/test/claude.test.ts (no SubagentStop on fresh install + stale-ping scrub) — referenced in the new test's docstring, no change needed.
