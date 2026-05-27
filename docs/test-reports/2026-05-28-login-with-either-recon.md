# Login-With-Either — Recon (T-LE-S0)

> **PRD:** `.ralph/prd.md` — *PocketHands: Login With Either (GitHub OR GitLab, with Identity Aliasing)*
> **Iter:** iter-001 · **Date:** 2026-05-28 · **Mode:** read-only (NO production edits)
> **Scope of this doc:** the four T-LE-S0 deliverables (a)–(d) plus the WSL user-dir shape and a
> short list of landmines downstream tasks must respect. Every claim below is sourced to a file:line
> in the live overlay `.pockethands-patches/v0/openhands/server/auth/`.

---

## (a) Exact `_mint_jwt` signature today

**File:** `github_oauth_user_auth.py:102-115`

```python
def _mint_jwt(numeric_id: int, login: str) -> str:
    ...
    payload = {
        "sub": f"github:{numeric_id}",   # provider-prefixed, built INSIDE _mint_jwt
        "login": login,
        "iat": now,
        "exp": now + JWT_TTL_SECONDS,
    }
    return jwt.encode(payload, JWT_SECRET, algorithm=JWT_ALG)
```

- **Algorithm / TTL:** `JWT_ALG = "HS256"` (line 79); `JWT_TTL_SECONDS = 30 * 24 * 60 * 60` = 2 592 000 s / 30 days (line 80).
- **Secret:** `OPENHANDS_JWT_SECRET` (line 61). Empty secret → `RuntimeError` (refuses to mint).
- **`sub` is composed inside `_mint_jwt`** as `f"github:{numeric_id}"`. There is no `auth_provider` claim today; the payload has exactly four keys: `sub`, `login`, `iat`, `exp`.
- **Callers (2):**
  - `github_callback` → `_mint_jwt(numeric_id, login)` (line 364).
  - `github_refresh` → `_mint_jwt(numeric_id, "")` (line 483; empty `login` on silent refresh).

**Implication for T-LE-S8:** the target signature is
`_mint_jwt(canonical_user_id: str, login: str, auth_provider: str, auth_provider_id: str)`,
with `sub = canonical_user_id` **verbatim** (no longer re-prefixing with `github:`). Both callers above
must be updated to pass `canonical_user_id=f"github:{numeric_id}"`, `auth_provider="github"`,
`auth_provider_id=f"github:{numeric_id}"` to preserve today's behaviour (PRD §6 T-LE-S8 — "plumbing only,
no behaviour change yet"). `_numeric_id_from_user_id()` (line 118) already exists and only accepts a clean
`github:<digits>` shape — it is the refresh path's safety net and stays as-is for T-LE-S8.

---

## (b) `state_cookie.py` API surface

**File:** `state_cookie.py` — a **pure** module (no I/O beyond `os.environ` + `time.time`), safe to import at boot.

| Symbol | Signature / value | Notes |
|---|---|---|
| `mint(user_id, ttl_seconds=None) -> str` | line 114 | Returns `state.v1.<b64url(payload)>.<b64url(hmac)>`. Payload = `{user_id, nonce, exp}`. `ttl_seconds=None` → delegates to `oauth_config.state_ttl_seconds()` (default 1800). Raises `ValueError` for empty `user_id`/non-positive ttl. |
| `verify(token) -> str` | line 158 | Returns the bound `user_id`. Raises on wrong prefix / shape / empty segment / HMAC mismatch / undecodable / missing-or-expired `exp` / missing `user_id`. |
| `StateCookieInvalid(Exception)` | line 66 | Bad/tampered/expired cookie → router converts to HTTP 400. |
| `StateCookieMisconfigured(RuntimeError)` | line 75 | `OPENHANDS_JWT_SECRET` unset → router converts to HTTP 500. |
| `ENV_SECRET = 'OPENHANDS_JWT_SECRET'` | line 48 | **Same secret as the JWT signer** — single-secret deploy surface (PRD §2.4). |
| `PREFIX = 'state.v1.'` | line 52 | Included in the HMAC input (no version-downgrade hole). |
| `DEFAULT_TTL_SECONDS = 600` | line 63 | Legacy 10-min constant; the live default is now `oauth_config.state_ttl_seconds()` (1800). |

**Key fact for T-LE-S17 (github_link.py):** `state_cookie` is **already fully generic** — it binds a `user_id`
and **has no `kind`/provider concept**. The GitLab link flow uses it (via cookies) and the symmetric GitHub
link flow can reuse `mint`/`verify` verbatim. **No `state_cookie.py` change is required** (matches PRD §2.1,
which lists `state_cookie.py` as UNCHANGED).

