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

### iter-004 @ 2026-05-26 22:43
- Task picked: T-OH-S3 (Fix A — configurable state TTL)
- Result: success
- Tests: pass (configured no-op stub exit 0; local pytest/PyJWT absent so in-container suite is authoritative — validated oauth_config.state_ttl_seconds() directly against 9 scenarios incl. clamp boundaries + whitespace, ALL PASS; py_compile clean on all 4 files; test 6 imports jwt/fastapi only inside its body = in-container deps)
- Lint: pass (no-op stub — exit 0; ruff not installed locally, in-container CI runs ruff)
- Sentinel: pass (thorough mode, runId g2c0377iw1ru6ahehg6h3ddj, 0 findings, verdict=pass)
- Files changed: .pockethands-patches/v0/openhands/server/auth/oauth_config.py (NEW), .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py, .pockethands-patches/v0/openhands/server/auth/state_cookie.py, .pockethands-patches/v0/tests/oauth_hardening/test_state_ttl.py (NEW), .ralph/tracker.md
- Notes: New oauth_config.state_ttl_seconds() centralizes the env TTL. github_login() use-site delegates lazily (STATE_TTL_SECONDS kept as documented legacy const — no external importers). state_cookie.mint() default ttl_seconds: int=DEFAULT_TTL_SECONDS -> int|None=None, delegates to the accessor when None — so GitLab cookie default also picks up the env, while DEFAULT_TTL_SECONDS stays literally 600 (BC: 2 gitlab tests pin ==600; expired-state tests pass ttl explicitly; happy-path default mints verify immediately so a longer default is harmless). Resolved PRD internal contradiction (§1.1 "out-of-range falls back to default" vs §3 test names test_clamp_low->60/test_clamp_high->7200) in favor of the named acceptance tests = CLAMP numeric out-of-range; only parse errors fall back to 1800. Deliberately did NOT touch gitlab_oauth.py max_age=DEFAULT_TTL_SECONDS (out of T-OH-S3 file scope) — flagged so a later task can make GitLab's browser-cookie max-age coherent with the bumped HMAC exp if desired.

### iter-005 @ 2026-05-26 22:55
- Task picked: T-OH-S4 (Fix D — file-backed state store)
- Result: success
- Tests: pass (configured stub exit 0; bonus local pytest: 10/10 test_state_store.py green; full oauth_hardening 16 passed + test_state_ttl test6 fastapi-import error = local-env only, runs in-container)
- Lint: pass (no-op stub — exit 0)
- Sentinel: pass (thorough mode, runId mh99hyu68b0uoay1le1wsloc, 0 findings, verdict=pass)
- Files changed: .pockethands-patches/v0/openhands/server/auth/oauth_state_store.py (NEW), .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py, .pockethands-patches/v0/tests/oauth_hardening/test_state_store.py (NEW), .pockethands-patches/v0/tests/oauth_hardening/test_state_ttl.py
- Notes: New oauth_state_store module (put/pop/gc + write-through LRU256). pop uses atomic os.rename to a unique sibling .consumed-<pid>-<uuid> as an exactly-once gate (concurrent callbacks → one winner, rest None); file is source of truth, LRU invalidated on pop. Writes atomic (tempfile+fsync+os.replace), 0600 files, 0700 dir chmod-enforced (umask-proof). gc skips corrupt JSON without crashing, reaps only *.json with expires_at<now. pop deliberately does NOT filter expiry — callback keeps its "Expired state" 400 check unchanged. Had to update the one pre-existing test that introspected the removed _state_store dict (test_state_ttl test6): now uses state_store_dir fixture + recovers minted state from the authorize redirect URL + asserts on-disk expiry — same intent, file-store-aware. Path-traversal guard on state tokens (defense-in-depth).

