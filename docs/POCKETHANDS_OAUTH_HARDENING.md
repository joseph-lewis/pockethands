# PocketHands — OAuth Hardening Plan

> **Status:** Draft for Ralph (queued 2026-05-26).
> **Scope:** Make the existing GitHub OAuth flow robust against realistic delays (2FA emails, device verification, container restarts) and ergonomic for end users. Today the flow has four bugs that compound: a 10-minute server-side `state` TTL too short for typical 2FA round-trips; a raw `{"detail":"Expired state"}` JSON page (no retry path) when state DOES expire; no refresh-token support (forces full re-auth every 30 days); and the in-memory `_state_store` dict that loses every in-flight login on container restart. All four ship in this PRD as bounded, tested fixes.
> **Origin:** The E2E QA sweep PRD (`POCKETHANDS_E2E_QA_SWEEP_MAC.md`) hit the "Expired state" page at T2.d on 2026-05-26 after the human took ~35 min to complete GitHub Device Verification (email-delivered 2FA code). That PRD is paused with status `pending`; it auto-resumes once this PRD ships, and T2.d will then exercise the hardened flow end-to-end.
> **Out of scope:**
>   - GitLab OAuth (already shipped via `POCKETHANDS_GITLAB_OAUTH_PLAN.md` — the linking flow uses an HMAC-signed cookie, not the in-memory `_state_store`, so it's unaffected by this PRD's Fix A/B/D. Fix C — refresh tokens — applies symmetrically and IS in scope for the GitLab provider, see §1.4).
>   - Changing OAuth provider semantics (still GitHub OAuth Apps, not GitHub Apps; still authorization-code flow).
>   - Multi-instance OpenHands deployments (single-instance WSL deploy assumption stays; Fix D persistence uses a file on disk, not Redis).
>   - Account-deletion / token-revocation UX (separate PRD).
>   - Server-side rate-limiting of `/auth/github/login` (separate concern; Tailscale-only access today).
> **Working directory for all patches:** `.pockethands-patches/v0/openhands/server/auth/` on the Mac repo (per AGENTS.md rule 1 — NEVER edit live `/openhands/...` Python on Mac. All changes land as overlay patches that the WSL rebuild flow applies).
> **Test directory:** `.pockethands-patches/v0/tests/oauth_hardening/` (new) — pytest unit tests live next to the patches, get copied into the OpenHands container during the rebuild flow, and run as part of CI there.
> **Flutter test directory:** `pockethands/test/features/auth/` (additions only — do not break existing tests).

---

## §0 — What "done" looks like

When this PRD is fully merged + the WSL rebuild has been run:

1. **Fix A (longer state TTL):** A user can start a GitHub login, get redirected to GitHub, complete a 2FA email round-trip taking up to **30 minutes**, and successfully complete the callback. The TTL is env-var-overridable (`OPENHANDS_OAUTH_STATE_TTL_SECONDS`, default `1800`).
2. **Fix B (friendly retry page):** If state DOES expire (or is missing / tampered), the callback renders a **branded HTML page** (not raw JSON) with the user's `redirect` preserved in a form, a "Try again" button that hits `GET /auth/github/restart?redirect=<original>`, and a clear explanation of what happened. The button mints fresh state and 302s straight back into `/auth/github/login?redirect=<original>` — single click recovery.
3. **Fix C (refresh tokens):** The minted JWT is now **paired with a refresh token** at login. The Flutter app silently refreshes its access JWT in the background before expiry; the user never sees a re-login screen for the lifetime of the refresh token (90 days, sliding-window). Refresh tokens are stored server-side per-user (so revocation works) at `~/.openhands/users/<user_id>/refresh_tokens.json`.
4. **Fix D (persisted state store):** The `_state_store` dict is replaced by a tiny file-backed store at `~/.openhands/oauth_state/` (one file per state token, named `<state>.json`, mode `0600`). Container restarts no longer kill in-flight logins. Stale files are GC'd lazily on each `/auth/github/login`.

This PRD does NOT require Ralph to have any new credentials. The existing `GITHUB_OAUTH_CLIENT_ID` / `_SECRET` already in `~/openhands-app.env` are sufficient. The implementation must be testable with mocked HTTP responses; the actual `client_id` is dropped onto the WSL host already.

### §0.1 — The bug-trace that motivated this PRD

A human resolution note in `.ralph/questions/answered/Q-20260526T092824Z-iter15-T2d-github-device-verification.md` records the live failure. Reproduction (2026-05-26 21:14–21:49 NZST):

