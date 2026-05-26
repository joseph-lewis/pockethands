# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Tracker populated from PRD §3 — 12 OAuth-hardening tasks (T-OH-S1..S9, T-OH-F1..F3) added below in PRD order. Done iter-001.
- [x] T-OH-S1: Reconnaissance — diff Mac `.pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py` vs live WSL `/app/openhands/server/auth/github_oauth_user_auth.py`; if WSL is newer (hot-fix on 2026-05-26), copy WSL → Mac and commit; confirm `provider_tokens.json` schema; grep Flutter `pockethands/lib/features/auth/` for `JwtStore`/`access_token`/`secure_storage`; write findings to `.ralph/notes/T-OH-S1-recon.md`.
- [x] T-OH-S2: Test scaffolding — create `.pockethands-patches/v0/tests/oauth_hardening/{__init__.py,conftest.py,README.md}` with the fixtures `monkeypatch_env`, `state_store_dir`, `mock_github_token_endpoint`, `mock_github_user_endpoint`, `frozen_time`. Single dummy `True is True` test must pass inside the container.
- [x] T-OH-S3: Fix A — configurable state TTL. Create `openhands/server/auth/oauth_config.py` (env var `OPENHANDS_OAUTH_STATE_TTL_SECONDS`, default 1800, clamp 60..7200). Patch `github_oauth_user_auth.py` and `state_cookie.py` to delegate. 6 tests in `test_state_ttl.py` all green.
- [x] T-OH-S4: Fix D — file-backed state store at `~/.openhands/oauth_state/` with LRU cache size 256 write-through. Replace in-memory `_state_store` in `github_oauth_user_auth.py`. 10 tests in `test_state_store.py` all green; manual restart smoke on WSL passes.
- [x] T-OH-S5: Fix B — friendly retry surface. Template `openhands/server/auth/templates/oauth_error.html` (inline SVG/CSS, no JS, no external requests). New `POST /auth/github/restart`. Wrap `github_callback()` error paths to render template instead of raising. 10 tests in `test_friendly_retry.py` all green.
- [x] T-OH-S6: Fix C part 1 — `openhands/server/auth/refresh_tokens.py` with `mint`/`verify`/`rotate`/`revoke_all`. Store under `~/.openhands/users/<user_id>/refresh_tokens.json` (mode 0600). Patch callback to mint RT + append `&refresh=<rt>` to redirect. 10 tests in `test_refresh_tokens.py` all green.
- [x] T-OH-S7: Fix C part 2 — `POST /auth/github/refresh` + `POST /api/v1/auth/logout` routes. 8 tests in `test_refresh_endpoint.py` all green.
- [x] T-OH-S8: Fix C part 3 — `openhands/server/auth/gitlab_refresher.py` background refresher; wire into `linked_providers.py::list_providers()`. 5 tests in `test_gitlab_refresher.py` all green; existing GitLab tests still green.
- [x] T-OH-F1: Flutter — patch deep-link handler to parse `?refresh=<rt>` alongside `?token=<jwt>`; store both in secure storage. 3 tests in `test/features/auth/deep_link_handler_test.dart` green.
- [x] T-OH-F2: Flutter — new `refresh_service.dart` with 6h `Timer.periodic` that refreshes JWT when within 7d of expiry. Wire into `main.dart`. 6 tests in `test/features/auth/refresh_service_test.dart` green; manual emulator smoke (clock-forward 25 days, observe `/refresh` fires) passes.
- [x] T-OH-F3: Flutter — logout button calls `POST /api/v1/auth/logout` before clearing local storage; best-effort (still clears local on network failure). 2 tests in `test/features/auth/logout_test.dart` green.
- [x] T-OH-S9: Deploy + smoke on WSL — rebuild Docker as `pockethands-openhands:<sha>-patches-v19-oauth-hardening`, update `~/openhands-app.env::POCKETHANDS_IMAGE`, `systemctl --user restart openhands-app`. Smoke tests: `/auth/github/login` 302s; bogus `/auth/github/callback` returns 200 text/html with "Try again"; state survives container restart; refresh appears in callback redirect. Done iter-013 — built+deployed `pockethands-openhands:e3d9abf-patches-v19-oauth-hardening`; smoke 1/2/3 green via curl, smoke 4 (refresh-in-redirect) verified at code-path + live `/auth/github/refresh`+`/logout` routes (full e2e = manual emulator, PRD §5.4). See `.ralph/notes/T-OH-S9-deploy.md`.
- [x] FOLLOW-UP (T-OH-S9): Run the full `tests/oauth_hardening/` pytest suite in-container CI. The production image has no `pytest` (runtime-only), so iter-013 verified the deploy via in-image import/route/render checks + 4 live smoke tests instead of the 49 server unit tests. Build a throwaway test image (`FROM v19` + `pip install pytest pytest-asyncio`) and run `pytest /app/.pockethands-patches/v0/tests/oauth_hardening` to satisfy PRD §5 acceptance #1. Done iter-014 — built `pockethands-openhands:v19-oauth-hardening-pytest` (FROM e3d9abf-patches-v19-oauth-hardening + pytest 9.0.3/pytest-asyncio 1.4.0; httpx/fastapi/jwt already in image). First run 49 passed / 1 failed; the lone failure (`test_invalid_falls_back_to_default`) was an in-container `caplog` propagation artifact (OpenHands sets `openhands` logger `propagate=False`; the WARNING was provably emitted to stderr) — fixed the one test to force+restore ancestor propagation. Re-run: **50 passed**. PRD §5 acceptance #1 satisfied. Throwaway image + temp file cleaned up.
- [ ] FOLLOW-UP (T-OH-S9): `refresh_tokens.py` (and existing `provider_token_store.py`) resolve per-user dirs via `Path.home()`, which is `/root` in the container — but the persisted volume is mounted at `/.openhands` (host `/home/claude/.openhands`), so `~/.openhands/users/<id>/refresh_tokens.json` lands in ephemeral `/root` and is LOST on `--rm` restart. A real login's refresh token therefore won't survive a server restart (degrades to today's 30-day re-login — PRD §2.5 BC-acceptable, but defeats Fix C's 90-day sliding window). Fix C-class: add a state-root env override to `refresh_tokens.py`/`provider_token_store.py` (e.g. `OPENHANDS_USERS_DIR`, default `~/.openhands/users`) and set it to `/.openhands/users` in the deploy, OR symlink `/root/.openhands`→`/.openhands` in the image. (Fix D's state store is already persisted via `OPENHANDS_OAUTH_STATE_DIR=/.openhands/oauth_state`, wired in iter-013.)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