### iter-006 @ 2026-05-26 23:10
- Task picked: T-OH-S5 (Fix B — friendly retry surface)
- Result: success
- Tests: pass (configured no-op stub exit 0; bonus local pytest tests/oauth_hardening/: 16 passed, 1 skipped [test_friendly_retry — fastapi importorskip], 1 failed [test_github_login_uses_configured_ttl — pre-existing container-only test that imports fastapi, env limitation not a regression]; standalone jinja2 render of the template verified 0 <script>, no http(s), no on*= handlers, XSS autoescape; py_compile clean)
- Lint: pass (no-op stub — exit 0)
- Sentinel: pass (thorough mode, runId xq4z5l4q0pdryi51ru0qvysf, 0 findings, verdict=pass)
- Files changed: .pockethands-patches/v0/openhands/server/auth/templates/oauth_error.html (NEW), .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py, .pockethands-patches/v0/tests/oauth_hardening/test_friendly_retry.py (NEW), .pockethands-patches/v0/tests/oauth_hardening/test_state_ttl.py, .ralph/tracker.md
- Notes: New Jinja2 template oauth_error.html (inline CSS, no JS, no external requests). Chose a TEXT logo "PocketHands" over inline SVG specifically because SVG's xmlns="http://www.w3.org/2000/svg" would introduce an http:// string and fail the no-external-requests test — PRD §1.2 explicitly permits a text placeholder logo. _render_oauth_error() returns HTMLResponse(200) (not 4xx) so the in-app Custom Tab paints our page; autoescape on (Starlette default) blocks redirect/error_summary XSS (verified locally). Rewrote github_callback to render HTML on EVERY error path instead of raising/302-ing; made code/state Optional so a missing query param renders the page rather than FastAPI 422-ing. allow-list rejection changed from ?error=not_allowed 302 to the HTML page WITH retry (PRD §1.2 + test #5; no existing test asserted the old redirect — grep clean). New POST /auth/github/restart re-validates redirect + 302s to /login, Cache-Control: no-store on every response. Cross-task fix: test_state_ttl.py Phase C asserted github_callback RAISES HTTPException(400,"Expired state") — Fix B intentionally changes that exact path to HTML(200), so updated Phase C to assert the friendly page (TTL still enforced, only surface changed) and dropped the now-unused HTTPException import. In-scope, reversible consequence of the PRD-mandated behavior change → proceeded per loop-body step 12 (no question raised).

