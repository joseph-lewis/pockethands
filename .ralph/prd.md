# PocketHands — Optional GitLab Linking Plan

> **Status:** Draft for Ralph (queued 2026-05-25).
> **Scope:** Add optional GitLab account linking to PocketHands so a signed-in user (currently only GitHub OAuth) can ALSO link a GitLab account and see GitLab projects alongside their GitHub repos when starting a new conversation. The reverse direction (GitLab-as-primary, GitHub-as-link) is included — the two providers are symmetric — but GitHub remains the only **primary login** for v1 (see §1.4).
> **Out of scope:**
>   - Bitbucket / Forgejo / Azure DevOps (defer — leave provider abstraction extensible but ship GitHub + GitLab only).
>   - Self-hosted GitLab (`gitlab.<company>.com`) — `gitlab.com` only for v1; add a `POCKETHANDS_GITLAB_BASE_URL` env var stub so v2 can flip it on without a schema migration.
>   - GitLab webhooks / MCP catalog entries for GitLab — separate PRD.
>   - Changing the JWT `sub` shape. `sub` stays `github:<numeric-id>` for users who logged in via GitHub. GitLab is an *attached* identity, not a primary identity.
>   - Backfilling GitLab tokens for existing users (they re-link via the new Settings → Linked Providers screen on next app open).
> **Working directory for all patches:** `.pockethands-patches/v0/` on the Mac repo (per AGENTS.md rule 1 — NEVER edit live `/openhands/...` Python on Mac. New endpoints and services land as overlay patches that the WSL rebuild flow applies.)
> **Test directory:** `.pockethands-patches/v0/tests/gitlab_oauth/` (new) — pytest unit tests live next to the patches, get copied into the OpenHands container during the rebuild flow, and run as part of CI there.
> **Flutter test directory:** `pockethands/test/features/settings/linked_providers/` + `pockethands/test/features/projects/` (additions only — do not break existing tests).

---

## §0 — What "done" looks like

When this PRD is fully merged + the WSL rebuild has been run + the GitLab OAuth app has been registered in `gitlab.com` (the human will do that, see §6 below):

1. A user who is already signed in via GitHub OAuth can open **Settings → Linked Providers** in the Flutter app, tap "Link GitLab account", complete the GitLab OAuth flow in an in-app browser, and return to PocketHands with their GitLab token stored server-side under their existing `github:<id>` user namespace.
2. After linking, the "Start new conversation" repo picker shows **both** GitHub and GitLab repositories, each clearly badged with its provider (`github` / `gitlab`).
3. Selecting a GitLab repo and starting a conversation results in the agent operating against the GitLab repo correctly (clone, push, branch, MR) — relying on the upstream OpenHands `GitLabService` that's already in the codebase and which only needs a token in `provider_tokens.json` to function.
4. The same Settings → Linked Providers screen lets the user **unlink** GitLab, which deletes the token from disk and removes GitLab repos from the picker on next refresh.
5. The flow is symmetric: a future GitLab-primary login (not in v1 scope) would link GitHub the same way. For v1 the Settings screen also offers "Link another GitHub account" as a no-op stub (existing planned feature from AI2_OPENHANDS_FLUTTER_APP_BUILD_PLAN.md:653 — out of scope here, **do not implement**, but the screen layout must not preclude it).

This PRD does NOT require Ralph to have GitLab credentials. The implementation must be testable with mocked HTTP responses; the actual `client_id` / `client_secret` for `gitlab.com` is dropped onto the WSL host by Joseph in §6.

### §0.1 — Credentials are ALREADY wired up on WSL (2026-05-25, pre-Ralph)

Joseph has registered the GitLab OAuth application + provided the credentials. They are NOT in this repo (per AGENTS.md rule 2). Their on-host location is documented here so Ralph knows the env-loading path it must target:

| Where | Path | Notes |
|---|---|---|
| Mac (source of truth) | `~/.config/openhandapp/gitlab_oauth.env` (chmod 600) | Mirrors the existing `wsl_password` pattern. Not in any git repo. Re-pushable via `scp` if WSL is rebuilt. |
| WSL host | `/home/claude/.openhands/gitlab_oauth.env` (chmod 600, owner `claude:claude`) | Loaded by the systemd unit (see drop-in below). |
| systemd drop-in | `/etc/systemd/system/openhands-app.service.d/gitlab-oauth.conf` | Single directive: `[Service]\nEnvironmentFile=/home/claude/.openhands/gitlab_oauth.env`. `daemon-reload` already run; env vars will be loaded on next `systemctl restart openhands-app` (which the rebuild flow does anyway). |
| GitLab application | `gitlab.com/-/user_settings/applications` (under Joseph's account) | Redirect URI: `https://oh.jeltechsolutions.com/auth/gitlab/link/callback`. Scopes: `read_user read_api read_repository write_repository`. Application ID is non-sensitive (it's effectively public — see Joseph's pasted value). Secret is sensitive. |

**Ralph implication:** the `gitlab_oauth_config.py` module (T-GL-S3) reads the same four env-var names this file uses — `GITLAB_OAUTH_CLIENT_ID`, `GITLAB_OAUTH_CLIENT_SECRET`, `GITLAB_OAUTH_REDIRECT_URI`, `POCKETHANDS_GITLAB_BASE_URL`. When the OpenHands container starts after the rebuild, those vars will be in the systemd-injected environment. Ralph should NOT hardcode them, NOT commit them, NOT log them. Ralph SHOULD assert (in `test_gitlab_oauth_config.py`, T-GL-S13) that the module fails clean (`is_configured() == False`) when they are missing — to keep the unit-test environment portable.

**Operator unblock (§6) is therefore partially complete:** §6 steps 1 + 2 are done. After Ralph signals "done", Joseph only needs to run the rebuild flow (§6 step 3) and verify via the Flutter app (§6 steps 4-5).

### §0.2 — Confirmed upstream provider-tokens path (resolves the AGENTS.md vs AI2 PRD discrepancy)

Pre-Ralph reconnaissance on the live WSL host (2026-05-25) confirmed: the actual per-user state directory is **`~/.openhands/users/<user_id>/`**, NOT `~/.openhands-state/users/...` as the AI2 PRD §3.6 documented. Two real user dirs exist today: `~/.openhands/users/github:42229769/` and `~/.openhands/users/github:224364721/`. AGENTS.md was correct; the AI2 PRD was stale at the path level.

The PRD's §1.1 and §2.3 references to `~/.openhands-state/users/<user_id>/provider_tokens.json` are therefore corrected to **`~/.openhands/users/<user_id>/provider_tokens.json`**. Ralph: use this path. The T-GL-S1 recon task is now answered — Ralph still must verify the JSON SHAPE inside the file matches what upstream `openhands/integrations/utils.py` expects (the recon I did only confirmed the directory; the schema of provider_tokens.json itself was not inspected).

---

## §1 — Contract (set in stone)

### 1.1 — Identity model

- **Primary identity stays `github:<numeric-id>`.** That is the JWT `sub`. The OAuth-callback redirect path for GitHub at `/auth/github/login` is **unchanged**.
- **GitLab is an *attachment*, never a primary login in v1.** The new `/auth/gitlab/link/start` endpoint REQUIRES an existing Bearer JWT — it is NOT a sign-in surface, it is a link surface. Anonymous calls return 401.
- **Per-user provider-tokens file** at `~/.openhands/users/<user_id>/provider_tokens.json` (confirmed path — see §0.2) is the single source of truth for both providers. The GitHub OAuth callback (already on the server) writes the `github` key; this PRD writes the `gitlab` key. Exact shape MUST match what upstream `openhands/integrations/utils.py` expects (Ralph confirms by reading the live upstream file during T-GL-S1; if the upstream key is e.g. `{"github": {"token": "...", "user_id": "..."}, "gitlab": {"token": "...", "user_id": "..."}}` then this PRD MUST match that shape exactly).
- **If upstream uses a different file or DB-backed store**, Ralph documents that in `README.md` and writes to that store instead. The CRITICAL invariant is "upstream `GitLabService` reads the token without modification" — Ralph verifies by running `GitLabService` against a fixture token in a unit test (T-GL-S12).

### 1.2 — API contract (new endpoints)

| Method | Path | Auth | Purpose |
|---|---|---|---|
| `GET` | `/auth/gitlab/link/start?redirect=<oh://...>` | Bearer JWT (existing GitHub-minted JWT) | 302 to `https://gitlab.com/oauth/authorize?...` with a signed `state` cookie that embeds the user_id from the JWT + a CSRF nonce. The `redirect` query param is preserved through to the callback. |
| `GET` | `/auth/gitlab/link/callback?code=&state=` | NO Bearer (browser-redirect — auth comes from the signed `state` cookie) | Exchanges `code` for an access token, verifies `state` cookie signature + extracts user_id from state, calls `GET https://gitlab.com/api/v4/user`, writes `provider_tokens.json[<user_id>].gitlab = {token, user_id, username, host:"gitlab.com"}`, then 302 to the `redirect` URL with `?provider=gitlab&link=ok`. Failure → 302 to redirect with `?provider=gitlab&link=failed&reason=<short_code>`. |
| `DELETE` | `/api/v1/auth/linked-providers/gitlab` | Bearer JWT | Deletes the `gitlab` key from the user's provider_tokens.json. 204 on success, 404 if no link existed (idempotent — returning 204 either way is also acceptable; pick one and document). |
| `GET` | `/api/v1/auth/linked-providers` | Bearer JWT | Returns `{providers: [{kind: "github", username: "...", linked_at: "..."}, {kind: "gitlab", username: "...", linked_at: "..."}]}`. The GitHub entry is derived from the JWT itself (no need to read provider_tokens to know GitHub is linked — the JWT proves it). The GitLab entry is read from provider_tokens.json. NEVER returns the actual tokens. |

### 1.3 — Repo-picker contract

The existing endpoint `GET /api/v1/git/repositories/search?provider=gitlab&query=<q>` is **already implemented upstream** via `ProviderType.GITLAB` dispatch in OpenHands' `GitLabService`. This PRD does NOT add or modify that endpoint. It only ensures the access token is in place so the existing endpoint works.


### 1.4 — Flutter contract

- **`Repository.gitProvider`** (already exists, `String` default `'github'`) MUST be set correctly per repo by the server response. For GitLab repos the value is `'gitlab'`. The Flutter UI MUST render a small provider badge per row.
- **`StartConversationRequest.gitProvider`** (already exists, defaults to `'github'`) MUST be set to `repo.gitProvider` at the call site when the user starts a conversation. This is a single-line fix at `pockethands/lib/features/projects/project_detail_screen.dart` (or wherever `StartConversationRequest` is constructed — Ralph greps).
- **`GitRepositoriesService.search`** MUST accept an optional `provider` parameter (default `null` → server defaults to GitHub, preserving today's behaviour). When the new picker tab is "All" the service issues two parallel requests (one per linked provider) and merges. When a single provider is selected, only that provider is queried.

### 1.5 — Failure mode contract

- **GitLab OAuth env vars unset** → `/auth/gitlab/link/start` returns **503** with `{"error": "gitlab_oauth_not_configured"}`. The Flutter Linked-Providers screen surfaces this as "GitLab linking is not enabled on this server. Ask your admin."
- **Token expired / revoked** → upstream `GitLabService` will already return 401 on its next API call. The Flutter app catches the 401 on `git/repositories/search?provider=gitlab` and shows a banner "GitLab link expired — tap to re-link". Ralph does NOT need to implement proactive token refresh in v1 (GitLab access tokens default to 2-hour lifetime but the OAuth response also returns a `refresh_token` — Ralph stores it but the refresh DANCE is deferred to a future PRD; document this in `README.md` under "Known limitations").
- **User has no GitLab account at all** → linking still works (GitLab will offer to create one). Out of our control. Not a failure mode for us.

---

## §2 — Architecture (must read before implementing)

### 2.1 — New backend modules

```
.pockethands-patches/v0/openhands/server/auth/
  gitlab_oauth.py            # FastAPI router: /auth/gitlab/link/start, /auth/gitlab/link/callback
  linked_providers.py        # FastAPI router: GET /api/v1/auth/linked-providers, DELETE /api/v1/auth/linked-providers/gitlab
  provider_token_store.py    # Tiny wrapper around provider_tokens.json read/write with file-locking (fcntl). Used by both routers.
  gitlab_oauth_config.py     # Reads GITLAB_OAUTH_CLIENT_ID / SECRET / BASE_URL env vars. Validates on startup.
  state_cookie.py            # HMAC-signed state cookie for CSRF + user-id propagation through the OAuth redirect dance.
```

### 2.2 — OAuth link-flow state machine

1. Flutter taps "Link GitLab" → opens `<server>/auth/gitlab/link/start?redirect=oh://auth/linked&jwt=<JWT>` in `flutter_web_auth_2`.
   - **Note:** the JWT is passed as a **query param** (NOT as `Authorization: Bearer`) because the browser redirect dance can't carry headers. The server's `link/start` endpoint accepts the JWT either via Authorization header (preferred) OR via `?jwt=` query (fallback) — the latter is ONLY accepted on `/auth/gitlab/link/start` and is validated identically. The `?jwt=` value is consumed once and dropped from the redirect URL before the 302 to GitLab.
2. Server validates JWT → mints a signed state cookie `state.v1.<base64(user_id|nonce|exp)>.<hmac>` with 10-minute TTL, signed with `OPENHANDS_JWT_SECRET` (re-use, no new secret).
3. Server 302s to `https://gitlab.com/oauth/authorize?client_id=...&redirect_uri=<server>/auth/gitlab/link/callback&response_type=code&scope=read_user+read_api+read_repository+write_repository&state=<state>`. Scope justification — `read_user` (identity), `read_api` (general queries), `read_repository`+`write_repository` (clone & push for the agent). NO `api` (full write) — the agent doesn't need to delete projects.
4. GitLab redirects back to `/auth/gitlab/link/callback?code=...&state=...`.
5. Server verifies state cookie HMAC + expiry, extracts user_id.
6. Server `POST https://gitlab.com/oauth/token` with `code`, `client_id`, `client_secret`, `redirect_uri`, `grant_type=authorization_code`. Receives `{access_token, refresh_token, expires_in, ...}`.
7. Server `GET https://gitlab.com/api/v4/user` with the access token. Receives `{id, username, email, ...}`.
8. Server writes provider_tokens.json[<user_id>].gitlab = `{"token": access_token, "refresh_token": refresh_token, "user_id": str(id), "username": username, "host": "gitlab.com", "linked_at": <iso8601>}`. File-lock during write.
9. Server 302s to the saved `redirect` URL with `?provider=gitlab&link=ok&username=<gitlab_username>`. The Flutter callback parser closes the in-app browser and shows a success toast.

### 2.3 — Per-user isolation (per AGENTS.md rule 3 — non-negotiable)

The new endpoints must:
- Read `user_id` from the JWT `sub` claim ONLY (for endpoints that take a Bearer) or from the signed state cookie (for the OAuth callback). NEVER from a body / query field that the client controls.
- Refuse to read / write any user's provider_tokens.json other than the authenticated user's. Path must be constructed server-side as `~/.openhands/users/<user_id_from_jwt>/provider_tokens.json` (see §0.2) — NEVER from client input.
- The DELETE endpoint MUST only delete the calling user's `gitlab` key. Re-read the file under the lock, delete the key, re-serialise, write back. NEVER replace the whole file (which would clobber the `github` key).

A T-A1-style audit test exists at `test_linked_providers_isolation.py` that asserts: with two JWTs A and B, A cannot read B's linked-providers list, A cannot unlink B's GitLab, A's state-cookie cannot be replayed against user B's session.

### 2.4 — State-cookie design (CSRF + user binding)

The `state` parameter must:
1. Be unguessable (HMAC-SHA256 over `user_id|nonce|exp` using `OPENHANDS_JWT_SECRET`).
2. Bind the GitLab-callback to the *exact* user_id that initiated the link. A user-A request to `link/start` that gets intercepted and replayed by user-B MUST be rejected at the callback because the HMAC won't verify under user-B's JWT (which the callback doesn't even see — it only sees the state cookie itself, which it verifies independently).
3. Expire in 10 minutes. Replayed state cookies past expiry are rejected.
4. Be carried as a Set-Cookie on the `link/start` 302 response (Path=/auth/gitlab, HttpOnly, Secure, SameSite=Lax — Lax not Strict because the redirect from gitlab.com is cross-site) AND as the OAuth `state` query param. The callback verifies that the cookie and the query param match exactly (defence-in-depth).


### 2.5 — GitLab OAuth credentials

The server reads:
- `GITLAB_OAUTH_CLIENT_ID` — registered at https://gitlab.com/-/user_settings/applications by Joseph.
- `GITLAB_OAUTH_CLIENT_SECRET` — same.
- `GITLAB_OAUTH_REDIRECT_URI` — full URL to `/auth/gitlab/link/callback`, e.g. `https://oh.jeltechsolutions.com/auth/gitlab/link/callback`. Must match the value Joseph registered in the GitLab application settings EXACTLY.
- `POCKETHANDS_GITLAB_BASE_URL` — defaults to `https://gitlab.com`. Stub for future self-hosted support. NOT used in v1 logic except as the base for the `/oauth/authorize`, `/oauth/token`, and `/api/v4/user` URLs.

**If any of these are unset, the server must boot normally.** `gitlab_oauth_config.py` exposes `is_configured() -> bool` and the router's two endpoints return **503** with a clear JSON error if `is_configured() == False`. The Flutter app shows "GitLab linking not available on this server" in Settings when 503 is returned. This is the same degrade-gracefully pattern as the FCM PRD (§2.4 of the FCM plan).

### 2.6 — Flutter architecture

```
pockethands/lib/features/settings/linked_providers/
  linked_providers_screen.dart       # The new Settings screen at /settings/linked-providers
  linked_providers_controller.dart   # Riverpod AsyncNotifier — loads {github, gitlab?} state from server
  linked_providers_service.dart      # GET /api/v1/auth/linked-providers + DELETE /api/v1/auth/linked-providers/gitlab
  gitlab_link_service.dart           # Wraps the flutter_web_auth_2 dance for GitLab linking (mirrors github_oauth_service.dart but for the LINK flow, not sign-in)
```

The existing `pockethands/lib/features/settings/server/server_settings_screen.dart` gains a "Linked Providers" tile (with the chevron-right + subtitle "1 linked" / "2 linked") that pushes the new screen.

The router (`pockethands/lib/app.dart` — Ralph confirms the actual file location) gains a `/settings/linked-providers` route.

The repo picker (`pockethands/lib/features/projects/project_list_screen.dart` + `git_repositories_service.dart`) is widened to support multi-provider listing per §1.4. A provider filter chip row above the search box is the simplest UX: `[All] [GitHub] [GitLab]`. Tapping "All" issues two parallel queries and merges with provider badges per row.

### 2.7 — Existing-code touchpoints (read-only references, do NOT duplicate)

- `pockethands/lib/features/projects/repository.dart` — `Repository.gitProvider` field already exists, default `'github'`. NO CHANGES needed — just READ it correctly when rendering badges.
- `pockethands/lib/features/projects/git_repositories_service.dart:63` — hardcoded `'provider': 'github'`. CHANGE to accept an optional provider parameter (default null → omit the param so server falls back to today's behaviour for callers that don't pass it).
- `pockethands/lib/features/conversations/new_chat/new_app_conversation_service.dart:74-121` — `StartConversationRequest.gitProvider` field already exists. NO CHANGES to the type. The CALLER must pass `repo.gitProvider` instead of relying on the default. Ralph greps for `StartConversationRequest(` to find all construction sites.
- `pockethands/lib/core/auth/github_oauth_service.dart` — DO NOT MODIFY. The GitHub sign-in flow stays as-is. The new `gitlab_link_service.dart` is a sibling, not a replacement.
- `pockethands/lib/core/auth/account_store.dart` — DO NOT MODIFY. GitLab is not a separate Account; it's an attachment on the existing GitHub-rooted Account. The `Account` value type stays single-provider.

---

## §3 — File layout (final state Ralph must produce)

```
.pockethands-patches/v0/
  openhands/server/auth/
    gitlab_oauth.py              # FastAPI router — link/start, link/callback
    linked_providers.py          # FastAPI router — GET list, DELETE gitlab
    provider_token_store.py      # Read/write provider_tokens.json with fcntl file-locking
    gitlab_oauth_config.py       # Env-var reader + is_configured()
    state_cookie.py              # HMAC-signed state cookie mint/verify
    README.md                    # 40-line operator-facing doc
  openhands/server/app.py.patch  # OR (if a patch already exists for FCM) — APPEND a new fenced block. See §3.1.
  tool/apply_gitlab_oauth_overlay.py  # Idempotent applier (mirrors apply_push_overlay.py)
  requirements-dev.txt           # Patch — bump httpx if needed (likely already there post-FCM)
  tests/gitlab_oauth/
    __init__.py
    conftest.py                          # Shared fixtures: temp HOME, mocked httpx, two test JWTs A+B
    test_state_cookie.py                 # Mint/verify, expiry, tampered HMAC rejected
    test_provider_token_store.py         # Read/write/delete-key, file-lock contention, never-clobber-github-key
    test_gitlab_oauth_config.py          # is_configured() true/false, missing vars surface clearly
    test_link_start_requires_jwt.py      # No JWT → 401. JWT as Authorization → 302. JWT as ?jwt= → 302.
    test_link_start_redirects_to_gitlab.py  # Asserts Location header points at gitlab.com/oauth/authorize with right scopes
    test_link_callback_happy_path.py     # Mock token-exchange + /user. Asserts token written to right user's file.
    test_link_callback_state_mismatch.py # State cookie != state query → 400. Tampered HMAC → 400.
    test_link_callback_state_expired.py  # 11-minute-old state → 400.
    test_link_callback_user_id_binding.py  # State cookie minted for user A cannot link tokens onto user B's file.
    test_link_callback_token_exchange_fails.py  # GitLab returns 400 on token exchange → callback 302s to redirect with link=failed.
    test_linked_providers_get.py         # Returns {github} always, adds {gitlab} only if token file has it.
    test_linked_providers_delete.py      # Deletes gitlab key, preserves github key, idempotent.
    test_linked_providers_isolation.py   # T-A1-style: A cannot read/delete B's linked providers.
    test_unconfigured_returns_503.py     # Both endpoints 503 when env vars unset.
    test_upstream_gitlab_service_reads_token.py  # The acceptance gate — feed the written file to upstream GitLabService and assert no schema mismatch.

pockethands/lib/features/settings/linked_providers/
  linked_providers_screen.dart
  linked_providers_controller.dart
  linked_providers_service.dart
  gitlab_link_service.dart

pockethands/test/features/settings/linked_providers/
  linked_providers_controller_test.dart
  linked_providers_service_test.dart
  gitlab_link_service_test.dart

pockethands/test/features/projects/
  git_repositories_service_multi_provider_test.dart    # NEW — extends existing tests
  project_list_screen_provider_filter_test.dart        # NEW — widget test for the [All][GitHub][GitLab] chip row

pockethands/lib/features/projects/git_repositories_service.dart   # MODIFIED — provider param
pockethands/lib/features/projects/project_list_screen.dart        # MODIFIED — provider chip row + badges
pockethands/lib/features/conversations/new_chat/new_app_conversation_service.dart  # NO CHANGE (already supports gitProvider on the request)
pockethands/lib/features/projects/project_detail_screen.dart      # MODIFIED — pass repo.gitProvider into StartConversationRequest
pockethands/lib/features/settings/server/server_settings_screen.dart  # MODIFIED — add Linked Providers tile
pockethands/lib/app.dart                                          # MODIFIED — register /settings/linked-providers route
```

### 3.1 — How the app.py patch is layered

If `.pockethands-patches/v0/openhands/server/app.py.patch` ALREADY EXISTS (from the FCM work), Ralph APPENDS a new fenced block:

```diff
+# ──────────────────────────────────────────────────────────────────────────────
+# POCKETHANDS_GITLAB_OAUTH_PATCH_V1 — begin
+# Added by T-GL-S21. Idempotency marker: do NOT remove the begin/end fences;
+# tool/apply_gitlab_oauth_overlay.py greps for them to detect re-apply.
+# ──────────────────────────────────────────────────────────────────────────────
+from openhands.server.auth.gitlab_oauth import gitlab_oauth_router as _ph_gl_oauth_router
+from openhands.server.auth.linked_providers import linked_providers_router as _ph_gl_lp_router
+app.include_router(_ph_gl_oauth_router)
+app.include_router(_ph_gl_lp_router)
+# POCKETHANDS_GITLAB_OAUTH_PATCH_V1 — end
```

If the patch file does NOT yet exist, Ralph creates it. Both branches must be idempotent — applier checks for `POCKETHANDS_GITLAB_OAUTH_PATCH_V1` marker and short-circuits if found.


---

## §4 — Trackable tasks (buildable in order)

These tasks are buildable from scratch — each one creates files OR modifies a clearly-named existing file. They are independently testable. Ralph picks them top-to-bottom.

### Server overlay (T-GL-S<N>)

- [ ] **T-GL-S1** — Recon. Per §0.2 the **directory** is confirmed to be `~/.openhands/users/<user_id>/`. Ralph still must read the upstream OpenHands `openhands/integrations/utils.py` (or wherever the provider-token store is read on the *running* WSL server — Ralph uses the host-diagnostics MCP `journalctl_tail` + `docker_logs` if needed) to confirm the JSON SCHEMA inside `provider_tokens.json`. Document the discovered shape in `.pockethands-patches/v0/openhands/server/auth/README.md`. **Do NOT proceed past this task until the schema is confirmed** — guessing the wrong shape silently breaks the upstream `GitLabService` integration.
- [ ] **T-GL-S2** — Create `.pockethands-patches/v0/openhands/server/auth/` directory if not present (already exists from `permissions.py`). Add `__init__.py` if missing.
- [ ] **T-GL-S3** — Write `gitlab_oauth_config.py`. Reads `GITLAB_OAUTH_CLIENT_ID`, `GITLAB_OAUTH_CLIENT_SECRET`, `GITLAB_OAUTH_REDIRECT_URI`, `POCKETHANDS_GITLAB_BASE_URL` (default `https://gitlab.com`). Exposes `is_configured() -> bool`, `client_id()`, `client_secret()`, `redirect_uri()`, `base_url()`, `authorize_url()`, `token_url()`, `userinfo_url()`. Validates env vars are non-empty strings (no whitespace-only).
- [ ] **T-GL-S4** — Write `state_cookie.py`. Functions: `mint(user_id: str, ttl_seconds: int = 600) -> str` returns the base64url-encoded `<payload>.<hmac>` string. `verify(token: str) -> str` returns user_id or raises `StateCookieInvalid`. Uses `OPENHANDS_JWT_SECRET` from env (same secret the GitHub OAuth callback signs JWTs with — no new secret introduced). Unit tested.
- [ ] **T-GL-S5** — Write `provider_token_store.py`. Functions: `read(user_id) -> dict`, `set_provider_token(user_id, provider, payload: dict) -> None`, `delete_provider_token(user_id, provider) -> bool`. All use `fcntl.flock(LOCK_EX)` while open. Path constructed server-side ONLY from a sanitised `user_id` (regex `^[a-z]+:[0-9]+$`; reject any other shape). Never-clobber-other-keys invariant is encoded as a test in T-GL-S11.
- [ ] **T-GL-S6** — Write `gitlab_oauth.py` router. Two endpoints (`/auth/gitlab/link/start`, `/auth/gitlab/link/callback`) per §1.2 + §2.2. Uses `httpx.AsyncClient` for the token-exchange + /user calls. Times out at 10s per call. Logs the link attempt (user_id, success/fail, gitlab username on success) but NEVER logs the access_token or client_secret.
- [ ] **T-GL-S7** — Write `linked_providers.py` router. Two endpoints (`GET /api/v1/auth/linked-providers`, `DELETE /api/v1/auth/linked-providers/gitlab`) per §1.2. JWT-auth-gated via the same dep the existing routers use (Ralph greps for `Depends(get_current_user)` or equivalent in `permissions.py` / upstream).
- [ ] **T-GL-S8** — Write `README.md` in `.pockethands-patches/v0/openhands/server/auth/`. Operator-facing 40-line doc: (a) the four env vars + where Joseph registers the GitLab OAuth app, (b) how to test the link flow with curl + a real JWT, (c) how to unlink, (d) known limitations (no refresh-token dance in v1; 2-hour token expiry → user re-links).
- [ ] **T-GL-S9** — Write `tests/gitlab_oauth/conftest.py`. Shared fixtures: `temp_openhands_home` (creates a temp HOME with `<tmp>/.openhands/users/github:111/` + `<tmp>/.openhands/users/github:222/`, sets `HOME` env var for the test), `jwt_user_a`, `jwt_user_b` (two valid JWTs minted via the same secret used by the live server, with different `sub` claims), `mock_gitlab_http` (`httpx.MockTransport` returning canned `/oauth/token` + `/api/v4/user` responses).
- [ ] **T-GL-S10** — Write `test_state_cookie.py`. Cases: mint+verify round-trips. Tampered HMAC → raises. Expired cookie → raises. Wrong-secret verification → raises.
- [ ] **T-GL-S11** — Write `test_provider_token_store.py`. Cases: write `gitlab` key — read it back. Write `gitlab`, then write `github` separately — both keys present (never-clobber). Delete `gitlab` — `github` survives. Concurrent writes (two threads via `fcntl`) — last-write-wins, no corruption. user_id `../../../etc/passwd` → rejected by regex. user_id `github:abc` → rejected.
- [ ] **T-GL-S12** — Write `test_upstream_gitlab_service_reads_token.py`. The acceptance gate. Imports `from openhands.integrations.gitlab.gitlab_service import GitLabService`, constructs one with `external_auth_token=` reading from a fixture provider_tokens.json that this PRD wrote. Mocks the gitlab.com HTTP layer. Asserts `GitLabService` makes a request with the right `PRIVATE-TOKEN` / `Authorization: Bearer` header. **If this test can't pass, the PRD's token shape is wrong — STOP and re-do T-GL-S1.**
- [ ] **T-GL-S13** — Write `test_gitlab_oauth_config.py`. Cases: all env vars set → `is_configured() == True`. Missing CLIENT_ID → False. Whitespace-only CLIENT_SECRET → False. `base_url()` default → `https://gitlab.com`.
- [ ] **T-GL-S14** — Write `test_link_start_requires_jwt.py`. No JWT → 401. Invalid JWT → 401. Valid JWT via `Authorization: Bearer` → 302. Valid JWT via `?jwt=` query → 302. Valid JWT via BOTH (header wins) → 302 + header value used. **`?jwt=` query is NOT accepted on any OTHER endpoint — assert that the linked-providers DELETE rejects `?jwt=` and requires Authorization header.**
- [ ] **T-GL-S15** — Write `test_link_start_redirects_to_gitlab.py`. Assert Location header parses to `https://gitlab.com/oauth/authorize`, query contains `client_id`, `redirect_uri`, `response_type=code`, `scope=read_user+read_api+read_repository+write_repository`, `state=...`. Assert `Set-Cookie` header carries the state cookie with `HttpOnly; Secure; SameSite=Lax`.
- [ ] **T-GL-S16** — Write `test_link_callback_happy_path.py`. Mock the token-exchange + /user responses. Call callback with valid state cookie + matching state query. Assert provider_tokens.json[user_a].gitlab = `{token, refresh_token, user_id, username, host, linked_at}` exactly. Assert 302 to `oh://auth/linked?provider=gitlab&link=ok&username=<u>`.
- [ ] **T-GL-S17** — Write `test_link_callback_state_mismatch.py` + `test_link_callback_state_expired.py` + `test_link_callback_user_id_binding.py` (three separate test functions in one file or three files — Ralph's choice). The user-id-binding test mints a state cookie via user A, then has the callback fire while the file under user B is set up — assert user A's tokens get written (because state cookie is the authority), NOT user B's. Conversely, a tampered state with user B encoded in the cookie but signed under user A's HMAC fails verification because the HMAC includes user_id.
- [ ] **T-GL-S18** — Write `test_link_callback_token_exchange_fails.py`. GitLab `/oauth/token` returns 400 → callback 302s to redirect URL with `?provider=gitlab&link=failed&reason=token_exchange`. /user 401 → `reason=userinfo`. Network timeout → `reason=network`.
- [ ] **T-GL-S19** — Write `test_linked_providers_get.py` + `test_linked_providers_delete.py`. GET with JWT for user A returns `[{kind: github, username: <login from jwt>}]` when no gitlab token, adds `{kind: gitlab, username: <stored>}` when present. DELETE removes gitlab key; second DELETE is idempotent (204 either way). Github key never touched.
- [ ] **T-GL-S20** — Write `test_linked_providers_isolation.py`. T-A1-style audit. User A has gitlab linked. User B has gitlab linked. With JWT_A: GET returns only A's gitlab. DELETE /api/v1/auth/linked-providers/gitlab only removes A's. Cannot replay A's state cookie against B's callback (HMAC mismatch). Cannot construct a state cookie naming user B by signing with user A's session (HMAC uses server secret, not user secret — but assert the user_id in the verified cookie is what the callback uses, not anything client-controlled).
- [ ] **T-GL-S21** — Write `test_unconfigured_returns_503.py`. Unset all GITLAB_OAUTH_* env vars. `/auth/gitlab/link/start` → 503 `{"error":"gitlab_oauth_not_configured"}`. `/auth/gitlab/link/callback` → 503. `/api/v1/auth/linked-providers` GET → 200 with only github (not 503 — listing must always work even if linking is disabled). DELETE → 503 (no point letting unlink go through if link surface is dead, but it's a judgement call — Ralph implements either behaviour and documents it).
- [ ] **T-GL-S22** — Write `tool/apply_gitlab_oauth_overlay.py`. Mirrors `apply_push_overlay.py`. Applies the `app.py.patch` block. Idempotent via the `POCKETHANDS_GITLAB_OAUTH_PATCH_V1` marker.
- [ ] **T-GL-S23** — Write the `app.py.patch` block per §3.1. Either append to existing FCM patch file or create. Includes `app.include_router(gitlab_oauth_router)` and `app.include_router(linked_providers_router)`.

### Flutter (T-GL-F<N>)

- [ ] **T-GL-F1** — Add `LinkedProvider` value type at `pockethands/lib/features/settings/linked_providers/linked_provider.dart`: `{kind: String, username: String, linkedAt: DateTime?}` with `fromJson`. Unit-tested.
- [ ] **T-GL-F2** — Write `linked_providers_service.dart`. Dio-based. Two methods: `Future<List<LinkedProvider>> list()` → `GET /api/v1/auth/linked-providers`. `Future<void> unlinkGitlab()` → `DELETE /api/v1/auth/linked-providers/gitlab`. Returns typed `LinkedProvidersException` on 503 (linking disabled) so the UI can show a friendly message.
- [ ] **T-GL-F3** — Write `gitlab_link_service.dart`. Mirrors `github_oauth_service.dart` but for the LINK flow (not sign-in). Builds the start URL: `<server>/auth/gitlab/link/start?redirect=oh://auth/linked&jwt=<JWT>`. Opens via `flutter_web_auth_2`. Parses the callback URL for `?provider=gitlab&link=ok|failed&reason=<short>`. Returns a discriminated result `LinkResult.ok(username) | LinkResult.failed(reason)`. Reuses `kOAuthCallbackScheme = 'oh'` but uses `oh://auth/linked` (different path from sign-in's `oh://auth/callback`).
- [ ] **T-GL-F4** — Write `linked_providers_controller.dart`. Riverpod `AsyncNotifier<List<LinkedProvider>>`. Methods: `refresh()`, `linkGitlab()` (calls gitlab_link_service, on ok → calls refresh()), `unlinkGitlab()` (calls service.unlinkGitlab → refresh). Surfaces 503 as an `unsupported` state distinct from `error`.
- [ ] **T-GL-F5** — Write `linked_providers_screen.dart`. List rendering:
    - GitHub row: avatar + username, "Primary account" subtitle, no action button (cannot unlink — it's the login).
    - GitLab row (if linked): GitLab logo + username, "Linked <relative time>" subtitle, "Unlink" trailing button (confirmation dialog before DELETE).
    - GitLab row (if NOT linked): GitLab logo + "Not linked", trailing "Link GitLab" button → triggers controller.linkGitlab().
    - 503 / unsupported state: a banner above the list "GitLab linking is not enabled on this server."
- [ ] **T-GL-F6** — Register `/settings/linked-providers` route in `pockethands/lib/app.dart`. Add a "Linked Providers" tile to `server_settings_screen.dart` (or wherever the Settings index lives — Ralph confirms). Subtitle reflects current state: "1 linked" / "2 linked" / "Linking not enabled".
- [ ] **T-GL-F7** — Modify `git_repositories_service.dart`: change `search(query)` signature to `search(query, {String? provider})`. When provider is null, omit the param (preserve current behaviour). When non-null, pass through. Add a sibling method `searchAllLinkedProviders({required List<String> providers, required String query}) -> Future<List<Repository>>` that fires N parallel requests via `Future.wait` and merges. Errors from one provider don't fail the others (return what succeeded + log).
- [ ] **T-GL-F8** — Modify `project_list_screen.dart`: add a `Wrap` of `FilterChip` widgets above the search field: `[All] [GitHub] [GitLab (if linked)]`. State held in the screen (or hoisted to the existing controller — Ralph's call). Default to "All". Each `ListTile` gets a `Chip(label: Text(repo.gitProvider))` trailing (small, monochrome, github=dark, gitlab=orange-ish).
- [ ] **T-GL-F9** — Modify the conversation-start call site (Ralph greps `StartConversationRequest(`): pass `gitProvider: repo.gitProvider` instead of relying on the default `'github'`. Add a regression widget test that selecting a gitlab repo + tapping "Start" results in a `StartConversationRequest` with `gitProvider: 'gitlab'`.
- [ ] **T-GL-F10** — Write `pockethands/test/features/settings/linked_providers/linked_providers_controller_test.dart`: initial load returns 1 provider (github). After `linkGitlab()` success, refresh returns 2 providers. After `unlinkGitlab()`, returns 1.
- [ ] **T-GL-F11** — Write `pockethands/test/features/settings/linked_providers/linked_providers_service_test.dart`: GET / DELETE round-trips. 503 surfaces as `LinkedProvidersException(reason: unsupported)`.
- [ ] **T-GL-F12** — Write `pockethands/test/features/settings/linked_providers/gitlab_link_service_test.dart`: mock `flutter_web_auth_2`. `ok` callback URL parses correctly. `failed&reason=token_exchange` parses correctly. Cancelled flow (user closes browser) surfaces as `LinkResult.failed('cancelled')`.
- [ ] **T-GL-F13** — Write `pockethands/test/features/projects/git_repositories_service_multi_provider_test.dart`: mock dio. Single-provider search hits one URL with `?provider=github`. All-providers search fires 2 requests, merges, preserves `gitProvider` field on each repo. One provider's 401 doesn't fail the other.
- [ ] **T-GL-F14** — Write `pockethands/test/features/projects/project_list_screen_provider_filter_test.dart`: widget test. Initial render shows chips + GitHub repos (when only GitHub linked) or both (when both linked). Tapping the GitLab chip filters to GitLab-only repos. The provider badge per `ListTile` is rendered.

### Operator runbook (T-GL-D<N>)

- [ ] **T-GL-D1** — Write `docs/POCKETHANDS_GITLAB_OAUTH_RUNBOOK.md` (top-level, parallels the FCM deployment runbook). Sections: (1) register the GitLab application at https://gitlab.com/-/user_settings/applications (scopes: `read_user read_api read_repository write_repository`; redirect URI: `https://oh.jeltechsolutions.com/auth/gitlab/link/callback`); (2) add the 4 env vars to `~/.openhands/.env` on WSL; (3) run the rebuild flow per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5; (4) verify by tapping "Link GitLab" in the Flutter app and listing a private gitlab repo; (5) how to unlink for a specific user (curl with their JWT or manual edit of provider_tokens.json — the manual edit ONLY if curl unavailable).


---

## §5 — Constraints / "don't"s for Ralph

1. **Do NOT** edit any file under `/openhands/...` on the Mac. All backend patches go to `.pockethands-patches/v0/openhands/...`. The rebuild flow applies them WSL-side. This is AGENTS.md hard rule 1.
2. **Do NOT** change the JWT `sub` shape. `sub` stays `github:<numeric-id>` for v1. GitLab is an attached identity, not a primary identity.
3. **Do NOT** introduce a separate "gitlab:<id>" user-namespace directory. GitLab tokens go INTO the existing `~/.openhands/users/github:<id>/provider_tokens.json` under a `gitlab` key (see §0.2).
4. **Do NOT** modify `github_oauth_service.dart`, `account.dart`, `account_store.dart`, or `auth_controller.dart`. The primary-login surface is untouched. GitLab linking is a parallel, additive flow.
5. **Do NOT** commit `GITLAB_OAUTH_CLIENT_SECRET` or any test access tokens. `.gitignore` covers `.env`; assert in tests that the secret is read from env, never hardcoded.
6. **Do NOT** install `python-gitlab` or `aiohttp-gitlab` or any GitLab SDK. Use raw `httpx.AsyncClient` against the documented gitlab.com OAuth + REST endpoints. The actual repo-listing is the upstream `GitLabService`'s problem, not ours.
7. **Do NOT** add a new MCP server, new Docker container, or new long-running process. This PRD is purely additive routes + a small Flutter screen.
8. **Do NOT** fail the server boot if `GITLAB_OAUTH_*` env vars are unset. Degrade gracefully per §1.5.
9. **Do** treat per-user isolation as the highest-priority correctness invariant (AGENTS.md rule 3). If the isolation test (T-GL-S20) does not pass, the PRD is not done — regardless of what other tests pass.
10. **Do** validate user_id with the regex `^[a-z]+:[0-9]+$` before constructing any filesystem path. Reject everything else with 400. This is a path-traversal guard.
11. **Do** keep the `?jwt=` query-param fallback strictly scoped to `/auth/gitlab/link/start`. No other endpoint accepts JWT-in-query. This is enforced by a test (T-GL-S14).
12. **Do** log link attempts (user_id + success/fail + gitlab username on success) but NEVER log access_token, refresh_token, client_secret, or the raw state cookie. Assert via test that these substrings don't appear in caplog output during the happy path.
13. **Do** keep the existing GitHub-only flow 100% backward compatible. A user who never visits Linked Providers MUST observe ZERO behavioural change. Repo picker default still queries `?provider=github`. Conversation start still defaults to `gitProvider: 'github'`. The chip row defaults to "All" but when only GitHub is linked it visually collapses to "GitHub" (or hides the chip row entirely — Ralph's UX call).

---

## §6 — Done criteria

This PRD is "done" when:

1. All T-GL-S1 through T-GL-S23 tasks are checked off.
2. All T-GL-F1 through T-GL-F14 tasks are checked off.
3. T-GL-D1 (runbook) is checked off.
4. The pytest suite under `.pockethands-patches/v0/tests/gitlab_oauth/` is green.
5. The Flutter test suite (`flutter test` from `pockethands/`) is green, with the new tests included.
6. The acceptance gate test `test_upstream_gitlab_service_reads_token.py` (T-GL-S12) PASSES — proving the written token shape is consumable by the existing upstream `GitLabService` without modification.
7. The operator runbook at `docs/POCKETHANDS_GITLAB_OAUTH_RUNBOOK.md` is committed.
8. The README at `.pockethands-patches/v0/openhands/server/auth/README.md` documents the discovered upstream token-store path (the answer to T-GL-S1).
9. No file under `/openhands/` (live, Mac-side) has been edited. `git status` shows changes only under `.pockethands-patches/`, `pockethands/lib/`, `pockethands/test/`, `docs/`, and `tool/`.

After Ralph signals done, Joseph will:

1. ✅ **DONE 2026-05-25** — Register the GitLab OAuth application at https://gitlab.com/-/user_settings/applications.
   - Name: `PocketHands`
   - Redirect URI: `https://oh.jeltechsolutions.com/auth/gitlab/link/callback`
   - Scopes: `read_user read_api read_repository write_repository`
   - Confidential: yes
2. ✅ **DONE 2026-05-25** — `GITLAB_OAUTH_CLIENT_ID` / `_SECRET` / `_REDIRECT_URI` are in `/home/claude/.openhands/gitlab_oauth.env` (chmod 600) on WSL, loaded by the systemd drop-in `/etc/systemd/system/openhands-app.service.d/gitlab-oauth.conf`. `daemon-reload` is done. Mac-side copy lives at `~/.config/openhandapp/gitlab_oauth.env` for re-push if WSL is rebuilt. See §0.1.
3. Run the rebuild flow per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 (overlay-apply + container restart — this is the step that picks up the new env vars from the systemd drop-in AND lays down Ralph's new server overlay code).
4. From the Flutter app: Settings → Linked Providers → "Link GitLab" → complete OAuth → confirm the GitLab username appears in the linked-providers list.
5. From the Flutter app: tap "+ New conversation" → confirm the chip row shows `[All] [GitHub] [GitLab]` → tap `[GitLab]` → confirm a private gitlab.com repo appears in the list with the gitlab badge → tap it → start a conversation → confirm the agent clones the gitlab repo successfully (verify by asking the agent to `git remote -v` in its first turn).

End of PRD.
