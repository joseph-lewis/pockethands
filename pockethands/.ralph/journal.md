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

### iter-028 @ 2026-06-06 12:30
- Task picked: Minted OH JWT: bound user only, short TTL, never returned/logged/persisted.
- Result: success
- Tests: pass (19 new pytest in test_loop_oh_jwt_mint.py + 15 launch-skeleton = 34/34 via .venv-ralph in 0.52s; flutter test N/A — no Dart touched, hazard rule 6 forbids full-suite. Full tests/push = 539 pass / SAME 10 PRE-EXISTING unrelated failures — confirmed by stashing my changes: baseline 520 pass / identical 10 failed, so net +19 new passing 0 new failures.)
- Lint: pass (flutter analyze: No issues found in 3.2s; ruff check All checks passed + py_compile clean on all 4 changed files; change is server Python in .pockethands-patches overlay)
- Sentinel: pass (verdict pass, 0 findings; 11/11 analyzer modules hit transient 429 usage-limit on cx/gpt-5.5-review — infra non-blocker, skip_if_unreachable=true → PASS per config §221; runId ot0js6il2g5b1qk4fu56iirg. First attempt tb6a1ml40yw8hjxmvfz3yzjx hit ANALYZER_NO_REPO_ACCESS because the project repoPath is the pockethands subdir but the overlay lives in the PARENT repo; re-ran with repoPath=parent.)
- Files changed: .pockethands-patches/v0/openhands/server/push/loop_oh_jwt.py, .pockethands-patches/v0/openhands/server/push/notify_routes.py, .pockethands-patches/v0/tests/push/test_loop_oh_jwt_mint.py, .pockethands-patches/v0/tests/push/test_notify_launch_skeleton.py
- Commit: <filled-by-commit>
- Notes: §7 security checklist #2 (== T2 core / §3.1 Option A / D1). New module push/loop_oh_jwt.py: mint_loop_oh_jwt(user_id, *, ttl_seconds) + LoopJwtMintUnavailable. Signs HS256 with the SAME OPENHANDS_JWT_SECRET as the login JWT (read LAZILY per-call, never cached at import → tests monkeypatch.setenv it; deploy can set it post-import), so the token verifies through the existing GitHubOAuthUserAuth.get_instance path. Claims are EXACTLY {sub, scope:"ralph-loop", iat, exp}; user_id is the ONLY value written as sub (per-user isolation AT the mint). Bound id validated against `\A(?:github|gitlab):[0-9]+\Z` (mirrors auth module's _CANONICAL_SUB_RE) BEFORE touching the secret, so a forged/traversal id (github:../x, gitlab:abc) can NEVER reach jwt.encode. TTL clamped into (0,24h]: over-cap→24h, non-positive→≥1s (cap is a security property, not a 4xx). Missing/empty secret or non-canonical id → LoopJwtMintUnavailable. Why a SEPARATE module from github_oauth_user_auth._mint_jwt (the 30-day login JWT): that module pulls the heavy openhands.app_server.user_auth dep tree which is NOT importable in the overlay unit-test venv; the mint needs only PyJWT+secret. Wired into _launch_loop: mint runs BEFORE any spawn; LoopJwtMintUnavailable → HTTP 503 mint_unavailable logging NOTHING about the token/secret (D1: never logged); on success the token is held in-process and del-ed (T3 threads it into _spawn_loop) then the existing 501 launch_not_yet_wired surfaces. Updated the existing skeleton 501 test (set a secret + canonical numeric id so it reaches the post-mint 501). New tests pin: bound-sub-only + claims-set, different-users-different-subs, TTL default/over-cap/tight/non-positive, no-secret/empty-secret/non-canonical→raise, token-verifies-with-loop-verifier-shape (wrong-secret rejected), endpoint 503 mint_unavailable, token-never-in-response-body-or-logs (mint spy + caplog). Server overlay lives in PARENT repo (/Users/bigsms/src/Projects/OpenHandApp).
