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

### iter-027 @ 2026-06-04 16:39
- Task picked: T13a — Persist last-used model as the new-chat default.
- Result: success
- Tests: pass (scoped: test/features/conversations/last_used_model_store_test.dart, 13 cases)
- Lint: pass (scoped: changed/new files clean; full-repo analyze has pre-existing errors in build/ + missing autopilot_appbar_action.dart from init stash — not mine, project rule #4)
- Sentinel: unreachable (run1 ANALYZER_NO_REPO_ACCESS path-mismatch, run2 CORE_UNREACHABLE timeout — both infra; skip_if_unreachable=true → passed per prompt §15)
- Files changed: last_used_model_store.dart (new), model_badge.dart, new_chat/new_chat_screen.dart, new_chat/sandbox_warmup_controller.dart, chat_screen.dart, test/features/conversations/last_used_model_store_test.dart (new)
- Commit: (this iter)
- Notes: pure resolveDefaultProfile() + LastUsedModelStore (key chat.last_used_model_profile); badge seeds+persists last-used; new-chat threads it as llmModel into warmup (force-start on Open preserves no-regression fallback to server default). Default decision (no question): made new chat actually start on last-used via llm_model so badge display == server-bound model; stale persisted → null → server default.
