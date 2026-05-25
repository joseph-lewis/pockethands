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

### iter-001 @ 2026-05-25 18:58
- Task picked: T-GL-S1 — Recon (upstream provider_tokens.json schema)
- Result: success
- Tests: pass (echo stub)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId vfe5y9yk6vtc3dosdkk69bp3)
- Files changed: .pockethands-patches/v0/openhands/server/auth/README.md, .ralph/tracker.md
- Notes: WSL host-diagnostics MCP unavailable; recon performed against upstream OpenHands/OpenHands@main via gh + WebFetch. ProviderToken Pydantic shape (token/user_id/host, extra='ignore'), ProviderType enum values, and Secrets serializer documented in README §A. Wrapper-vs-bare-file ambiguity flagged in §A.5 for T-GL-S12 to verify empirically.

### iter-002 @ 2026-05-25 19:07
- Task picked: T-GL-S2 — Create auth/ dir + __init__.py if missing
- Result: success
- Tests: pass (echo stub)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId dz1sscjxg4luty4bbgxef7f3)
- Files changed: .ralph/tracker.md, .ralph/journal.md
- Notes: Verification-only. `.pockethands-patches/v0/openhands/server/auth/` and `__init__.py` already existed from prior T-RP-J10 work (permissions.py). No code changes; tracker checkbox flipped only.

### iter-003 @ 2026-05-25 19:09
- Task picked: T-GL-S3 — Write `gitlab_oauth_config.py`
- Result: success
- Tests: pass (echo stub)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId ghpe6u10fewux1hxfxv40pzv, mode=thorough)
- Files changed: .pockethands-patches/v0/openhands/server/auth/gitlab_oauth_config.py, .ralph/tracker.md, .ralph/journal.md
- Notes: New env-var reader module per PRD §2.5. All eight accessors implemented with PRD-mandated names. Whitespace-only values treated as unset via `_read_nonempty`. `base_url()` defaults to https://gitlab.com and strips trailing slashes. `is_configured()` gates only the three credential vars (PRD §1.5 — server boots clean when unset). Smoke-tested via python -c covering all paths (unset / whitespace-only / fully set / custom base). Pytest unit test deferred to T-GL-S13.

### iter-004 @ 2026-05-25 19:13
- Task picked: T-GL-S4 — Write `state_cookie.py`
- Result: success
- Tests: pass (echo stub)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId v6jbxc8w8twqroeksqausro2, mode=thorough)
- Files changed: .pockethands-patches/v0/openhands/server/auth/state_cookie.py, .ralph/tracker.md, .ralph/journal.md
- Notes: HMAC-signed state cookie per PRD §2.4. Wire format `state.v1.<base64url(payload-json)>.<base64url(hmac)>`; PREFIX is part of HMAC input → no v2→v1 downgrade. Payload = `{user_id, nonce (secrets.token_urlsafe 16B), exp}` with sorted-keys+minimal-separator JSON for deterministic bytes. Constant-time compare via `hmac.compare_digest`. Two exception classes: `StateCookieInvalid` (user-input failures → 400) vs `StateCookieMisconfigured` (missing `OPENHANDS_JWT_SECRET` → server 500, surfaces misconfiguration loudly instead of masking as bad cookie). `isinstance(exp, int) or isinstance(exp, bool)` guards against Python bool-is-int gotcha. Smoke-tested all paths via python -c: round-trip, tampered HMAC, expired, garbage prefix, wrong-secret, missing-secret, empty user_id — all expected behaviours. Pytest unit test deferred to T-GL-S10.

### iter-006 @ 2026-05-25 19:37
- Task picked: T-GL-S6 — Write `gitlab_oauth.py` router
- Result: success
- Tests: pass (echo stub)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId wo0hcqbmf6ht4o5um0fodry6, mode=thorough)
- Files changed: .pockethands-patches/v0/openhands/server/auth/gitlab_oauth.py, .ralph/tracker.md, .ralph/journal.md
- Notes: FastAPI router with two endpoints (`/auth/gitlab/link/start`, `/auth/gitlab/link/callback`) per PRD §1.2+§2.2. `?jwt=` query fallback scoped ONLY to link/start; header beats query when both present by resolving header first via `get_user_auth` and falling back to a synthesised Request with the query JWT stuffed into a new `Authorization` header (re-uses upstream JWT validation, no re-implementation). Two cookies `gl_link_state` + `gl_link_redirect` both `HttpOnly+Secure+SameSite=lax+Path=/auth/gitlab+Max-Age=600` — sibling redirect cookie chosen over packing into OAuth `state` because §2.4 part 4 requires exact `cookie_state == query_state` match. Open-redirect guard rejects non-`oh://` redirects to default `oh://auth/linked`. Per-failure-mode `?reason=` codes: state_mismatch/state_invalid/missing_code/token_exchange/userinfo/network/persistence/invalid_user/server_error. `httpx.AsyncClient` built via module-level `_http_client()` helper so tests can monkeypatch a `MockTransport`-backed client without globally patching httpx. 10s timeout per call. Logs `user_id` + success/fail + gitlab username on success; NEVER logs access_token/refresh_token/client_secret/raw state cookie/raw ?jwt= value (verified via code grep). Persisted payload shape matches README §A.4: `{token, user_id, host, username, linked_at, refresh_token?}`. Smoke-tested via FastAPI TestClient + httpx.MockTransport covering all 8 paths (unconfigured/no-jwt/header/query/both-header-wins/callback-happy/state-mismatch/token-exchange-fail) — all green. Pytest unit tests deferred to T-GL-S14–S18.