```
1. Iter-13 ran `adb` to open https://oh.jeltechsolutions.com/auth/github/login?redirect=oh://auth/callback
2. Server minted state S = csprng.token_urlsafe(32) at t=0, stored in _state_store with expiry t+600
3. 302 → github.com/login/oauth/authorize?...&state=S
4. Iter-14 typed username + password via `adb shell input text`
5. GitHub presented "Device Verification" — emailed code to j****@gmail.com (expires t+540s on GitHub side)
6. Iter-15 raised user_blocking question Q-20260526T092824Z; loop halted
7. Human read the email at t+2100s (~35 min later)
8. Human typed code into the Custom Tab + tapped Verify
9. GitHub validated 2FA → 302 to oh.jeltechsolutions.com/auth/github/callback?code=...&state=S
10. Server: _state_store.pop(state, None) returned the entry (state hadn't been GC'd yet because the lazy GC runs only on /login, not on /callback) → but expires_at < time.time() → raise HTTPException(400, "Expired state")
11. Chrome rendered the raw JSON `{"detail":"Expired state"}` — dead end, no recovery path
```

This is a recurring real-world UX failure: 2FA delivery latency + human attention switching means 10 minutes is not enough headroom. The Fix A bump to 30 min covers the realistic worst case (typical email <5 min + human attention ~10 min = ~15 min; 30 min is 2× that).

### §0.2 — Why the existing `state_cookie.py` (GitLab) is not affected

The GitLab linking flow uses `.pockethands-patches/v0/openhands/server/auth/state_cookie.py` — an HMAC-signed cookie that is verified statelessly. It has its own TTL (also 600s per the GitLab PRD §2.4). The GitLab cookie's expiry IS bumped to 30 min in this PRD (mirror change in §3.B) but the storage model is unchanged.

The GitHub flow uses an entirely different mechanism: an in-process dict `_state_store` in `github_oauth_user_auth.py`. That dict is what this PRD replaces (Fix D) and lengthens (Fix A).

---

## §1 — Contract (set in stone)

### 1.1 — State TTL (Fix A)

- **Config:** New env var `OPENHANDS_OAUTH_STATE_TTL_SECONDS`. Default: `1800` (30 min). Range: 60–7200 (1 min to 2 hours). Out-of-range values fall back to default with a log warning at boot.
- **Applies to both GitHub and GitLab.** `github_oauth_user_auth.py::STATE_TTL_SECONDS` and `state_cookie.py::DEFAULT_TTL_SECONDS` BOTH read this env var at module-import time (lazily, with the same fallback semantics).
- **Backwards-compatible default change:** today's default is 600. The bump to 1800 is a deliberate UX choice; documented in `README.md` and called out in the deploy runbook.
- **No env var present:** behavior is exactly today's-default-times-3 (30 min instead of 10). Any deployment that wanted to KEEP 10 min can set `OPENHANDS_OAUTH_STATE_TTL_SECONDS=600` explicitly.

### 1.2 — Friendly retry surface (Fix B)