### Two distinct state mechanisms exist — do not conflate them

- **GitHub *login* flow** uses `oauth_state_store` (`put(state, redirect, expires_at)` / `pop(state)`),
  a file-per-token CSRF store under `~/.openhands/oauth_state/`. It stores only `(redirect, expires_at)` —
  **no `user_id` binding** (login is pre-auth) and **no `kind` parameter** (`oauth_state_store.py:122,160`).
- **GitLab *link* flow** uses `state_cookie` (HMAC) + browser cookies (`gitlab_oauth.py:48-54, 247-264`),
  because link is post-auth and must bind the caller's `user_id`.

> ⚠️ **PRD §2.1 says `oauth_state_store.py` MODIFIED — "the `kind` enum gains `github_link`, `github_login`,
> `gitlab_login`".** The current `oauth_state_store` has **no `kind` argument at all**. For the new
> *login* surfaces (T-LE-S10 `/auth/gitlab/login`), the callback paths are already distinct
> (`/auth/gitlab/login/callback` vs `/auth/github/callback`), so a `kind` discriminator is **optional**, not
> required for correctness. Recommendation for T-LE-S10/S17: mirror the GitHub login pattern with
> `oauth_state_store` for the new gitlab-login surface and only add a `kind` field if a future shared
> callback truly needs it — keep the change minimal. (Decision deferred to T-LE-S10; this is recon only.)

---

## (c) Upstream `get_user_id()` resolution path

**Definitive: the JWT `sub` claim flows to `get_user_id()` verbatim.**

- `GitHubOAuthUserAuth.get_user_id()` returns `self._user_id` (line 531-532) — no transformation.
- `_user_id` is set in `get_instance(request)` from the decoded JWT: `sub = payload.get("sub")` →
  `cls(_user_id=sub, ...)` (lines 594-598).
- `GitHubOAuthUserAuth` subclasses `DefaultUserAuth` and **overrides only `get_user_id()`** (docstring lines
  30-34). All per-user storage (`provider_token_store`, `refresh_tokens`, settings/secrets) keys on
  `get_user_id()`, so **whatever `sub` carries becomes the on-disk folder name** — `~/.openhands/users/<sub>/`.
- `provider_token_store._USER_ID_RE = ^[a-z]+:[0-9]+$` (`provider_token_store.py:90`) and
  `refresh_tokens._users_root` mirror this — both **already accept `gitlab:<id>`** as a path component.

**Conclusion — confirms PRD §7 oracle default:** as long as the JWT `sub` carries the **canonical** id, every
downstream path-construction call gets the right value automatically. **No `DefaultUserAuth` subclassing or
upstream monkey-patch is needed** for path isolation.

### 🚩 CRITICAL LANDMINE for Phase 2+ (flagged for T-LE-S8/S9/S10 and the T-LE-S20 isolation gate)

`GitHubOAuthUserAuth.get_instance()` **hard-rejects any `sub` that does not start with `github:`**:

```python
# github_oauth_user_auth.py:596-597
if not isinstance(sub, str) or not sub.startswith("github:"):
    raise HTTPException(401, "Malformed token: bad sub")
```

and `get_for_user()` does the same (lines 604-605: `if not user_id.startswith("github:")`).

This is the single biggest blocker to "login with either": once aliasing is live, a **GitLab-primary** user
carries `sub = "gitlab:<id>"`. With today's code that JWT would **401 on every authenticated request**
(linked-providers, logout, merge, whoami, etc.) because `get_instance` rejects the non-`github:` prefix.
Downstream tasks (the alias-aware sign-in/merge work, and definitely T-LE-S20/T-LE-S29) **must widen the
`get_instance`/`get_for_user` `sub` validation to accept the canonical set `{github:, gitlab:}`** (matching
`_USER_ID_RE = ^[a-z]+:[0-9]+$`) while still rejecting malformed/forged subs. `github_oauth_user_auth.py` is
on the §5.1 whitelist, so this edit is in-scope. Note this does NOT loosen isolation: the path code keys on
the validated canonical `sub` exactly as today.

---

## (d) Path-construction code using `auth_provider*` claims — CONFIRMED ZERO

```
$ grep -rn "auth_provider" .pockethands-patches pockethands/lib
(no matches)
```