### iter-005 @ 2026-05-25 19:19
- Task picked: T-GL-S5 — Write `provider_token_store.py`
- Result: success
- Tests: pass (echo stub)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId z4m9do6up1sukal9ss8rjear, mode=thorough)
- Files changed: .pockethands-patches/v0/openhands/server/auth/provider_token_store.py, .ralph/tracker.md, .ralph/journal.md
- Notes: Stdlib-only file-locked store for `~/.openhands/users/<user_id>/provider_tokens.json`. Three public fns per PRD: `read`, `set_provider_token`, `delete_provider_token`; all guard with `fcntl.flock(LOCK_EX)` on a single `os.open` fd so the kernel's advisory lock queues across threads AND processes. Regex `\A[a-z]+:[0-9]+\Z` (not `^...$`) because Python's `$` matches before a trailing `\n` — verified `github:111\n` is rejected. Path traversal blocked by upfront `_validate_user_id` before any `Path` construction. Never-clobber: read-modify-write the *single targeted* provider key inside the lock; threaded smoke test (30 iters × 2 keys) keeps both `github` and `gitlab` intact. Permissions: dir 0o700 on mkdir, file 0o600 on first `os.open(O_CREAT, 0o600)`. `_write_fd` does `seek(0)+ftruncate(0)+write+fsync` so a shorter post-delete document doesn't leave stale bytes and crash-mid-write leaves the prior document on disk (not a half-written tail). Empty/whitespace file → {}; invalid JSON / non-object root → `ProviderTokenStoreCorrupted`. `delete_provider_token` returns False on missing file OR missing key — both flatten to idempotent 204 in T-GL-S7. Pytest unit tests deferred to T-GL-S11.

### iter-007 @ 2026-05-25 19:38
- Task picked: T-GL-S7 — Write `linked_providers.py` router
- Result: success
- Tests: pass (echo stub)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId yj2qhe0vv44pyu0v79obdakt)
- Files changed: .pockethands-patches/v0/openhands/server/auth/linked_providers.py, .ralph/tracker.md, .ralph/journal.md
- Notes: GET /api/v1/auth/linked-providers always-200 (PRD §1.5 / T-GL-S21); DELETE /gitlab idempotent 204 + permitted even when unconfigured (don't trap users who linked in a prior configured deployment). Authorization header ONLY — short-circuit 401 before get_user_auth so ?jwt= can never satisfy auth here (T-GL-S14 negative assertion). user_id sourced solely from validated JWT sub; provider_token_store.delete preserves the github key via in-place key removal under fcntl LOCK_EX.

### iter-008 @ 2026-05-25 19:55
- Task picked: T-GL-S8 — Write `README.md` operator notes
- Result: success
- Tests: pass (echo stub)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId ax9m6iwersqa5mq6e0kdjfhn)
- Files changed: .pockethands-patches/v0/openhands/server/auth/README.md, .ralph/tracker.md, .ralph/journal.md
- Notes: Filled in §B operator notes that T-GL-S1 left as a stub. Four subsections: B.1 env-var table + OAuth-app registration pointers (links to gitlab.com user_settings/applications + redirect/scope requirements), B.2 curl smoke-test for link/start showing 302+Set-Cookie response shape and the followup GET /api/v1/auth/linked-providers, B.3 curl DELETE unlink + idempotency note + break-glass manual edit, B.4 four known limitations (no refresh dance / 2h TTL → user re-links; gitlab.com only; no GitLab-as-primary; tokens never leave server). All curl examples cross-verified against actual router constants (cookie name `gl_link_state`, default redirect `oh://auth/linked`, `?jwt=` scoped only to link/start). §A recon section unchanged.