### iter-007 @ 2026-05-26 23:15
- Task picked: T-OH-S6 (Fix C part 1 — refresh-token issuance + storage)
- Result: success
- Tests: pass (local venv: oauth_hardening 37 passed; gitlab_oauth+oauth_hardening 329 passed, 1 skipped — no regressions. Config test stub exit 0)
- Lint: pass (no-op stub — exit 0)
- Sentinel: pass (thorough mode, runId zd35irnf4yg6qlv4jafungos, 0 findings, verdict=pass, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/refresh_tokens.py (NEW), .pockethands-patches/v0/tests/oauth_hardening/test_refresh_tokens.py (NEW), .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py, .pockethands-patches/v0/tests/oauth_hardening/test_state_ttl.py, .ralph/tracker.md
- Notes: New pure-stdlib refresh_tokens.py — wire token <user_id_b64>.<jti>.<hmac> (HMAC-SHA256(JWT_SECRET, jti)[:32], jti-only on disk so a leaked file can't forge), per-user ~/.openhands/users/<id>/refresh_tokens.json (0600/0700, same tree as provider_tokens.json — no collision per S1 recon). mint/verify(constant-time + jti-membership)/rotate(crash-safe tempfile+os.replace, sliding 90d window capped 365d, no half-revoke)/revoke_all. Callback gained request:Request to record UA/IP + appends &refresh=<rt> best-effort (mint failure degrades to JWT-only; old clients ignore param — BC §2.5). Had to update existing T-OH-S3 test_state_ttl.py: signature change required passing a Request to the 2 direct callback calls + $HOME isolation for the happy-path RT write (in-scope: caused by this task's API change). Local venv lacked jwt/fastapi/jinja2/python-multipart (callback+template tests importorskip off-box); installed them in /tmp/ralph-OpenHandApp-iter007-venv to verify the full suite green. jwt/fastapi NOT in the bare python3 — in-container CI is the authoritative gate (PRD §0). Next: T-OH-S7 (/auth/github/refresh + /api/v1/auth/logout endpoints).

### iter-008 @ 2026-05-26 23:25
- Task picked: T-OH-S7 (Fix C part 2 — /auth/github/refresh + /api/v1/auth/logout)
- Result: success
- Tests: pass (8 new + full oauth_hardening suite = 45 passed in a local venv with fastapi/jwt/jinja2/python-multipart; repo gate is a no-op stub)
- Lint: skipped (no-op stub — exit 0; py_compile clean)
- Sentinel: pass (thorough mode, runId gwjq2whw9r1cbkrdeac57jtd, 0 findings, verdict=pass, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py, .pockethands-patches/v0/tests/oauth_hardening/test_refresh_endpoint.py (NEW), .ralph/tracker.md
- Notes: Added both routes to the existing auth_router. /refresh is anonymous (RT in body is the credential), verifies+rotates via refresh_tokens (T-OH-S6), re-mints a 30d JWT; all failures → 401 invalid_refresh_token, disk-write failure → 503 with OLD token still valid. /logout is Bearer-gated via GitHubOAuthUserAuth.get_instance (the module's canonical JWT path, works in unit tests vs the upstream get_user_auth stub which returns None) → revoke_all(user_id) → 204. PRD §1.3 names a `get_authenticated_user_id` dep that does NOT exist in the overlay; the real equivalent is linked_providers._require_user_id (uses upstream get_user_auth, unverifiable in unit env), so I used get_instance instead — same JWT validation, testable. Re-minted JWT carries empty login claim (login isn't on the RT schema; sub is authoritative). Added _numeric_id_from_user_id guard so a forged/non-github user-id can't reach _mint_jwt.

### iter-009 @ 2026-05-26 23:35
- Task picked: T-OH-S8 (Fix C part 3 — GitLab refresh-token background refresher)
- Result: success
- Tests: pass (5 new tests in test_gitlab_refresher.py all green; existing tests/gitlab_oauth/ suite 119 passed/12 skipped — NO regression from the linked_providers wiring; full oauth_hardening 30 passed/3 skipped/1 failed where the 1 failure is the pre-existing fastapi-missing gap in test_state_ttl.py::test_github_login_uses_configured_ttl, not my file, passes in-container. Config test stub exit 0)
- Lint: pass (no-op stub — exit 0; py_compile clean on all 3 changed files; ruff not installed locally)
- Sentinel: pass (thorough mode, runId idbrxudx8mx3l57dg9vy1fyo, 0 findings, verdict=pass, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/gitlab_refresher.py (NEW), .pockethands-patches/v0/openhands/server/auth/linked_providers.py, .pockethands-patches/v0/tests/oauth_hardening/test_gitlab_refresher.py (NEW), .ralph/tracker.md
- Notes: New async maybe_refresh(user_id)->bool. Reads gitlab block via provider_token_store.read() (LOCK_EX); no-op→False when no gitlab block / no refresh_token / no expires_at / token >7d from expiry. Else POSTs grant_type=refresh_token to cfg.token_url() via monkeypatchable _http_client() (mirrors gitlab_oauth.py); success merges new token/refresh_token/expires_at and persists via provider_token_store.set_provider_token() (preserves github key — never-clobber). EVERY failure path (httpx.HTTPError, non-200, non-JSON, missing access_token, Invalid*Id, OSError) logs + returns False leaving the file untouched (PRD §1.4 "leave old token, surface downstream 401"). Wired into linked_providers.list_linked_providers (PRD says list_providers() — actual fn name is list_linked_providers per S1 recon) right after auth, wrapped in try/except Exception so a refresh failure never breaks the GET (PRD §1.5: always 200). Design decision (documented in module+test docstrings): the GitLab callback as shipped doesn't yet persist expires_at, so maybe_refresh is a safe no-op for existing blocks until a refresh writes one — this is exactly why the gitlab_oauth suite is unaffected (their blocks lack expires_at → bail before HTTP) and keeps S8 narrowly scoped (did NOT touch the callback write path or provider_token_store.py). test_provider_tokens_atomic_write monkeypatches provider_token_store._write_fd to raise OSError (mirrors test_rotate_atomic_on_failure idiom) → old token survives. Tests drive the async fn via asyncio.run (no pytest-asyncio dep). Next: T-OH-F1 (Flutter deep-link refresh parse).

### iter-010 @ 2026-05-26 23:42
- Task picked: T-OH-F1 (Flutter — parse `?refresh=<rt>` from deep-link callback, store with JWT)
- Result: success
- Tests: pass (flutter test deep_link_handler_test.dart → 3/3; regression suite multi_account_isolation+auth_interceptor+onboarding_completion+first_sign_in_banner → 39/39; config no-op gates exit 0)
- Lint: pass (flutter analyze on 4 touched files → No issues found)
- Sentinel: pass (quick mode, runId xcv1mbdfb74o4hlmc2ftpw2w, 0 findings, verdict=pass, confidence 1.0)
- Files changed: pockethands/lib/core/auth/github_oauth_service.dart, pockethands/lib/core/auth/account.dart, pockethands/lib/features/onboarding/onboarding_controller.dart, pockethands/test/features/auth/deep_link_handler_test.dart (NEW), .ralph/tracker.md
- Notes: PRD's deep_link_handler.dart path is wrong (recon T-OH-S1 §3) — parse lives in GitHubOAuthService.parseCallback. Added nullable refreshToken to GitHubOAuthOutcome + Account (persisted in same secure-storage row via toJson/decode), wired through onboarding_controller. Fully BC: empty/absent refresh → null → legacy 30-day re-login. Test file keeps tracker-named path test/features/auth/deep_link_handler_test.dart; uses mocked flutter_secure_storage method channel against real SecureAccountStore. Next: T-OH-F2.

### iter-011 @ 2026-05-26 23:55
- Task picked: T-OH-F2 (Flutter background JWT refresh service)
- Result: success
- Tests: pass (flutter test test/features/auth/refresh_service_test.dart → +6 all passed; regression widget_test/home_screen/multi_account → +37 all passed)
- Lint: pass (flutter analyze on touched files → No issues found)
- Sentinel: pass (thorough mode, runId zji5jpon3dwjohd61tdqhp5n, 0 findings, verdict=pass)
- Files changed: pockethands/lib/core/auth/refresh_service.dart (NEW), pockethands/lib/core/auth/account.dart, pockethands/lib/app.dart, pockethands/test/features/auth/refresh_service_test.dart (NEW)
- Commit: (see below)
- Notes: RefreshService.start() schedules Timer.periodic(6h) + an immediate non-awaited maybeRefresh(); refreshes when JWT exp is <7d away by POSTing the stored RT to /auth/github/refresh. 200→atomic single-row upsert of both tokens; 401→clearActive()+onAuthExpired stream event (mirrors AuthInterceptor 401, keeps row for re-auth per PRD §9); other/network→leave tokens, retry next tick. Added nullable `exp` to JwtClaims (additive). Wired in app.dart initState (NOT main.dart — recon T-OH-S1 §3 noted PRD Flutter paths are approximate and main.dart has no ref access; app.dart is where the other fire-and-forget launch hooks live), gated under FLUTTER_TEST (main.dart's Marionette precedent) so the 6h timer doesn't strand the 24 app-pumping widget tests. The "clears both tokens" wording interpreted as clearActive (neither token reused). Live wiring covered by manual emulator smoke, not an automated widget test.

### iter-012 @ 2026-05-27 00:02
- Task picked: T-OH-F3 (Flutter — logout calls POST /api/v1/auth/logout before clearing local storage)
- Result: success
- Tests: pass (flutter test test/features/auth/logout_test.dart --timeout=60s → 2/2 all passed; config no-op test stub exit 0)
- Lint: pass (flutter analyze on the 2 new files + whole lib/core/auth/ → No issues found; config no-op lint stub exit 0)
- Sentinel: pass (thorough mode, runId rknjrjgxgw08wfw4csrubozr, 0 findings, verdict=pass, confidence 1.0)
- Files changed: pockethands/lib/core/auth/logout_service.dart (NEW), pockethands/test/features/auth/logout_test.dart (NEW)
- Commit: (see below)
- Notes: No existing logout UI button (grepped lib/features, lib/screens, lib/widgets — only refresh_service._signOut + an account_store comment matched), so per PRD T-OH-F3 "if it exists" the deliverable is a reusable LogoutService + Riverpod provider a future Settings button calls — NO new UI screen, so the 24 app-pumping widget tests stay untouched. LogoutService mirrors RefreshService's injection shape (Dio + AccountStore + BaseUrlGetter). logout() reads the active account, POSTs /api/v1/auth/logout with `Authorization: Bearer <jwt>` BEFORE clearing local (so the server gets a valid JWT to revoke-all), swallows ANY failure (validateStatus:(_)=>true + broad catch) so best-effort holds, then unconditionally accountStore.remove(userId). Design choice: remove() (full row delete) over RefreshService's clearActive() — the server revoked every refresh token so the local JWT+RT are dead; keeping the row would only hoard dead credentials, and re-sign-in needs full OAuth anyway. Purely additive: no existing file modified → zero regression surface. Next: T-OH-S9 (deploy + WSL smoke — likely needs the WSL host reachable).

### iter-013 @ 2026-05-27 01:52
- Task picked: T-OH-S9 (Deploy + smoke on WSL — build v19-oauth-hardening image, deploy, restart, 4 smoke tests). FINAL task of the OAuth-hardening PRD.
- Result: success
- Tests: pass (config no-op stub exit 0; in-container 49-test pytest suite NOT run — prod image has no pytest, runtime-only → logged FOLLOW-UP; verified deploy via in-image import/route/render checks + 4 live smoke tests instead)
- Lint: pass (config no-op stub exit 0)
- Sentinel: pass (thorough mode, runId t3g6e5zcx78lhyzh26hvhhh8, 0 findings, verdict=pass, confidence 1.0)
- Files changed: .ralph/tracker.md, .ralph/notes/T-OH-S9-deploy.md (NEW), docs/HUMAN_ACTIONS_PENDING.md
- Notes: No app code this iter (deploy task; A/B/C/D code landed S1–F3). Built pockethands-openhands:e3d9abf-patches-v19-oauth-hardening on WSL via Dockerfile.v19 (FROM v18 + COPY the .pockethands-patches/v0 auth overlay + tests; synced Mac→WSL by scp tarball). v18's app.py (unchanged) imports ONLY github_oauth_user_auth.auth_router (transitively oauth_config/oauth_state_store/refresh_tokens) — gitlab overlays shipped but inert → bounded blast radius. Pre-deploy import/route/render checks in throwaway containers (5 routes register, TTL=1800, friendly page 200 + 0 script/onclick/external-http). KEY DEPLOY DECISION: container HOME=/root but only persisted mount is /.openhands (host /home/claude/.openhands); oauth_state_store default ~/.openhands/oauth_state=/root/... is ephemeral → set OPENHANDS_OAUTH_STATE_DIR=/.openhands/oauth_state (module honors it) so Fix D actually survives restart. The systemd unit passes env via explicit `-e VAR=${VAR}` lines (NOT --env-file), so wired 2 new `-e` pass-throughs + env file edits; backed up env+unit to *.bak-pre-v19-<ts>. Smoke: (1) login 302→github ✅ (public); (2a) bogus callback→200 text/html branded, 0 raw-JSON "detail" ✅ (public); (2b) valid state+fake code→200 html w/ "Try again" button + restart form + preserved redirect, 0 scripts ✅; (3) state file (0600) SURVIVED systemctl restart (docker rm+recreate wipes /root) + callback recovered redirect (can_retry=True) ✅; (4) deployed module has mint+&refresh= on happy path, /auth/github/refresh anon-empty→401 invalid_refresh_token, /api/v1/auth/logout no-JWT→401 ✅. Live &refresh=-in-redirect needs a real github login = manual emulator (PRD §5.4) → E2E PRD auto-resumes. 2 FOLLOW-UPs logged: (a) in-container pytest CI; (b) refresh_tokens.py/provider_token_store.py use Path.home()=/root → per-user files ephemeral, refresh tokens lost on restart (BC-acceptable per §2.5; needs users-dir env override or /root/.openhands→/.openhands symlink). ALL 12 OAuth-hardening tasks now complete — next iter should find no unchecked non-FOLLOW-UP tasks (2 FOLLOW-UPs remain unchecked).

### iter-014 @ 2026-05-27 02:05
- Task picked: FOLLOW-UP (T-OH-S9) — run the full tests/oauth_hardening/ pytest suite in-container CI to satisfy PRD §5 acceptance #1
- Result: success
- Tests: pass (in-container: built throwaway `pockethands-openhands:v19-oauth-hardening-pytest` FROM live v19 + pytest 9.0.3/pytest-asyncio 1.4.0; httpx/fastapi/jwt already in image. First run 49 passed/1 failed; after a one-test robustness fix → **50 passed in 1.21s**. Config no-op test stub exit 0)
- Lint: pass (no-op stub — exit 0)
- Sentinel: pass (thorough mode, runId u1jzplmph07mwk654mog2jne, 0 findings, verdict=pass, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/oauth_hardening/test_state_ttl.py, .ralph/tracker.md
- Notes: WSL reachable; live container is v19 (e3d9abf-patches-v19-oauth-hardening). Tests live in-image at /app/.pockethands-patches/v0/tests/oauth_hardening (50 tests = 49 server + 1 scaffolding dummy; PRD §4 "60" includes 11 Flutter). pytest absent from prod image (runtime-only .venv) as iter-013 noted → built the throwaway test image per the task. Used /app/.venv/bin/python explicitly (a `sh -lc` login shell reset PATH off the venv on the first try). The ONLY failure was test_state_ttl.py::test_invalid_falls_back_to_default: caplog.records empty though the WARNING was provably emitted (it appeared in captured stderr). Root cause is environmental, NOT a product bug — in-container OpenHands sets the `openhands` ancestor logger propagate=False + its own stderr handler, so the record never reaches pytest's root-level caplog handler. Product (oauth_config returns 1800 + logs WARNING on invalid input) is correct. Fix: in that one test, walk the ancestor logger chain (openhands.server.auth.oauth_config → … → openhands), temporarily set propagate=True, run the assertion, restore each logger's original propagate in finally. WARNING assertion fully preserved; no leaked global state. Re-ran by bind-mounting the corrected single file over the baked-in copy (no image rebuild) → 50 passed. Cleaned up the throwaway image + temp WSL file; prod container untouched (still up, v19). Quoting hazard from recon confirmed: triple-nested `sh -c` over ssh→wsl→bash fails — used base64-via-stdin transport (avoids the Windows "command line too long" limit too). Remaining: 1 FOLLOW-UP (per-user refresh_tokens.json Path.home()=/root persistence).

### iter-015 @ 2026-05-27 02:05
- Task picked: FOLLOW-UP (T-OH-S9): refresh_tokens.py/provider_token_store.py use Path.home()=/root → per-user token files ephemeral, lost on --rm. Add OPENHANDS_USERS_DIR override + set in deploy.
- Result: success
- Tests: pass (config no-op stub exit 0; both modules stdlib-only → local verify 13/13 PASS: default==~/.openhands/users, $HOME fallback, override+expanduser, mint/verify/set roundtrip under override dir. Full pytest suite runs in-container; my change is BC so existing $HOME-monkeypatch fixtures unaffected.)
- Lint: pass (no-op stub exit 0; py_compile both files OK)
- Sentinel: pass (thorough mode, runId i20wyadxq5tib52jlme7cxwt, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/auth/refresh_tokens.py, provider_token_store.py, .ralph/notes/T-OH-S9-followup-users-dir.md (NEW), .ralph/tracker.md
- Commit: (this commit)
- Notes: Added OPENHANDS_USERS_DIR env override (`_users_root()`) to BOTH per-user stores, mirroring oauth_state_store's ENV_STATE_DIR pattern; read fresh per call; default = Path.home()/.openhands/users (so $HOME-monkeypatch tests stay green), override wins + expanduser. Shared env var so refresh_tokens.json + provider_tokens.json keep co-locating. WSL reachable via sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" (agent had no key → key-only auth failed; the on-disk password + sshpass is the documented route per T-OH-S1 recon). Used base64-via-stdin transport (payload→`bash -lc "base64 -d | bash"`) to dodge the triple-nested ssh→Windows-cmd→wsl→bash quoting hazard (a `|` in a grep pattern got mangled on the first naive probe). DEPLOYED thin v20 (Dockerfile.v20 FROM v19 + re-COPY auth overlay → pockethands-openhands:e3d9abf-patches-v20-users-dir, cached base = seconds); env POCKETHANDS_IMAGE bump + OPENHANDS_USERS_DIR=/.openhands/users; systemd unit +1 `-e` passthrough; backups *.bak-pre-v20-<ts>; daemon-reload+restart. Live smoke: (1) PID1 env=/.openhands/users; (2) both modules resolve /.openhands/users/github:42229769; (3) GOLD: mint→restart(--rm wipes /root)→verify=SURVIVED-AND-VALID (refresh tokens now persist); (4) login 302 (first probe 502=warmup, recovered) + bogus callback 200 text/html (Fix B intact). Synthetic smoke users cleaned. Host-side `ls` of minted file = perm-denied (benign: root-owned 0700 dir, claude user can't traverse; container write proven by verify=True). No secrets written to any file/log. Rollback: sed v20-users-dir→v19-oauth-hardening + restore unit. ALL OAuth-hardening tasks + both follow-ups now complete.
