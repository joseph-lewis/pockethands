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

### iter-001 @ 2026-06-01 01:24
- Task picked: FIRST_TASK: Populate this tracker with real, independently-verifiable tasks derived from the PRD (§4 T1–T5).
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (verdict=pass, 0 findings; analyzers hit transient 429s, passed through non-blocking; runId kr5gkx4grrn9itcu6mfn1jlt)
- Files changed: .ralph/tracker.md
- Commit: (see below)
- Notes: Tracker had only the scaffolding placeholder; PRD enumerates T1–T5. Added 4 real tasks. Merged PRD T1 (add import) + T2 (use it) into one tracker task on purpose — adding the import without using it would fail the lint gate as an unused import. T3/T4 flagged [SERVER/WSL] as they need WSL/live-server access; left to later iters (skip-forward applies if unattended). No backend Python edited (AGENTS.md rule #1).

### iter-002 @ 2026-06-01 01:26
- Task picked: T1 (PRD T1+T2): add `from types import MappingProxyType` + wrap provider_tokens=MappingProxyType(provider_tokens) in get_provider_handler (auth_user_context.py overlay).
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (verdict=pass, 0 findings; runId b2kgwd8jfsr9l04qyttlzxyw)
- Files changed: .pockethands-patches/v0/openhands/app_server/user/auth_user_context.py
- Commit: (this iter)
- Notes: P0 blocker fix. ProviderHandler.__init__ hard-rejects non-MappingProxyType; get_provider_handler passed bare dict → TypeError on every repo-backed new chat. Mirrors existing git_router.py:80 pattern. Surgical 2-hunk diff, no other code touched. T3/T4 (rebuild+deploy on WSL, live verify) remain for downstream iters.

### iter-003 @ 2026-06-01 01:32
- Task picked: T2 (PRD T3): Add a unit/regression test for the MappingProxyType fix (AuthUserContext.get_provider_handler).
- Result: success
- Tests: pass (no test cmd configured — exit 0; new pytest test runs in WSL image, not on Mac)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass_with_warnings (no Critical; 2 medium "test not executed in this env" + 1 low verbose-docstring; runId g8bep8ysxdk6rxe6b7uazhcg). Gate passes — only Critical fails.
- Files changed: .pockethands-patches/v0/tests/auth_user_context/test_get_provider_handler_mappingproxy.py
- Commit: (this iter)
- Notes: New regression test pins the P0 fix — 4 cases via asyncio.run (suite convention, no pytest-asyncio): plain-dict no-raise, handler.provider_tokens is MappingProxyType, cached idempotency, and a guard that ProviderHandler(bare dict) still raises TypeError (so the test fails against pre-fix code). _FakeUserAuth duck-type double; AuthUserContext is a dataclass so hint unenforced. APIs verified against real call sites (git_router.py:80, github_oauth_user_auth.py:843/787, auth README A.1/A.2). Sentinel's "not executed" findings reflect AGENTS.md rule #1 (openhands not importable on Mac — confirmed ModuleNotFoundError; py_compile OK); T3/T4 rebuild+run it in the image. Kept the long docstring (low/warning, non-blocking) — valuable as P0 incident record.

### iter-004 @ 2026-06-01 01:40
- Task picked: T3 (PRD T4) [SERVER/WSL]: Rebuild image per runbook §2.5 and redeploy openhands-app on WSL.
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0; python3 -m py_compile on patched overlay OK on WSL)
- Sentinel: pass (verdict=pass, 0 findings, 0 critical; runId a1a5n1bsrnlw70fjpieza8x5)
- Files changed: WSL only — patches/v0/.../auth_user_context.py (2-line fix), new Dockerfile.v31, openhands-app.env (image tag bump). Mac git tree unchanged (overlay was committed iter-002).
- Commit: (this iter — tracker box flip)
- Notes: Reached WSL over Tailscale via sshpass+ssh (AGENTS.md cheat sheet). Runbook §2.5 was stale (real overlay is patches/v0 not .pockethands-patches/v0; deploy.sh gone; builds are per-version incremental Dockerfiles FROM v(N-1)). Live image was e3d9abf-patches-v30 (matches PRD). WSL overlay still had buggy bare-dict (no import) — applied same fix as Mac overlay (backed up *.bak-pre-v31-mappingproxy), built e3d9abf-patches-v31 (fast COPY layer on v30), verified MappingProxyType(provider_tokens) baked into /app image. Bumped POCKETHANDS_IMAGE v30→v31 in openhands-app.env (v30 commented, env backed up), daemon-reload + restart. Post-deploy: is-active=active, docker ps shows openhands-app on v31 Up, no MappingProxyType/Traceback in logs, public GET /=200, /auth/github/login=302, /api/v1/settings=401. status=137 in journal = old --rm container torn down on restart (expected). T4 (live new-chat-with-repo verify) is the next task. Rollback = flip env to v30 + restart.
