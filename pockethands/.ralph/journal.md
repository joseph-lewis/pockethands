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

### iter-027 @ 2026-06-06 12:15
- Task picked: `user_id` from the `gck_` key binding ONLY; `extra="forbid"` on the launch schema (no smuggled `user_id`).
- Result: success
- Tests: pass (15 new pytest in test_notify_launch_skeleton.py + 25 regression = 40/40 via .venv-ralph in 0.72s; flutter test N/A — no Dart touched, full-suite forbidden by hazard rule 6. 3 PRE-EXISTING unrelated failures in test_notify_routes_isolation.py — its local _RecordingDispatcher spy lacks the `data_extra` kwarg the existing /send route already passes; confirmed identical with my edit stashed, not mine.)
- Lint: pass (flutter analyze: No issues found in 2.7s; ruff check All checks passed + py_compile clean on both changed files; change is server Python in .pockethands-patches overlay)
- Sentinel: pass (verdict pass, 0 findings; 8/8 analyzer modules hit transient 429 usage-limit on cx/gpt-5.5-review — infra non-blocker, skip_if_unreachable=true → PASS per config §221; runId fzt5r0ab0lm5rlzy4b5zq3iy)
- Files changed: .pockethands-patches/v0/openhands/server/push/notify_routes.py, .pockethands-patches/v0/tests/push/test_notify_launch_skeleton.py
- Commit: <filled-by-commit>
- Notes: §7 security checklist #1 (== T1 core). Added LaunchRequest (extra="forbid" + str_strip_whitespace, model_validator exactly-one-of message/prd_markdown) + POST /api/v1/notify/launch on notify_router authed via the SAME _require_api_key_user as /notify/send → user_id resolves from the gck_ key→user binding ONLY; a smuggled user_id / server-forced origin / any unknown key → 422 before the handler runs. Handler delegates to a _launch_loop seam that raises 501 launch_not_yet_wired; the OH-JWT mint bridge (T2) + _spawn_loop wiring + 202 (T3) are LATER tasks, deliberately out of scope. Tests pin: extra=forbid (smuggled id/origin/unknown→422), exactly-one-of (neither/both/blank→422), key-binding-only (JWT for a DIFFERENT user never wins; 2 keys never cross), 401 (missing/empty/no-token/unknown/wrong-scheme/revoked, seam never reached), 501 not-yet-wired. Server overlay lives in PARENT repo (/Users/bigsms/src/Projects/OpenHandApp).