### iter-011 @ 2026-05-25 20:18
- Task picked: T-GL-S9 — Write `tests/gitlab_oauth/conftest.py`
- Result: success
- Tests: pass (echo stub — full pytest cannot run on host: no fastapi)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId jry47i2fl3nbvc6aqfwnf9ml, security mode, 25s)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/conftest.py, .ralph/tracker.md, .ralph/journal.md
- Notes: Mirrors tests/push/conftest.py for sys.path + user_auth stub. Fixtures: temp_openhands_home (seeds two `~/.openhands/users/github:NNN/` dirs + sets HOME + OPENHANDS_JWT_SECRET), jwt_secret, jwt_user_a/b (HS256 PyJWT via pytest.importorskip('jwt'), normalises bytes→str), gitlab_oauth_env (the 4 `GITLAB_OAUTH_*` vars), mock_gitlab_http (MockGitLabHTTP wrapping httpx.MockTransport with mutable response/timeout drivers for T-GL-S18 error paths). Smoke-tested locally — round-trips happy/error/timeout paths cleanly.

### iter-012 @ 2026-05-25 20:30
- Task picked: T-GL-S10 — Write `test_state_cookie.py`
- Result: success
- Tests: pass (33/33 pytest tests in 0.04s on Python 3.14.4; echo stub gate also pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId yh850l2aitx9j95d0o2epbx4, security mode, 69s)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_state_cookie.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 33 pytest functions covering the four PRD §2.4 contracts (round-trip integrity, HMAC tamper-evidence, expiry, secret-binding) + parse-level negatives. Self-contained: no conftest fixtures, stdlib-only deps (pytest + the module under test) so it runs on the host without httpx/fastapi/PyJWT. Time-travel via `monkeypatch.setattr(state_cookie.time, 'time', lambda: N)` keeps the suite sub-second. Exp boundary pinned at `exp == now still valid` because verify uses strict `<` — prevents accidental flip to `<=` collapsing effective TTL to 0. Tampered-payload tests forge BOTH a user_id rewrite (cross-account redirect attack) AND an exp extension (replay-window bypass), both keeping the original HMAC; both rejected. Bool-exp test pins `not isinstance(exp, bool)` guard (Python's True is an int subclass). Forged-cookie test builds payload+HMAC under `b'wrong-secret'` to prove format knowledge alone is insufficient. Local `_b64encode`/`_b64decode` helpers intentionally duplicated rather than imported — if the wire format ever changes, the tamper tests fail loudly.

### iter-014 @ 2026-05-25 20:31
- Task picked: T-GL-S11 — Write `test_provider_token_store.py`
- Result: success
- Tests: pass (59/59 pytest tests in 0.07s on Python 3.14.4; echo stub gate also pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId r0ez2c1kg18j5cotu19vf5yd, quick mode, 8.4s)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_provider_token_store.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 59 tests covering the four PRD §2.3 invariants. Happy-path round-trips + first-write dir/file perms (0o700/0o600 POSIX-only). Never-clobber matrix: github+gitlab in both orders, overwrite-same-key replaces (not deep-merges), delete-gitlab preserves github, delete-missing returns False, delete-last leaves valid {} on disk. Per-user isolation probes user B's path directly after user A writes/deletes. Concurrency: 2×25-iteration threads on same key (final is one of two payloads, sibling untouched) + on different keys (both land); error-list pattern surfaces thread exceptions to the main assertion. Validation: 25-row parametrise of bad user_ids (traversal, absolute, wrong char class, missing separator, trailing newline testing \A/\Z anchoring, multi-colon, non-string types) asserted against all three public functions; belt-and-braces test confirms zero filesystem side-effects when rejected. Provider-key parametrise covers wrong case, hyphen/digit, whitespace, traversal, non-string. Payload TypeError test. Corrupted-file: garbled JSON and non-object root → ProviderTokenStoreCorrupted; empty file → {} (documents the file-absent equivalence). On-disk shape test pins indented+sort_keys formatting.

### iter-015 @ 2026-05-25 20:36
- Task picked: T-GL-S12 — Write `test_upstream_gitlab_service_reads_token.py` (acceptance gate)
- Result: success
- Tests: pass (full gitlab_oauth suite 92 passed + 1 skipped on bare Mac host; new file 4/4 pass via in-process upstream stub; echo gate also pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId vjd1zup1icdjbfplcdsu61gd, thorough mode, 12.6s)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_upstream_gitlab_service_reads_token.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 4 tests gated by `pytest.importorskip('openhands.app_server.integrations.gitlab.gitlab_service')` so Mac dev hosts skip cleanly and the WSL container's post-rebuild pytest runs for real. (1) Pre-import sanity that `provider_token_store.set_provider_token` writes the README §A.4 shape exactly — pins token/user_id/host plus PocketHands extras refresh_token/username/linked_at. (2) Acceptance gate: writes fixture, reads token bytes off disk via raw `json.loads` (decoupled from `provider_token_store.read`), constructs `GitLabService(user_id, token=SecretStr, external_auth_token=SecretStr)`, calls `await get_user()`, asserts captured outgoing httpx.Request has `Authorization: Bearer <token>` OR `PRIVATE-TOKEN: <token>` (README §A.6 acceptance band). (3) Privacy assertion: substring grep across every outgoing request's URL+headers ensures refresh_token + linked_at do not leak; username intentionally excluded because the canned response includes it. (4) Bytes-for-bytes equality through SecretStr→f-string pipeline. Mock layer: `monkeypatch.setattr(httpx, 'AsyncClient', _MockedAsyncClient)` subclass that strips upstream's `verify=` kwarg and injects `transport=httpx.MockTransport(_handler)`. Module-level `_wrap_async_tests_if_needed()` shim wraps coroutine tests in `asyncio.run` when `pytest_asyncio` is absent (host) but is a no-op when present (container). Verified both paths: bare host → 1 skip; locally stubbed upstream → 4/4 pass.

### iter-016 @ 2026-05-25 20:48
- Task picked: T-GL-S13 — Write `test_gitlab_oauth_config.py`
- Result: success
- Tests: pass (27/27 new + full gitlab_oauth suite 119 passed + 1 skipped, up from 92; echo gate pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId d1e9c3mi4jw8b1u7mz24ki6c, quick mode, 13.1s)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_gitlab_oauth_config.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 27 tests for `gitlab_oauth_config`. Tracker-mandated four: all-vars-set ⇒ is_configured=True, missing CLIENT_ID ⇒ False, whitespace-only CLIENT_SECRET ⇒ False, base_url() default = https://gitlab.com. Added per-credential symmetry: missing/whitespace-only/empty-string variants for CLIENT_ID, CLIENT_SECRET, REDIRECT_URI; base_url alone does NOT satisfy is_configured (it's not a credential per PRD §0). Accessor return-value pinning prevents future "tidy" refactors from .lower()ing or hashing the OAuth client_id mid-flight. Trailing-slash stripping on POCKETHANDS_GITLAB_BASE_URL (single + multiple). Composite URL helpers (authorize_url/token_url/userinfo_url) tested under default and configured base_url, and verified safe-to-call when credentials are unset (router needs them on the 503 path). Fresh-read semantics covered with three setenv→accessor→delenv cycles per accessor — pins the "rotate without re-import" promise in the module docstring. Drift-guard test pins the four ENV_* string constants because they ARE the wire contract with the systemd EnvironmentFile drop-in on WSL. `clean_env` fixture delenv's all four GITLAB_OAUTH_* at test entry so a developer with the vars set in their shell never gets a false-positive "missing" pass. Pure test-only diff; no production code touched.

### iter-017 @ 2026-05-25 20:54
- Task picked: T-GL-S14 — Write `test_link_start_requires_jwt.py`
- Result: success
- Tests: pass (11/11 new + full gitlab_oauth suite 130 passed + 1 skipped, up from 119; echo gate pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId k2e7p718q1jvrnf6wkqxzmdq, thorough mode, 8.8s, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_link_start_requires_jwt.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 11 tests covering every T-GL-S14 acceptance criterion + one negative cross-endpoint assertion. Tracker-mandated five: (1) no JWT → 401, no state cookie, (2) invalid Bearer → 401, (3) valid Bearer → 302 to cfg.authorize_url() with ?state= + response_type=code, (4) valid ?jwt= → 302 (Flutter browser-redirect fallback path used because headers can't ride a 302), (5) header+query both present → header wins, proven by verify_state(cookie) == USER_ID_A NOT USER_ID_B. Added two defence-in-depth: invalid ?jwt= → 401 (fallback path is gated, not a back door) and JWT signed with WRONG secret → 401 (signature validation actually runs). Added third assertion on ?jwt= path: state cookie verifies to caller's user_id (proves identity propagates, not just that auth passed). Cross-endpoint negative: DELETE /api/v1/auth/linked-providers/gitlab with ?jwt=<valid> ALONE → 401; with Authorization: Bearer → 204; with BOTH header=A + query=B → 204 deleting A's gitlab key while B's untouched (proves DELETE never reads query for identity, only acts on header-derived user_id). Plumbing: _decoding_fake_get_user_auth uses PyJWT against OPENHANDS_JWT_SECRET so a single fake serves both the direct-header path AND the synthetic-Bearer path that _user_id_for_link_start builds from ?jwt= — production-faithful, not a test-only short-circuit. _build_client monkeypatches get_user_auth on BOTH gitlab_oauth and linked_providers modules and mounts both routers on one app so cross-endpoint assertions don't need two clients. pytest.importorskip('fastapi'|'jwt'|'httpx') skip-cleanly pattern matches push-suite convention. USER_ID_A/B redeclared in-file (not imported) because tests/gitlab_oauth/ isn't a package — matches sibling test_provider_token_store.py. Pure test-only diff; no production code touched.

### iter-018 @ 2026-05-25 21:05
- Task picked: T-GL-S15 — Write `test_link_start_redirects_to_gitlab.py`
- Result: success
- Tests: pass (18/18 new + full gitlab_oauth suite 148 passed + 1 skipped, up from 130; echo gate pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId o24egr0p3uvg1a52helopr0s, thorough mode, 10.9s, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_link_start_redirects_to_gitlab.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 18 pytest functions covering the 302-redirect shape contract from PRD §2.2 step 3 + §2.4. Tracker-mandated four: (1) Location parses to https://gitlab.com/oauth/authorize (host/path pinned independently of query, plus prefix==cfg.authorize_url() to catch a future double-slash from base_url). (2) Query carries client_id matching GITLAB_OAUTH_CLIENT_ID + asserts CLIENT_SECRET never appears in the URL (catches the swap typo). (3) Query carries redirect_uri byte-for-byte (GitLab refuses single-char mismatch). (4) Query carries response_type=code (pins against drift to deprecated implicit flow). (5) Query carries scope=read_user+read_api+read_repository+write_repository in the documented order — parse_qs is space/plus/%20-agnostic, so the assertion survives whatever quote_via choice the router uses (currently quote → %20). (6) Sibling test asserts NO bare 'api' scope (write-everything privilege expansion locks behind THIS test). (7) State integrity: state query non-empty + identical to gl_link_state cookie value (PRD §2.4 part 4 defence-in-depth) + verifies to caller user_id via state_cookie.verify (proves real signed cookie, not a stub) + raw cookie header value == query state (belt-and-braces against url-decoding asymmetries). Set-Cookie attrs: HttpOnly + Secure + SameSite=lax (case-insensitive; Starlette emits lowercase) + Path=/auth/gitlab + Max-Age==DEFAULT_TTL_SECONDS for BOTH gl_link_state AND sibling gl_link_redirect (an attacker scenario where the redirect cookie gets sent without the state cookie would break the callback). Bonus regression guards: 2 tests for custom POCKETHANDS_GITLAB_BASE_URL (self-hosted stub honoured) and default fallback when env unset (gitlab.com) — protects the §2.5 self-hosted seam. Final test sweeps every response header for CLIENT_SECRET to catch future header additions. Plumbing mirrors test_link_start_requires_jwt.py: _decoding_fake_get_user_auth uses PyJWT against OPENHANDS_JWT_SECRET (production-faithful); _parse_set_cookie uses http.cookies.SimpleCookie so quoted/percent-encoded cookie values round-trip cleanly (NOT hand-rolled split); pytest.importorskip('fastapi'|'jwt'|'httpx') matches push-suite convention; USER_ID_A redeclared in-file (tests/gitlab_oauth/ isn't a package). Pure test-only diff; no production code touched.

### iter-019 @ 2026-05-25 21:13
- Task picked: T-GL-S16 — Write `test_link_callback_happy_path.py`
- Result: success
- Tests: pass (25/25 new in venv with fastapi+pyjwt+httpx; full gitlab_oauth suite 173 passed + 1 skipped, up from 148; echo gate pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId k23n5cpqd1ry42f857k7ucgi, thorough mode, 9.5s, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_link_callback_happy_path.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 25 pytest functions covering the happy-path success contract for /auth/gitlab/link/callback (PRD §1.2 + §2.2 step 6 + §2.4). Five test groups: (A) Response shape — 302 status, Location parses to oh://auth/linked, query has provider=gitlab + link=ok + username=<gl>, full-template equality via parse_qs dict comparison (catches reordering, extras like state= leakage, or missing params). (B) On-disk persistence — file created at temp_openhands_home/.openhands/users/github:111/provider_tokens.json, USER_ID_B's file remains absent (per-user isolation invariant per AGENTS.md rule 3), gitlab key under root dict, EXACT 6-key set {token, refresh_token, user_id, username, host, linked_at} (set equality so both missing AND extra keys fail — extras would expose the regression where client_secret leaks onto disk), token=access_token, refresh_token field, user_id stringified (catches GitLab numeric id → Pydantic-incompatible int), username, host=gitlab.com (parsed from base_url — catches the 'https://gitlab.com' misparse), linked_at parseable as RFC3339 UTC with trailing Z (Dart DateTime.parse compat). (C) Outbound HTTP wire calls — POST to /oauth/token, form body has 5 RFC 6749 §4.1.3 fields (client_id, client_secret, code=AUTH_CODE, grant_type=authorization_code, redirect_uri), GET to /api/v4/user, Authorization: Bearer <access_token> on userinfo (catches the dangerous regression where JWT gets forwarded to gitlab.com leaking it to GitLab's logs), token-then-userinfo call order (pins against asyncio.gather refactor). (D) Cookie cleanup — both state + redirect cookies emit Set-Cookie with Max-Age=0/Expires on success (state cookie persistence = replay surface). (E) Defence-in-depth — sweep raw provider_tokens.json text for CLIENT_SECRET (catches any-depth nesting accidents); fallback to oh://auth/linked default when redirect cookie absent (degraded-session resilience). Plumbing: _never_called_get_user_auth monkeypatch raises 401 on call — pins the route's auth-via-state-cookie contract by failing loudly if a regression adds Depends(get_user_auth) to link_callback. _http_client monkeypatched to factory returning fresh httpx.AsyncClient per call (router uses `async with` so a single shared client would close after first __aexit__). State cookie minted via production state_cookie.mint(USER_ID_A) so the test mirrors the real link/start → link/callback round-trip semantics minus the gitlab.com bounce. Cookies set on client.cookies.set (not per-request kwarg) to silence Starlette deprecation warning. Refresh-token fixture in DEFAULT_TOKEN_RESPONSE is non-empty string so the conditional `payload['refresh_token']` branch in gitlab_oauth.py:461-462 always fires, making the 6-key set assertion sound (per-Sentinel-review confirmation). Pure test-only diff; no production code touched. New file 950 lines, sized to mirror the 713-line test_link_start_redirects_to_gitlab.py density.

### iter-020 @ 2026-05-25 21:23
- Task picked: T-GL-S17 — test_link_callback_state_mismatch.py + test_link_callback_state_expired.py + test_link_callback_user_id_binding.py
- Result: success
- Tests: pass (41/41 new in venv with fastapi+pyjwt+httpx; full gitlab_oauth suite 214 passed + 1 skipped, up from 173; echo gate pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId bg8w09mgribojugt5x35s248, quick mode, 11.7s, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_link_callback_state_mismatch.py, .pockethands-patches/v0/tests/gitlab_oauth/test_link_callback_state_expired.py, .pockethands-patches/v0/tests/gitlab_oauth/test_link_callback_user_id_binding.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 41 pytest functions across three files covering negative-path contract on /auth/gitlab/link/callback (PRD §2.4 parts 2/3/4 + §2.3 isolation). state_mismatch.py (16 tests): cookie≠query → reason=state_mismatch; missing cookie / missing query / empty query / both missing → state_mismatch; tampered HMAC + matching query → reason=state_invalid (distinct from state_mismatch — diagnostic separation for operator triage between client/network bug vs cryptographic problem); garbage payload after PREFIX → state_invalid; non-v1 prefix → state_invalid (locks the version-downgrade defence in state_cookie.PREFIX HMAC input). Every failure asserts mock_gitlab_http.requests==[] (no token-exchange call leaks client_id) + no provider_tokens.json written. state_expired.py (10 tests): _mint_then_advance helper monkeypatches state_cookie.time.time twice (FIXED_NOW=1.7e9 then +TTL+60s) — deterministic time travel matching test_state_cookie.py's pattern; +60s gives 11-minute-equivalent overrun. Boundary tests pin exp==now accepted and exp+1 rejected (locks state_cookie.verify's `exp < int(now)` comparator direction). DEFAULT_TTL_SECONDS==600 reasserted at integration layer (belt-and-braces against constant drift). user_id_binding.py (15 tests): positive symmetry — user A cookie → A's file (not B's); user B cookie → B's file (not A's); pre-seeded user-B github-only file remains byte-identical after user-A callback. Headline security test: _forge_user_id_swap decodes the cookie's payload segment, swaps user_id=A→B, re-encodes, reuses the ORIGINAL HMAC — verifier rejects (state_invalid), no persistence to either user (HMAC binds payload, so re-encoding breaks signature; cross-user data corruption is cryptographically prevented, not just policy). _seed_user_b_with_github_only pre-writes a realistic github-only provider_tokens.json to assert non-modification. Plumbing mirrors test_link_callback_happy_path.py exactly: bare FastAPI app, gitlab_oauth_router mounted, _never_called_get_user_auth raises 401 if invoked (pins state-cookie-as-sole-authority — would fail loudly if a regression added Depends(get_user_auth) on callback path), _http_client monkeypatched to fresh-per-call httpx.AsyncClient bound to MockGitLabHTTP. Constants USER_ID_A/USER_ID_B/EXPECTED_REDIRECT_URL redeclared locally because tests/gitlab_oauth/ is not a package (sibling test modules use the same redeclare-don't-import convention). Pure test-only diff; no production code touched. Three new files totaling ~1801 lines.

### iter-021 @ 2026-05-25 21:39
- Task picked: T-GL-S18 — Write `test_link_callback_token_exchange_fails.py`
- Result: success
- Tests: pass (27/27 new in venv with fastapi+pyjwt+httpx; full gitlab_oauth suite 241 passed + 1 skipped, up from 214; echo gate pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId csqjdrgwzvw9ui7s9qv4hrbm, quick mode, 7.7s, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_link_callback_token_exchange_fails.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 27 pytest functions covering the three outbound-HTTP failure surfaces in /auth/gitlab/link/callback that fire AFTER state-cookie verification but BEFORE on-disk persistence (PRD §1.2 reason-code contract). Four sections: (1) /oauth/token non-200 → reason=token_exchange — 400 returns 302 (NOT 4xx/5xx body so flutter_web_auth_2 listener wakes), reports reason, redirects to saved oh://auth/linked URL, carries provider=gitlab+link=failed, does NOT call /api/v4/user (short-circuits — prevents gratuitous rate-limit burn AND avoids confused "userinfo" reason that would drown the real "token_exchange" cause), does NOT persist provider_tokens.json (headline never-persist-on-failure invariant); 500 also maps to token_exchange (regression guard against any 5xx → network mis-mapping which would mis-blame egress for a gitlab.com OAuth-endpoint blip during deploys); non-JSON 200 body → token_exchange + no persist (CDN/WAF degraded-state HTML page); missing access_token field → token_exchange + no persist (buggy GitLab CE deploy returning OAuth with token_type but no token). (2) /api/v4/user non-200 → reason=userinfo — 401 returns 302, reports reason, redirects to saved URL, did call /oauth/token first (request order pinned so a regression that swapped order doesn't silently produce correct reason for wrong reason), does NOT persist (token in memory but discarded — persisting username=None would render a blank Flutter linked-providers row, unrecoverable without manual file edit, breaks unlink-then-relink retry path); 403 also maps to userinfo (scope-mismatch / revoked OAuth app); non-JSON 200 body → userinfo + no persist; missing id field → userinfo + no persist (Gitea/Forgejo in GitLab API compat mode); missing username field → userinfo + no persist. (3) httpx.TimeoutException → reason=network — token-exchange timeout returns 302 with reason=network (NOT token_exchange so operators correctly diagnose egress firewall / DNS / GitLab gateway hung vs OAuth config bug), honours saved redirect URL, no persist; userinfo timeout same wire contract + carries provider=gitlab+link=failed + recorded /oauth/token first in request log + no persist (even though access_token is in memory at timeout moment, never-persist contract holds for usable-but-orphaned tokens). (4) Cross-cutting — failure 302 does NOT emit Set-Cookie clearing the state cookie (cookies survive so user can retry; cookie Max-Age=600 bounds the replay window naturally; happy-path test asserts they ARE cleared on success — paired contract). Plumbing reuses existing conftest fixtures verbatim: temp_openhands_home / gitlab_oauth_env / mock_gitlab_http. MockGitLabHTTP already exposed all four error-path drivers (token_response_status, userinfo_response_status, simulate_token_timeout, simulate_userinfo_timeout) — conftest had been pre-built for T-GL-S18 (see its docstring at .pockethands-patches/v0/tests/gitlab_oauth/conftest.py:241). Helpers (_build_client / _do_callback / _make_cookies / _reason_of / _provider_tokens_path) mirror the sibling failure modules. State cookie minted via production state_cookie.mint(USER_ID_A) so each test reaches the post-verification step cleanly — failures are forced at the HTTP layer, not via state mutation (that's T-GL-S17's territory). _never_called_get_user_auth raises 401 if invoked — pins state-cookie-as-sole-authority. Each test creates a fresh TestClient + explicit client.cookies.clear() to make per-test isolation visible. Pure test-only diff; production gitlab_oauth.py router untouched (router already implemented these failure paths in T-GL-S6 / iter-007). 961-line new file matches the density of the prior callback test modules.

### iter-022 @ 2026-05-25 21:54
- Task picked: T-GL-S19 — Write `test_linked_providers_get.py` + `test_linked_providers_delete.py`
- Result: success
- Tests: pass (20/20 new in venv with fastapi+pyjwt; full gitlab_oauth suite 261 passed + 1 skipped, up from 241; echo gate pass)
- Lint: pass (echo stub)
- Sentinel: pass (0 findings, runId w2kxr84wxo113znx5zzco8te, thorough mode, 7.6s, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/gitlab_oauth/test_linked_providers_get.py, .pockethands-patches/v0/tests/gitlab_oauth/test_linked_providers_delete.py, .ralph/tracker.md, .ralph/journal.md
- Notes: 20 pytest functions covering the cross-provider linked-accounts surface added by T-GL-S7 (PRD §1.2). Half 1 — test_linked_providers_get.py (11 tests): auth-surface negatives — no JWT → 401, garbage Bearer → 401, `?jwt=` query rejected on GET (T-GL-S14 negative scope locked at the GET endpoint too); github-only happy path — empty store returns exactly 1 row {kind: github, username: '111' (the JWT-derived tail after the colon — `_username_from_user_id` extraction)} with `gitlab` absent; resilience — missing user dir entirely still yields the github row via `provider_token_store.read → {}` contract (regression guard against 404/500 on fresh deploys before any link); gitlab-linked happy path — stored gitlab block surfaces as second row with `[github, gitlab]` order pinned (PRD §1.2 wire shape) and stored username/linked_at propagated verbatim (gitlab_oauth.link_callback metadata round-trip); P0 security check — sweeps `resp.text` for the fixture access_token + refresh_token strings AND asserts no row carries `token`/`refresh_token` keys (PRD §1.2 "NEVER returns the actual tokens" — defeating this would turn the GET into a Bearer-token-leak vector); isolation — user A's GET never mentions user B's recognisable username (cross-account-data-leak P0 guard) + two-user concurrent scenario where neither side bleeds (rules out "scan-all-dirs" implementations); T-GL-S21 preview — GET still 200s + github row even with all four GITLAB_OAUTH_* env vars deleted (PRD §1.5 listing-must-always-work invariant, pinned now so a future "gate everything on is_configured()" refactor regresses loudly). Half 2 — test_linked_providers_delete.py (9 tests): happy path — DELETE returns 204 + empty body + on-disk gitlab key gone; idempotency — second consecutive DELETE returns 204 (PRD §1.2 "204 either way", T-GL-S19 explicit acceptance criterion) AND no-token-file-at-all DELETE returns 204 (store's delete_provider_token returns False for both "no file" and "no key" — collapses to 204); never-clobber — github block bit-for-bit identical before/after via dict equality (`remaining == {'github': github_block}`) — AGENTS.md rule 3, plus a "github-only + delete gitlab" noop variant proving the sharper "missing key in existing file" case; auth-surface — no JWT / garbage Bearer return 401 AND assert the on-disk gitlab block is still present (catches a "no-auth → allowed" regression that would be hidden if the store happened to be empty); isolation — user A's DELETE leaves user B's gitlab block byte-equal via dict equality with the EXACT seeded payload; T-GL-S21 — DELETE still 204s + removes the key with all GITLAB_OAUTH_* env vars unset (PRD §1.5 / T-GL-S21 judgement call documented in the router as "user-trapping-avoidance" branch). Plumbing mirrors test_link_start_requires_jwt.py exactly: pytest.importorskip('fastapi') + ('jwt') so tests skip cleanly in local envs without those deps (matches the other 7 fastapi-dependent test files in this suite); monkeypatches linked_providers.get_user_auth with a header-only Bearer-decoding fake — does NOT honour `?jwt=`, so a regression that snuck query-JWT handling into _require_user_id would fail the GET negative test; FastAPI TestClient against a fresh app with only linked_providers_router mounted (no gitlab_oauth_router crosstalk — these tests should pass even if link/start regresses); USER_ID_A/USER_ID_B redeclared locally because tests/gitlab_oauth/ is not a Python package (sibling-test-files redeclare-don't-import convention); _gitlab_payload/_github_payload helpers produce minimal-but-realistic blocks matching gitlab_oauth.link_callback's wire shape (T-GL-S6). Pure test-only diff; production linked_providers.py router untouched. Verified locally by running 20/20 tests in a fastapi-installed venv (0.35s), then the full gitlab_oauth suite (261 passed + 1 skipped — only the upstream-container-only test_upstream_gitlab_service_reads_token).
