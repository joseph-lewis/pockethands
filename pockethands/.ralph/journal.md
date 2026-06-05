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
