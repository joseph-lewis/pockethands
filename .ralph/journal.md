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

### iter-001 @ 2026-05-26 22:20
- Task picked: FIRST_TASK (bootstrap: populate tracker from PRD)
- Result: success
- Tests: skipped (no test cmd configured — exit 0)
- Lint: skipped (no lint cmd configured — exit 0)
- Sentinel: pass (quick mode, runId jajr02byhhnrl69b73jimouw, 0 findings)
- Files changed: .ralph/tracker.md
- Notes: Working tree arrived with tracker already populated (uncommitted) but it had DELETED the FIRST_TASK placeholder — violates "only [ ]->[x] flips" rule. Did NOT stash (the dirty tracker IS this task's deliverable, and .ralph/loop.lock is the driver's live heartbeat — stashing either would be destructive). Instead restored FIRST_TASK as a flipped [x] line above the 12 transcribed PRD §3 tasks (T-OH-S1..S9, T-OH-F1..F3, PRD order). loop.lock left unstaged for the driver. Next iter picks T-OH-S1 (recon).

### iter-002 @ 2026-05-26 22:25
- Task picked: T-OH-S1 (Reconnaissance)
- Result: success
- Tests: skipped (no-op stub — exit 0)
- Lint: skipped (no-op stub — exit 0)
- Sentinel: pass (quick mode, runId grprfdh2kehrjybhx03olup2, 0 findings, verdict=pass)
- Files changed: .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py (NEW), .ralph/notes/T-OH-S1-recon.md (NEW), .ralph/tracker.md
- Notes: WSL reachable; live github_oauth_user_auth.py (container openhands-app, image v18-oauth-fix) is 323 lines. Mac overlay was MISSING this file entirely → per task line "if WSL is newer, copy WSL→Mac", copied the live version verbatim (base64 transport, ast.parse OK) to seed the overlay that S3..S7 patch. Recon findings: PRD line numbers are stale by ~3 lines (real anchors: STATE_TTL L79, _state_store L85, github_login state-set L138-139, github_callback L155-231); refresh_tokens.json has NO collision with provider_tokens.json; Flutter auth lives at lib/core/auth/ NOT the PRD's lib/features/auth/ (deep-link parse in github_oauth_service.dart L126, not a deep_link_handler.dart). GitLab overlays not yet in v18 image — S9 ships them first.

### iter-003 @ 2026-05-26 22:35
- Task picked: T-OH-S2 (Test scaffolding)
- Result: success
- Tests: pass (configured no-op stub exit 0; real verify `pytest tests/oauth_hardening/` → 1 passed locally w/ pytest 9.0.3 + httpx 0.28.1, no PyJWT)
- Lint: pass (no-op stub — exit 0)
- Sentinel: pass (thorough mode, runId u1gl1pehf83u34j1ttkzkxjr, 0 findings, verdict=pass)
- Files changed: .pockethands-patches/v0/tests/oauth_hardening/{__init__.py,conftest.py,README.md,test_scaffolding.py} (all NEW), .ralph/tracker.md
- Notes: Created suite scaffolding under the v0 overlay (copied into container for CI). 5 fixtures per tracker line. Decisions (all reversible, noted for downstream): (1) followed the existing gitlab_oauth hand-rolled httpx.MockTransport convention (MockGitHubHTTP) rather than the PRD's illustrative `httpx_mock` — pytest-httpx is NOT in requirements-dev.txt; (2) monkeypatch_env implemented as a fixture returning a callable `_apply(**overrides)` since a fixture can't take **kwargs as the PRD literal `monkeypatch_env(monkeypatch, **kwargs)` implies; (3) mock_github_token_endpoint + mock_github_user_endpoint both resolve to ONE shared MockGitHubHTTP via private _mock_github_http (pytest per-test cache) so a callback test driving both endpoints gets one coherent transport. Upstream stub install is additive/idempotent + only fires when real openhands tree absent → composes with gitlab conftest, never stubs in-container. Verified all 5 fixtures via a throwaway 6-test smoke (deleted pre-commit, not in diff). NOTE: a driver-side `.gitignore` edit (`.ralph-*/` archive-loss fix) appeared mid-iter — NOT mine, left unstaged for the driver; committed only the 4 task files + tracker + journal.
