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

### iter-002 @ 2026-05-19 12:42
- Task picked: T-A1 — Audit /.openhands/.keys origin
- Result: success
- Tests: pass
- Lint: pass
- Sentinel: pass (0 findings, confidence 1.0, runId lj2jkw1vcw04i7ipqk1afvp9)
- Files changed: .ralph/tracker.md, .ralph/journal.md (+ /Users/bigsms/notes/openhandapp/AUDIT_KEYS.md outside repo)
- Commit: pending
- Notes: Verdict SAFE — .keys is server-wide envelope-encryption master key (encryption_key.py:51 → jwt_service.py:335 → config.py:417 JwtServiceInjector w/ server-scoped persistence_dir=/.openhands). JWT_SECRET unset so file IS read; setting it would eliminate .keys from bind-mount (filed as hygiene rec, not blocking). T-B1 may be skipped.

### iter-003 @ 2026-05-19 12:48
- Task picked: T-A2 — Audit SQL services for user_id filtering
- Result: success
- Tests: pass (no-op `true` per config)
- Lint: pass (no-op `true` per config)
- Sentinel: pass (security mode, 0 findings, confidence 1.0, runId vyey4dkgoiu05v2br4h4ds3w)
- Files changed: .ralph/tracker.md, .ralph/journal.md (+ /Users/bigsms/notes/openhandapp/AUDIT_SQL_ISOLATION.md outside repo)
- Commit: pending
- Notes: Verdict PARTIAL — `app_conversation_start_task` (sql_app_conversation_start_task_service.py:58,99-102,167-170,199-202,224-227,238-244,263-266) and `v1_remote_sandbox` (remote_sandbox_service.py:90,214-218,222,297,372,391,423,646,679) SAFE (user_id col + WHERE). `conversation_metadata` (sql_app_conversation_info_service.py:65,514-518,601 — _secure_select only filters conversation_version=='V1'), `event_callback` + `event_callback_result` (sql_event_callback_service.py:45 literal "TODO: Add user level filtering" + 48,68 no user_id col), `pending_messages` (pending_message_service.py:27-38 no user_id col, all queries by conversation_id only) all LEAK. Wrapper `LiveStatusAppConversationService` (live_status_app_conversation_service.py:179,217,226,1897) passes through to leaky SQL layer without adding user filter. No `with_loader_criteria` / `event.listen()` / Injector-level user_context wrapper anywhere in app_server. Filesystem-backed events SAFE (path-scoped via event_service_base.py:47-65 + filesystem_event_service.py:63). T-B-GATE next must raise question — T-B2 patch surface is well-defined (4 files, ~5 columns to add, alembic migration needed). T-D1 hard-blocked until T-B2 or explicit user override.