| Method | Path | Auth | Purpose |
|---|---|---|---|
| `GET` | `/auth/github/callback?code=&state=` | none (browser redirect) | UNCHANGED happy path. On **any** error path (state missing / state expired / code missing / GitHub token exchange fails / user not allow-listed) — render a **branded HTML page** (NOT raw JSON) with: a clear error summary in human language; the original `redirect` value preserved in a hidden form field; a single primary "Try again" button that POSTs to `/auth/github/restart`. Status code: `200` (so the browser doesn't add its own "site can't be reached" overlay over our friendly UI). |
| `POST` | `/auth/github/restart` | none (form post from the error page) | Reads the `redirect` form field; 302s straight to `/auth/github/login?redirect=<redirect>`. Idempotent. The `redirect` value MUST go through `_validate_redirect()` — if validation fails, render the same friendly error page WITHOUT the retry button and an "ask the app to retry" message. |

- **HTML template:** lives at `.pockethands-patches/v0/openhands/server/auth/templates/oauth_error.html`. Inline CSS only (no external dependencies). Renders in any user-agent (including the in-app Custom Tab). Single `<form>` element; no JavaScript required. Contains the PocketHands logo (inline SVG; we already ship one in `pockethands/assets/`).
- **Why POST not GET for restart:** preserves the `redirect` value without putting it in the URL bar (so it doesn't get cached / logged / shared). The hidden form field is server-side-validated identically to a query param. The restart endpoint MUST set `Cache-Control: no-store`.

### 1.3 — Refresh tokens (Fix C)

| Method | Path | Auth | Purpose |
|---|---|---|---|
| `POST` | `/auth/github/refresh` | none (refresh-token in body) | Body: `{"refresh_token": "<rt>"}`. Validates the refresh token against the user's `~/.openhands/users/<user_id>/refresh_tokens.json`; if valid and not revoked, rotates it (issues a new refresh token + invalidates the old one) and mints a new access JWT. Returns `{"access_token": "<jwt>", "refresh_token": "<new_rt>", "expires_in": 2592000}`. Failure (invalid / expired / revoked / user not found) → `401 {"error": "invalid_refresh_token"}`. |
| `POST` | `/api/v1/auth/logout` | Bearer JWT | Revokes ALL of the calling user's refresh tokens (so any other device they were signed in on must re-OAuth). 204. |

- **Refresh token storage:** `~/.openhands/users/<user_id>/refresh_tokens.json`, mode `0600`, owner `claude:claude`. Schema:
  ```json
  {
    "tokens": [
      {"jti": "<random-uuid4>", "issued_at": 1779999999, "expires_at": 1787775999, "last_used_at": 1779999999, "user_agent": "<from POST header>", "ip": "<from POST header>"}
    ]
  }
  ```
  The refresh-token wire value is `<jti>.<hmac>` where `hmac = HMAC-SHA256(OPENHANDS_JWT_SECRET, jti).hex()[:32]`. Storing only the `jti` on disk means a leaked file does NOT let an attacker forge refresh tokens (they still need the HMAC secret). Sliding window: TTL is 90 days from `issued_at`, but `last_used_at` extends the effective expiry on each rotation up to a hard cap of 365 days from `issued_at`.
- **Rotation invariant:** every successful `/auth/github/refresh` MUST atomically (a) generate a new `jti`, (b) append the new entry, (c) remove the old entry, (d) `fsync` before returning. If the file write fails, the response MUST be `503` and the OLD refresh token MUST still be valid (no half-revocation).
- **Flutter integration:** `pockethands/lib/features/auth/auth_service.dart` (or wherever `JwtStore` lives — Ralph greps) gains a background `Timer.periodic(Duration(minutes: 60), ...)` that calls `/auth/github/refresh` when the access JWT is within 7 days of expiry. The new tokens are stored in the existing secure storage; the access JWT replaces the old one atomically. If refresh fails with 401, the app prompts the user to re-login (existing flow).
- **No refresh-token at login = backwards-compatible:** the current `/auth/github/callback` only returns `?token=<jwt>` in the redirect URL. Post-Fix C, the callback ALSO sets a JSON body fragment or a second query param for the refresh token: `?token=<jwt>&refresh=<rt>`. The Flutter app reads both. Older app builds (without refresh awareness) simply ignore the `refresh` param — they degrade to today's behavior (30-day re-login).

### 1.4 — Symmetric refresh-token support for GitLab

GitLab's linking flow (per `POCKETHANDS_GITLAB_OAUTH_PLAN.md`) currently stores the GitLab access token verbatim in `provider_tokens.json`. GitLab.com supports refresh tokens too. Fix C MUST also implement refresh for the stored GitLab token:

- The GitLab callback (`/auth/gitlab/link/callback`) already receives `refresh_token` from GitLab's token endpoint when the `gitlab.com` OAuth app is configured with the right grant types. Ralph adds a background refresher (NEW `openhands.server.auth.gitlab_refresher` module) that runs lazily before each upstream GitLab API call: if the stored access token is within 7 days of its TTL, attempt a refresh; if the refresh fails, leave the access token in place and let the upstream call surface a 401 (existing behavior).
- This is a SMALLER scope than Fix C for GitHub. GitHub OAuth Apps don't return refresh tokens in the access_token response by default; GitHub Apps (a different product) do. For our GitHub flow, the "refresh token" is a PocketHands-MINTED token (see §1.3), NOT a GitHub-issued one. For GitLab, we use GitLab's own refresh-token grant.

### 1.5 — Persisted state store (Fix D)

- **Storage:** `~/.openhands/oauth_state/` directory, mode `0700`, owner `claude:claude`. One file per state: `<state_token>.json`, mode `0600`. Schema:
  ```json
  {"redirect": "oh://auth/callback", "expires_at": 1779999999, "created_at": 1779998199}
  ```
- **Reads/writes:** atomic via `tempfile.NamedTemporaryFile` + `os.replace`. No file-locking required (UUIDs collide ~never; race between concurrent reads of the same state is irrelevant because we `pop` — see below).
- **Pop semantics:** the callback reads + `os.unlink` in one operation (rename to `/tmp/.oauth_state_consumed-<pid>-<uuid>` first to ensure exactly-once even under concurrent callback hits with the same state — second hit gets `FileNotFoundError` and is treated as "invalid or expired state" → friendly retry page). Acceptable to skip the rename if Ralph determines the OS guarantees atomic-unlink-or-fail (Linux `unlink(2)` does).
- **GC:** lazy on each `/auth/github/login` (the existing `_gc_states()` pattern); iterates the directory, `os.stat`s each file, deletes any whose `expires_at < now`. Wraps in `try/except` so a corrupt JSON or perms problem doesn't kill the login flow.
- **In-memory cache:** an LRU dict (size 256) on top of the file store, write-through. Optimizes the same-process hot path (a user's login → callback within seconds) without changing correctness — the LRU is invalidated on `pop` so the file remains the source of truth.

---

## §2 — Hard isolation invariants (don't break these)

1. **Per-user refresh tokens stay per-user.** `~/.openhands/users/github:42229769/refresh_tokens.json` MUST never be read or written under any other user's request. Test T-OH-S6 exercises this with two simulated users.
2. **State store directory is not user-namespaced** (it's at `~/.openhands/oauth_state/`) because the state token itself is the lookup key and isn't bound to a user_id until AFTER the callback resolves. This is acceptable — the state token is high-entropy (csprng 32 bytes) and the file content reveals only the `redirect` URL (which the user picked themselves) and an expiry timestamp. Test T-OH-S8 confirms no PII leaks here.
3. **No new env-required secrets.** All four fixes reuse `OPENHANDS_JWT_SECRET` (HMAC for refresh tokens) and the existing `GITHUB_OAUTH_*` vars. Adding a new secret would expand the deploy surface — explicitly disallowed.
4. **No new endpoints under `/api/v1/`** except `/api/v1/auth/logout` (which fits the existing `/api/v1/auth/...` namespace; see GitLab PRD §1.2). All new public-facing OAuth endpoints stay at the app root under `/auth/github/` for symmetry with the existing endpoints.
5. **The `oh://auth/callback` deep-link contract is backwards-compatible.** Old app builds (no refresh-token support) read `?token=<jwt>` and ignore `?refresh=<rt>`. New app builds read both. The Flutter team does NOT need to coordinate a synchronized release.
6. **Friendly HTML error page MUST work in the in-app Chrome Custom Tab.** No JavaScript dependencies, no external CSS/font requests (so first paint is instant even on a slow link), no iframes. Tested manually on emulator + listed in §5 acceptance.

---

## §3 — Implementation tasks (Ralph order-of-operations)

> **Convention:** task IDs use `T-OH-S<N>` (Server) or `T-OH-F<N>` (Flutter). Numbered in the order Ralph should ship them — each task is independently mergeable and leaves the system in a working state. Sentinel-review every server task on `thorough`; Flutter tasks on `quick` unless they touch auth-state code.

### T-OH-S1 — Reconnaissance (~10 min, no code)

- Read the live `/app/openhands/server/auth/github_oauth_user_auth.py` on WSL (via `docker exec`). Confirm the line numbers / function bodies match `.pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py` on Mac. **If they differ:** the Mac patch is stale → Ralph copies WSL → Mac, commits, and uses the WSL version as the base. The OAuth patch was last touched by a hot-fix on 2026-05-26 (see `HUMAN_ACTIONS_PENDING.md`); double-check the include is there.
- Read upstream OpenHands' `openhands/integrations/utils.py` to confirm `provider_tokens.json` schema is unchanged since the GitLab PRD (Fix C extends the per-user dir with `refresh_tokens.json`, NOT `provider_tokens.json`; verify there's no naming collision).
- `grep -r "JwtStore\|access_token\|secure_storage" pockethands/lib/features/auth/` to find the Flutter side of the JWT plumbing (for Fix C wiring later).
- Write findings to `.ralph/notes/T-OH-S1-recon.md`.

### T-OH-S2 — Test scaffolding (~20 min)

- Create `.pockethands-patches/v0/tests/oauth_hardening/__init__.py`, `conftest.py`, and a `README.md` that documents how to run the suite locally (`pytest -xvs tests/oauth_hardening/` inside the container).
- `conftest.py` fixtures:
  - `monkeypatch_env(monkeypatch, **kwargs)` — sets the OAuth env vars to known-good test values.
  - `state_store_dir(tmp_path)` — points the file-backed state store at a temp dir (env var `OPENHANDS_OAUTH_STATE_DIR`, default `~/.openhands/oauth_state/`).
  - `mock_github_token_endpoint(httpx_mock)` — canned successful + failing responses.
  - `mock_github_user_endpoint(httpx_mock)` — same.
  - `frozen_time(monkeypatch)` — pins `time.time()` so TTL tests are deterministic.
- A single dummy test that asserts `True is True` — confirms the import path resolves inside the container.

### T-OH-S3 — Fix A: configurable state TTL (~30 min, ~80 LOC)

- New module `openhands/server/auth/oauth_config.py` — exposes `state_ttl_seconds() -> int` reading `OPENHANDS_OAUTH_STATE_TTL_SECONDS`. Validation: int parse; clamp to [60, 7200]; on parse error or out-of-range → log a `WARNING` and return 1800.
- Patch `github_oauth_user_auth.py::STATE_TTL_SECONDS` to call `oauth_config.state_ttl_seconds()` lazily (NOT at module-import time — env can change at restart). Specifically, in `github_login()` line 142, replace `time.time() + STATE_TTL_SECONDS` with `time.time() + oauth_config.state_ttl_seconds()`.
- Patch `state_cookie.py::DEFAULT_TTL_SECONDS` to similarly delegate (line 55).
- Tests in `tests/oauth_hardening/test_state_ttl.py`:
  - `test_default_ttl_is_1800()` — no env var → 1800.
  - `test_env_override()` — `OPENHANDS_OAUTH_STATE_TTL_SECONDS=300` → 300.
  - `test_clamp_low()` → 60.
  - `test_clamp_high()` → 7200.
  - `test_invalid_falls_back_to_default()` — `OPENHANDS_OAUTH_STATE_TTL_SECONDS=banana` → 1800 + WARNING logged.
  - `test_github_login_uses_configured_ttl()` — start a login at `t=0`, advance frozen time to `t=1799`, callback should succeed; advance to `t=1801`, callback should hit the expired-state path.
- **Acceptance:** all 6 tests green; existing tests in `tests/gitlab_oauth/test_state_cookie.py` still green (Fix A is BC).
- **Commit:** `oauth-hardening: T-OH-S3 — configurable state TTL (default 30 min)`

### T-OH-S4 — Fix D: file-backed state store (~90 min, ~200 LOC)

- New module `openhands/server/auth/oauth_state_store.py` — exposes `put(state, redirect, expires_at)`, `pop(state) -> tuple[str, float] | None`, `gc() -> int`. File-per-state under `OPENHANDS_OAUTH_STATE_DIR` (default `~/.openhands/oauth_state/`). LRU cache size 256 on top, write-through.
- Patch `github_oauth_user_auth.py::_state_store` and `_gc_states()` to delegate to `oauth_state_store`.
- Tests in `tests/oauth_hardening/test_state_store.py`:
  - `test_put_pop_roundtrip()`
  - `test_pop_missing_returns_none()`
  - `test_pop_is_destructive()` — `pop` twice = second returns None.
  - `test_gc_removes_expired()`
  - `test_gc_skips_corrupt_files()` — write a `.json` with garbage; GC should log + skip, not crash.
  - `test_persists_across_process_restart()` — put, simulate restart by re-instantiating the module, pop should succeed.
  - `test_directory_is_0700()`
  - `test_file_is_0600()`
  - `test_concurrent_pop_race()` — two threads pop same state, exactly one wins, other gets None.
  - `test_lru_cache_invalidated_on_pop()`
- **Acceptance:** all 10 tests green; manual smoke test on WSL — start a login, `systemctl restart openhands-app`, complete callback within new TTL window, should succeed.
- **Commit:** `oauth-hardening: T-OH-S4 — file-backed state store survives restarts`

### T-OH-S5 — Fix B: friendly retry surface (~120 min, ~250 LOC)

- New template `openhands/server/auth/templates/oauth_error.html`. Use `fastapi.templating.Jinja2Templates` (already a transitive dep via Starlette). Inline SVG logo (extract from `pockethands/assets/icon/icon.png` → convert to SVG → paste inline, or use a placeholder text logo "PocketHands" if SVG conversion is non-trivial — Ralph picks).
- Patch `github_oauth_user_auth.py::github_callback()` to wrap the entire body in a `try/except` that catches `HTTPException(400)` AND `HTTPException(502)` (token-exchange and `/user` failures) and renders the template instead of raising. The template gets passed `{"error_summary": "...", "redirect": "...", "can_retry": True/False}`.
- New endpoint `/auth/github/restart` (POST) — reads `redirect` from form data, runs `_validate_redirect`, 302s to `/auth/github/login?redirect=<urlencoded>`. If `_validate_redirect` raises → render the same template with `can_retry=False` and an "ask the app to retry" message.
- Tests in `tests/oauth_hardening/test_friendly_retry.py`:
  - `test_callback_with_expired_state_renders_html()` — `Content-Type: text/html`, contains "Try again", contains the original redirect URL.
  - `test_callback_with_missing_state_renders_html()`
  - `test_callback_with_invalid_state_renders_html()`
  - `test_callback_with_github_token_exchange_failure_renders_html()`
  - `test_callback_with_user_not_allowlisted_renders_html()` — preserves today's allow-list rejection but in HTML wrapper.
  - `test_restart_validates_redirect()` — bad redirect scheme → friendly error page WITHOUT retry.
  - `test_restart_good_redirect_302s_to_login()` — valid → 302 to `/auth/github/login?redirect=<roundtripped>`.
  - `test_no_javascript_in_template()` — `<script>` tag count == 0.
  - `test_no_external_requests_in_template()` — no `http://` or `https://` URLs in the rendered HTML except for the form action.
  - `test_template_passes_csp_no_inline_handlers()` — no `onclick=` etc.
- **Acceptance:** all 10 tests green; manual smoke on WSL — force a state to expire, navigate to callback, see the friendly page, click retry, complete login successfully.
- **Commit:** `oauth-hardening: T-OH-S5 — friendly retry page on OAuth error`

### T-OH-S6 — Fix C part 1: refresh-token issuance + storage (~150 min, ~300 LOC)

- New module `openhands/server/auth/refresh_tokens.py`:
  - `mint(user_id: str, user_agent: str, ip: str) -> tuple[str, dict]` — generates a `jti` (uuid4), computes `<jti>.<hmac>`, persists to `~/.openhands/users/<user_id>/refresh_tokens.json`, returns the wire token + the stored entry.
  - `verify(wire_token: str) -> tuple[str, dict] | None` — splits on `.`, recomputes HMAC, compares constant-time. Returns `(user_id, entry)` if valid + not expired + not revoked, else `None`. Note: verify needs the user_id; we encode it OUT-OF-BAND in the wire token by prefixing `<user_id_b64>.<jti>.<hmac>`. Document this choice; it's a deliberate trade-off so the server can look up the right file.
  - `rotate(old_wire_token: str, user_agent: str, ip: str) -> tuple[str, dict] | None` — atomic: verify + remove old + mint new + persist, all under a single open of the user's file.
  - `revoke_all(user_id: str) -> int` — empties the user's file. Returns the number of tokens revoked.
- Patch `github_oauth_user_auth.py::github_callback()` to mint a refresh token alongside the JWT and append `&refresh=<rt>` to the redirect URL.
- Tests in `tests/oauth_hardening/test_refresh_tokens.py`:
  - `test_mint_and_verify_roundtrip()`
  - `test_verify_rejects_tampered_hmac()`
  - `test_verify_rejects_expired()`
  - `test_verify_rejects_unknown_jti()` — known user_id, but jti not in their file.
  - `test_rotate_invalidates_old_token()`
  - `test_rotate_atomic_on_failure()` — simulate a disk-write failure mid-rotate; old token MUST still verify.
  - `test_revoke_all_empties_file()`
  - `test_per_user_isolation()` — user A's refresh token MUST NOT verify under user B's namespace.
  - `test_callback_returns_refresh_in_redirect()` — happy-path login → redirect URL contains both `token=` and `refresh=`.
  - `test_user_agent_and_ip_recorded()`
- **Acceptance:** all 10 tests green.
- **Commit:** `oauth-hardening: T-OH-S6 — refresh-token issuance + storage`

### T-OH-S7 — Fix C part 2: refresh + logout endpoints (~60 min, ~120 LOC)

- New routes in `github_oauth_user_auth.py::auth_router`:
  - `POST /auth/github/refresh` — body `{"refresh_token": "<rt>"}`. Verifies, rotates, returns `{"access_token": "<jwt>", "refresh_token": "<new_rt>", "expires_in": 2592000}`. Failure → `401 {"error": "invalid_refresh_token"}`.
  - `POST /api/v1/auth/logout` — requires Bearer JWT (use the existing dependency that the GitLab PRD added: `get_authenticated_user_id`). Calls `refresh_tokens.revoke_all(user_id)`. Returns 204.
- Tests in `tests/oauth_hardening/test_refresh_endpoint.py`:
  - `test_refresh_happy_path()`
  - `test_refresh_invalid_token_returns_401()`
  - `test_refresh_rotates_token()` — old token returns 401 after rotation.
  - `test_refresh_returns_new_jwt_with_correct_sub()`
  - `test_refresh_anonymous_no_jwt_required()` — no Bearer header needed.
  - `test_logout_requires_jwt()`
  - `test_logout_revokes_all_user_tokens()` — mint 3 RTs, logout, all 3 should now 401 on refresh.
  - `test_logout_other_users_unaffected()` — per-user-isolation.
- **Acceptance:** all 8 tests green.
- **Commit:** `oauth-hardening: T-OH-S7 — /auth/github/refresh + /api/v1/auth/logout`

### T-OH-S8 — Fix C part 3 (parallel): GitLab refresh-token plumbing (~75 min, ~150 LOC)

- New module `openhands/server/auth/gitlab_refresher.py` — `maybe_refresh(user_id: str) -> bool`. Reads `provider_tokens.json[user_id].gitlab`; if `expires_at - now < 7 days` AND `refresh_token` is present, POST to `https://gitlab.com/oauth/token` with grant `refresh_token`; on success, atomically update `provider_tokens.json`. On failure, leave provider_tokens unchanged + log + return `False`.
- Patch `linked_providers.py::list_providers()` (or whatever the existing route is — Ralph greps in T-OH-S1) to call `maybe_refresh()` before reading the GitLab token for the listing response. This means the user opening the Linked Providers screen lazily refreshes any nearly-expired GitLab token.
- Tests in `tests/oauth_hardening/test_gitlab_refresher.py`:
  - `test_no_refresh_when_token_fresh()`
  - `test_refresh_when_token_near_expiry()`
  - `test_refresh_failure_leaves_old_token_in_place()`
  - `test_refresh_no_refresh_token_in_file_is_noop()`
  - `test_provider_tokens_atomic_write()` — simulated mid-write crash leaves the OLD valid token.
- **Acceptance:** all 5 tests green; existing GitLab tests in `tests/gitlab_oauth/` still green.
- **Commit:** `oauth-hardening: T-OH-S8 — GitLab refresh-token background refresher`

### T-OH-F1 — Flutter: read refresh token from callback (~30 min, ~40 LOC)

- Patch the Flutter deep-link handler (`pockethands/lib/features/auth/deep_link_handler.dart` or similar — Ralph confirms via T-OH-S1 grep) to parse `?refresh=<rt>` from the `oh://auth/callback?...` URL alongside the existing `?token=<jwt>`. Store the refresh token in the same secure storage that holds the JWT.
- Tests in `pockethands/test/features/auth/deep_link_handler_test.dart`:
  - `test_parses_token_and_refresh_from_callback()`
  - `test_handles_missing_refresh_gracefully()` — old-server compatibility.
  - `test_refresh_token_stored_in_secure_storage()`
- **Acceptance:** `flutter test test/features/auth/` green.
- **Commit:** `oauth-hardening: T-OH-F1 — Flutter parses refresh token from deep-link callback`

### T-OH-F2 — Flutter: background refresh timer (~60 min, ~120 LOC)

- New service `pockethands/lib/features/auth/refresh_service.dart`. On app launch, schedule `Timer.periodic(Duration(hours: 6), _maybeRefresh)`. `_maybeRefresh` decodes the JWT, checks `exp - now < 7 days`; if so, POST to `/auth/github/refresh` with the stored refresh token. On 200, replace both tokens atomically in secure storage. On 401, clear both tokens and emit an "auth expired" stream event that the app's existing auth-state listener consumes (forcing the user to the login screen).
- Wire `refresh_service.dart` into `pockethands/lib/main.dart` (start it after the JWT is loaded but before the first authenticated network call). MUST NOT block app startup.
- Tests in `pockethands/test/features/auth/refresh_service_test.dart`:
  - `test_no_refresh_when_jwt_fresh()`
  - `test_refreshes_when_jwt_near_expiry()`
  - `test_replaces_tokens_atomically()`
  - `test_clears_tokens_on_401()`
  - `test_emits_auth_expired_event_on_401()`
  - `test_does_not_block_app_startup()` — simulate slow /refresh; app UI must paint within 500ms.
- **Acceptance:** `flutter test test/features/auth/refresh_service_test.dart` green; manual smoke on emulator — set device clock forward 25 days; relaunch app; observe network log shows `/auth/github/refresh` fires; JWT in secure storage replaced.
- **Commit:** `oauth-hardening: T-OH-F2 — Flutter background JWT refresh service`

### T-OH-F3 — Flutter: logout calls server (~20 min, ~30 LOC)

- Existing logout button (if it exists — Ralph greps) gains a call to `POST /api/v1/auth/logout` BEFORE clearing local storage. Best-effort: if the network call fails, still clear local storage (the user wanted to log out; server-side revocation is a defense-in-depth bonus).
- Tests:
  - `test_logout_calls_server_then_clears_local()`
  - `test_logout_clears_local_even_if_server_fails()`
- **Commit:** `oauth-hardening: T-OH-F3 — Flutter logout revokes server-side refresh tokens`

### T-OH-S9 — Deploy + smoke-test on WSL (~30 min, no code)

- Rebuild the OpenHands Docker image with the new patches: `cd /home/claude/openhands-build/current && ./build.sh <new-tag>` (or the existing script — Ralph reads). Tag it `pockethands-openhands:<sha>-patches-v19-oauth-hardening`.
- Update `~/openhands-app.env`: `POCKETHANDS_IMAGE=<new-tag>`. Optionally set `OPENHANDS_OAUTH_STATE_TTL_SECONDS=1800` (it's the new default, but being explicit in env makes the runbook self-documenting).
- `systemctl --user restart openhands-app`.
- Smoke tests (curl + manual):
  - `curl https://oh.jeltechsolutions.com/auth/github/login?redirect=oh://auth/callback -i` → 302 with `Location: https://github.com/login/oauth/authorize?...`
  - Force a state expiry: `curl 'https://oh.jeltechsolutions.com/auth/github/callback?code=fake&state=bogus' -i` → 200 with `Content-Type: text/html` and "Try again" in body.
  - Restart smoke: start a login, `systemctl restart`, callback within new TTL → should still succeed (the state file survives).
  - Refresh smoke: complete a full login on the emulator, decode the JWT, confirm both `token` AND `refresh` came back in the redirect URL.
- **Acceptance:** all smoke tests pass. Commit a brief deploy note to `docs/HUMAN_ACTIONS_PENDING.md` ONLY if anything human needs to be done (probably nothing).
- **Commit:** `oauth-hardening: T-OH-S9 — deploy v19 + smoke pass`

---

## §4 — Test plan summary

| Layer | Suite | Count | Where |
|---|---|---|---|
| Server | `tests/oauth_hardening/test_state_ttl.py` | 6 | T-OH-S3 |
| Server | `tests/oauth_hardening/test_state_store.py` | 10 | T-OH-S4 |
| Server | `tests/oauth_hardening/test_friendly_retry.py` | 10 | T-OH-S5 |
| Server | `tests/oauth_hardening/test_refresh_tokens.py` | 10 | T-OH-S6 |
| Server | `tests/oauth_hardening/test_refresh_endpoint.py` | 8 | T-OH-S7 |
| Server | `tests/oauth_hardening/test_gitlab_refresher.py` | 5 | T-OH-S8 |
| Flutter | `test/features/auth/deep_link_handler_test.dart` | 3 | T-OH-F1 |
| Flutter | `test/features/auth/refresh_service_test.dart` | 6 | T-OH-F2 |
| Flutter | `test/features/auth/logout_test.dart` | 2 | T-OH-F3 |
| **Total** | | **60** | |

All existing tests in `tests/gitlab_oauth/` and any existing tests touching the OAuth flow MUST still pass. CI greenness gates the merge of each task — Ralph does NOT advance to the next task until the previous task's tests green.

---

## §5 — Acceptance / sign-off

Ralph signals "done" when ALL of the following are true:

1. All 60 tests (§4) green in CI inside the container.
2. The §3 T-OH-S9 smoke tests all pass on the live WSL host.
3. `docker exec openhands-app curl -sI 'https://oh.jeltechsolutions.com/auth/github/callback?code=x&state=y'` returns `200 text/html` (NOT `400 application/json`).
4. The PocketHands Flutter app on emulator-5554 can complete a full GitHub OAuth login flow with the 30-min TTL, AND the `?refresh=<rt>` query param appears in the network log of the deep-link receiver.
5. Sentinel passes on every task commit (mode: `thorough` for server tasks, `quick` for Flutter unless touching `refresh_service.dart`).
6. The `.ralph/state.json` for the parent E2E PRD (`POCKETHANDS_E2E_QA_SWEEP_MAC.md`) is unchanged — that PRD is parked, will auto-resume after this one ships, and its T2.d task will then exercise the hardened flow.

---

## §6 — Operator unblock (post-Ralph)

After Ralph signals "done":

1. **Nothing — Ralph already deployed it.** §3 T-OH-S9 includes the rebuild + restart + smoke. Joseph only needs to verify the next emulator OAuth attempt (which will happen automatically when the E2E PRD resumes).
2. **If something breaks:** rollback is `cd ~/openhands-app && sed -i 's/v19-oauth-hardening/v18-oauth-fix/' openhands-app.env && systemctl --user restart openhands-app`. v18 is the last known-good image (from the 2026-05-26 OAuth fix).

---

## §7 — Risks & mitigations

| Risk | Likelihood | Mitigation |
|---|---|---|
| Friendly HTML page breaks in Chrome Custom Tab | Low | Test T-OH-S5 `test_no_javascript_in_template` + manual smoke in §3 T-OH-S9 + the page is plain HTML + inline SVG, no exotic features. |
| Refresh-token rotation race causes double-revocation | Low | Atomic file writes via `tempfile + os.replace`; test T-OH-S6 `test_rotate_atomic_on_failure` simulates the failure mode. |
| Disk-backed state store fills up if GC fails | Low | GC runs on every `/auth/github/login`; even unattended, each entry is <500 bytes; 100k stale entries = 50 MB. Monitor via existing host-diagnostics `df_h`. |
| OPENHANDS_OAUTH_STATE_TTL_SECONDS misconfigured (e.g. set to 0) | Low | Clamped to [60, 7200] in `oauth_config.py`; test T-OH-S3 covers. |
| Refresh-token leak from disk = forever-access | Medium | HMAC over jti means file content alone is not enough — need OPENHANDS_JWT_SECRET too. `revoke_all` via logout endpoint exists. Future: add a "revoke all" admin endpoint (out of scope here). |
| Flutter background refresh hammers /refresh on flaky network | Low | Timer fires every 6h not every minute; on 401 the app gives up and prompts re-login (it does NOT loop). |
| GitLab refresh fails silently and user wonders why repos disappeared | Medium | T-OH-S8 logs the failure at WARNING level; the GitLab call that fails downstream surfaces 401 to the Flutter app which can show a "re-link GitLab" toast (existing UX). |

---

## §8 — References

- `~/.cursor/skills/ralph/prompts/loop_body.md` §13 — scope-fence override mechanism (this PRD ITSELF is what the prior E2E run would have needed an override for; documenting that path here means Ralph won't hit it again).
- `docs/POCKETHANDS_GITLAB_OAUTH_PLAN.md` §2.4 — the existing state-cookie HMAC pattern Fix A also tweaks.
- `docs/POCKETHANDS_E2E_QA_SWEEP_MAC.md` — the parent PRD this one unblocks.
- `.ralph/questions/answered/Q-20260526T092824Z-iter15-T2d-github-device-verification.md` — the human-resolution note that motivated this PRD.
- WSL live source: `/app/openhands/server/auth/github_oauth_user_auth.py` lines 82, 161–166 — the exact lines Fix A and Fix B modify.
- AGENTS.md rules 1, 2, 3 — patch-overlay flow + secrets + isolation invariants.

---

**Ralph: when you finish this PRD, the E2E PRD (`POCKETHANDS_E2E_QA_SWEEP_MAC.md`) auto-resumes at T2.d. The hardened OAuth flow you just shipped is exactly what it needs to complete that task without a human-only 2FA halt.**