There is **no code anywhere in the server overlay or the Flutter app that reads an `auth_provider` /
`auth_provider_id` claim today** — the claim does not exist yet. This is a clean slate: introducing it as an
**informational, never-authoritative** claim (PRD §1.1) cannot regress any existing path. The T-LE-S20
isolation gate must keep it that way — any future code that constructs a per-user path from `auth_provider*`
is a P0 isolation bug.

---

## WSL user-dir shape (`~/.openhands/users/<user_id>/`)

**Live inspection of `~/.openhands/users/joseph-lewis-fixture/` on the WSL host is `[DEFERRED — Joseph runs
E2E / host access]`** per the standing E2E guardrail (`.ralph/guardrails.md`) and AGENTS.md rule 1 — the
unattended loop does not drive WSL host-diagnostics. There is no local `~/.openhands/users/` on this Mac.
The folder shape is nonetheless fully determined by the overlay code + PRD §4.1:

```
~/.openhands/users/<provider>:<numeric-id>/      # folder name == JWT sub == get_user_id()
  ├── provider_tokens.json        # provider_token_store.py — {github:{...}, gitlab:{...}}, 0600
  ├── refresh_tokens.json         # refresh_tokens.py:152 (+ refresh_tokens.json.lock :96)
  ├── chats/                      # per-conversation dirs (PRD §4.1)
  ├── settings.json               # PRD §4.1 — diff-merged on migrate
  ├── llm_profiles/               # PRD §4.1
  ├── rules/                      # microagents (PRD §4.1)
  ├── mcp_opt_ins.json            # PRD §4.1
  ├── notifications/              # FCM tokens (PRD §4.1)
  └── oauth_logs/, secret_metadata/, ...   # audit-style trees (PRD §4.1)
```

Roots are resolved by `provider_token_store._users_root()` / `refresh_tokens._users_root()`:
`OPENHANDS_USERS_DIR` env override (deploy sets `/.openhands/users`) else `~/.openhands/users`
(`provider_token_store.py:146-159`). The **global** alias file this PRD adds lives at
`~/.openhands/identity_aliases.json` — *outside* any per-user dir (PRD §2.4).

---

## Other recon findings relevant to later tasks

- **No `whoami` / `/me` endpoint exists yet** (`grep whoami` across overlay = none). T-LE-S29
  (`GET /api/v1/auth/whoami`) is **greenfield**. `linked_providers.py` already has the list machinery
  (`_build_github_entry` / `_build_gitlab_entry`, lines 142-200) to reuse.
- **FIRST_RUN/discovery PRD shipped no boot identity endpoint** to reuse: both `docs/FIRST_RUN_AND_DISCOVERY.md`
  and `docs/POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md` exist but neither names a `whoami`/`/me`/boot endpoint.
  **T-LE-F8 is therefore an implement-task, not a no-op verification** (resolves the open question in the
  PRD's T-LE-F8 / AC-F7 text).
- **`linked_providers.py` today** exposes only `GET /api/v1/auth/linked-providers` and
  `DELETE .../gitlab`. The GitHub entry is always synthesized from the JWT `sub` tail
  (`_username_from_user_id`, line 128). T-LE-S27/S29 add `DELETE .../github`, `POST .../merge`, and
  `whoami` here. Note the existing GET does **not** yet emit a `provider_id` field — AC-13/§1.2 (the
  `provider_id` like `github:42229769`) is a planned MODIFIED behaviour, not present today.
- **`gitlab_oauth.py` link callback** persists tokens via `provider_token_store.set_provider_token` and
  resolves `user_id` **only** from the verified state cookie (lines 304, 465) — the orphan-conflict check
  for T-LE-S15 must be inserted **before** that `set_provider_token` call (line 465).
- **`oauth_config.state_ttl_seconds()`** is the live source of the state TTL (default 1800) — referenced by
  both `github_login` and `state_cookie.mint`.

---

## T-LE-S0 acceptance — all four deliverables produced

- [x] (a) `_mint_jwt` signature documented (`github_oauth_user_auth.py:102`).
- [x] (b) `state_cookie.py` API surface documented (and confirmed UNCHANGED-able).
- [x] (c) `get_user_id()` resolution path documented — JWT `sub` flows verbatim; **landmine flagged**
  (`get_instance` rejects non-`github:` subs).
- [x] (d) `auth_provider*` path-construction usage — **confirmed ZERO**.
- [x] WSL fixture shape: derived from code + PRD; live host inspection `[DEFERRED — Joseph runs E2E]`.

No production code was modified in this iteration.
