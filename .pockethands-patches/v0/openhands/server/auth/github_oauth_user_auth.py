"""GitHub OAuth UserAuth provider — PocketHands §5.3.

Activated when the systemd env file sets OPENHANDS_AUTH_STRATEGY=github_oauth.
The server_config.py overlay translates that env into
    server_config.user_auth_class =
        "openhands.server.auth.github_oauth_user_auth.GitHubOAuthUserAuth"
and the app.py overlay registers the OAuth router exposed below.

Required runtime env (validated at import time in default-mode is NOT required —
only when OPENHANDS_AUTH_STRATEGY=github_oauth):
    OPENHANDS_JWT_SECRET           hex string, ≥64 chars; from `openssl rand -hex 64`
    GITHUB_OAUTH_CLIENT_ID         from github.com/settings/developers
    GITHUB_OAUTH_CLIENT_SECRET
    OPENHANDS_ALLOWED_GITHUB_LOGINS   comma-separated GitHub *logins* (lower-cased on read).
                                       EMPTY = OPEN (anyone with a GitHub account can sign in).
                                       Non-empty = strict allow-list.
    OPENHANDS_PUBLIC_BASE_URL      e.g. https://oh.jeltechsolutions.com
    OPENHANDS_OAUTH_REDIRECT_ALLOWED_SCHEMES  default "oh,https"

Endpoints (registered at the app root, NOT under /api/v1):
    GET /auth/github/login?redirect=<scheme>://<rest>
        → 302 to github.com OAuth authorize
    GET /auth/github/callback?code=...&state=...
        → JWT-signed redirect to <redirect>?token=<jwt>
        OR <redirect>?error=not_allowed&login=<handle> on allow-list rejection

JWT (HS256, 30-day exp):
    { "sub": "github:<numeric_id>", "login": "<handle>", "iat": ..., "exp": ... }

User isolation: OpenHands' per-user storage is keyed on `get_user_id()`.
We subclass DefaultUserAuth (which already implements 8 of 9 abstract methods
by delegating to per-user-keyed Settings/Secrets stores) and override only
`get_user_id()` to return f"github:{numeric_id}". File namespacing falls
out for free under /.openhands/users/github:<id>/.
"""

from __future__ import annotations

import logging
import os
import secrets as csprng
import time
from dataclasses import dataclass, field
from urllib.parse import urlencode, urlparse

import httpx
import jwt
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import RedirectResponse
from pydantic import SecretStr

from openhands.app_server.user_auth.default_user_auth import DefaultUserAuth
from openhands.app_server.user_auth.user_auth import AuthType, UserAuth
from openhands.server.auth import oauth_config, oauth_state_store

logger = logging.getLogger(__name__)


# ── Constants read at import time. Empty strings = mis-configured. ────────────
JWT_SECRET = os.environ.get("OPENHANDS_JWT_SECRET", "")
CLIENT_ID = os.environ.get("GITHUB_OAUTH_CLIENT_ID", "")
CLIENT_SECRET = os.environ.get("GITHUB_OAUTH_CLIENT_SECRET", "")
PUBLIC_BASE = os.environ.get("OPENHANDS_PUBLIC_BASE_URL", "").rstrip("/")

ALLOWED_LOGINS: set[str] = {
    s.strip().lower()
    for s in os.environ.get("OPENHANDS_ALLOWED_GITHUB_LOGINS", "").split(",")
    if s.strip()
}
ALLOWED_REDIRECT_SCHEMES: set[str] = {
    s.strip().lower()
    for s in os.environ.get(
        "OPENHANDS_OAUTH_REDIRECT_ALLOWED_SCHEMES", "oh,https"
    ).split(",")
    if s.strip()
}

JWT_ALG = "HS256"
JWT_TTL_SECONDS = 30 * 24 * 60 * 60  # 30 days
STATE_TTL_SECONDS = 10 * 60  # legacy default (Fix A: the live value now comes
# from oauth_config.state_ttl_seconds(), read lazily per-request in github_login()
# so OPENHANDS_OAUTH_STATE_TTL_SECONDS can change at restart — PRD §1.1).
GITHUB_OAUTH_SCOPES = "repo,read:org"


# ── File-backed CSRF state store (Fix D, T-OH-S4). ───────────────────────────
# The former in-process ``_state_store`` dict is replaced by
# ``oauth_state_store`` — one 0600 file per state token under
# OPENHANDS_OAUTH_STATE_DIR (default ~/.openhands/oauth_state/) with a
# write-through LRU(256) on top. In-flight logins now survive a container
# restart (PRD §1.5 / §0.1). ``github_login`` puts state via
# ``oauth_state_store.put``; ``github_callback`` consumes it via
# ``oauth_state_store.pop`` (destructive, exactly-once); GC stays lazy on login.


def _gc_states() -> None:
    """Drop expired CSRF state entries. Called lazily on each login."""
    oauth_state_store.gc()


def _mint_jwt(numeric_id: int, login: str) -> str:
    if not JWT_SECRET:
        raise RuntimeError(
            "OPENHANDS_JWT_SECRET is empty — refusing to mint a JWT. "
            "Generate one with `openssl rand -hex 64` and set in env."
        )
    now = int(time.time())
    payload = {
        "sub": f"github:{numeric_id}",
        "login": login,
        "iat": now,
        "exp": now + JWT_TTL_SECONDS,
    }
    return jwt.encode(payload, JWT_SECRET, algorithm=JWT_ALG)


def _validate_redirect(redirect: str) -> str:
    """Allow-list redirect schemes to prevent open-redirect."""
    if not redirect:
        raise HTTPException(400, "Missing redirect parameter")
    parsed = urlparse(redirect)
    scheme = (parsed.scheme or "").lower()
    if scheme not in ALLOWED_REDIRECT_SCHEMES:
        raise HTTPException(400, f"Redirect scheme not allowed: {scheme!r}")
    return redirect


# ── Auth router (mounted at app root by app.py overlay) ──────────────────────
auth_router = APIRouter()


@auth_router.get("/auth/github/login")
async def github_login(redirect: str):
    """Begin GitHub OAuth flow. Returns 302 to github.com authorize endpoint."""
    if not CLIENT_ID:
        raise HTTPException(500, "GITHUB_OAUTH_CLIENT_ID not configured")
    if not PUBLIC_BASE:
        raise HTTPException(500, "OPENHANDS_PUBLIC_BASE_URL not configured")

    redirect = _validate_redirect(redirect)
    _gc_states()

    state = csprng.token_urlsafe(32)
    oauth_state_store.put(
        state, redirect, time.time() + oauth_config.state_ttl_seconds()
    )

    callback_url = f"{PUBLIC_BASE}/auth/github/callback"
    params = {
        "client_id": CLIENT_ID,
        "redirect_uri": callback_url,
        "scope": GITHUB_OAUTH_SCOPES,
        "state": state,
        "allow_signup": "false",
    }
    return RedirectResponse(
        f"https://github.com/login/oauth/authorize?{urlencode(params)}",
        status_code=302,
    )


@auth_router.get("/auth/github/callback")
async def github_callback(code: str, state: str):
    """Complete GitHub OAuth flow. Mints JWT on success; redirects with token."""
    entry = oauth_state_store.pop(state)
    if entry is None:
        raise HTTPException(400, "Invalid or expired state")
    redirect, expires_at = entry
    if expires_at < time.time():
        raise HTTPException(400, "Expired state")

    async with httpx.AsyncClient(timeout=10) as client:
        token_resp = await client.post(
            "https://github.com/login/oauth/access_token",
            headers={"Accept": "application/json"},
            data={
                "client_id": CLIENT_ID,
                "client_secret": CLIENT_SECRET,
                "code": code,
            },
        )
        try:
            token_data = token_resp.json()
        except Exception as e:
            raise HTTPException(502, f"Bad token response from GitHub: {e}")
        access_token = token_data.get("access_token")
        if not access_token:
            err = token_data.get("error", "no_token")
            raise HTTPException(400, f"OAuth failed: {err}")

        user_resp = await client.get(
            "https://api.github.com/user",
            headers={
                "Authorization": f"Bearer {access_token}",
                "Accept": "application/vnd.github+json",
            },
        )
        if user_resp.status_code != 200:
            raise HTTPException(502, "Could not fetch GitHub user")
        user = user_resp.json()
        login_raw = user.get("login") or ""
        login = login_raw.lower()
        numeric_id = user.get("id")
        if not login or not isinstance(numeric_id, int):
            raise HTTPException(502, "GitHub /user response missing login/id")

    # Allow-list semantics: empty env = OPEN (anyone with a GitHub account can
    # sign in). Non-empty env = strict allow-list. The PocketHands envfile
    # documents this and the deploy runbook explains the cost/security trade.
    if ALLOWED_LOGINS and login not in ALLOWED_LOGINS:
        logger.warning(
            "oauth_rejected login=%s id=%s reason=not_in_allow_list size=%d",
            login,
            numeric_id,
            len(ALLOWED_LOGINS),
        )
        sep = "&" if "?" in redirect else "?"
        return RedirectResponse(
            f"{redirect}{sep}error=not_allowed&login={login}",
            status_code=302,
        )
    elif not ALLOWED_LOGINS:
        logger.info(
            "oauth_open_signin login=%s id=%s (no allow-list configured)",
            login,
            numeric_id,
        )

    # TODO(pockethands §5.3 follow-up): persist `access_token` into the user's
    # SecretsStore as a GitHub ProviderToken so OpenHands' built-in git ops
    # (clone / push / open-pr) can act as the GitHub user. For v1 we let
    # the user set this up via Settings → Integrations in the OpenHands UI
    # after signing in.

    token = _mint_jwt(numeric_id, login)
    sep = "&" if "?" in redirect else "?"
    logger.info("OAuth ok: login=%s id=%s", login, numeric_id)
    return RedirectResponse(f"{redirect}{sep}token={token}", status_code=302)


# ── UserAuth implementation ──────────────────────────────────────────────────
@dataclass
class GitHubOAuthUserAuth(DefaultUserAuth):
    """JWT-Bearer UserAuth provider for OpenHands.

    Delegates everything except identity to DefaultUserAuth, so per-user
    Settings/Secrets stores are keyed on our `github:<numeric_id>` user_id
    and OpenHands' existing per-user file isolation Just Works.
    """

    _user_id: str | None = field(default=None)
    _login: str | None = field(default=None)
    _access_token: SecretStr | None = field(default=None)

    async def get_user_id(self) -> str | None:
        return self._user_id

    async def get_user_email(self) -> str | None:
        # We don't request the user:email scope; could be added later.
        return None

    async def get_access_token(self) -> SecretStr | None:
        # The JWT minted by the callback is the bearer token, NOT a GitHub PAT.
        # Provider-token wiring (for git ops) is the TODO above.
        return self._access_token

    def get_auth_type(self) -> AuthType | None:
        return AuthType.BEARER

    @classmethod
    async def get_instance(cls, request: Request) -> UserAuth:
        # PocketHands v5-fix2 — webhook bearer-bypass.
        #
        # The agent-server inside each sandbox calls back to /api/v1/webhooks/*
        # (e.g. on_conversation_update). It is a server-to-server caller: it
        # authenticates via `X-Session-API-Key` (handled by Depends(valid_sandbox)
        # on the route) and has no JWT to put in `Authorization: Bearer`. Without
        # this bypass every webhook callback 401s on "Missing Bearer token",
        # which silently breaks the chat path (the assistant reply never
        # surfaces; see /Users/bigsms/notes/openhandapp/T-C3-401-DIAG.md for
        # the iter-005 root-cause investigation).
        #
        # Bypass conditions (ALL must hold — fail-closed otherwise):
        #   (a) path starts with /api/v1/webhooks/, AND
        #   (b) request.state.user_context is set by valid_sandbox, AND
        #   (c) user_context.get_user_id() returns a non-empty string.
        #
        # (b) requires sandbox_info.created_by_user_id to be non-None, which in
        # turn requires the docker_sandbox_service v5-fix2 overlay that threads
        # OH_CREATED_BY_USER_ID_0 through the container env. If user_context is
        # absent (e.g. pre-v5-fix2 sandboxes), we fall through to the bearer
        # check and the caller still 401s — no silent authentication of
        # unidentified callers.
        if request.url.path.startswith("/api/v1/webhooks/"):
            user_ctx = getattr(request.state, "user_context", None)
            if user_ctx is not None:
                real_user_id = await user_ctx.get_user_id()
                if real_user_id:
                    return cls(
                        _user_id=real_user_id,
                        _login=None,
                        _access_token=None,
                    )
            # fall through to bearer check below → 401 if no JWT

        auth_header = request.headers.get("Authorization", "")
        if not auth_header.lower().startswith("bearer "):
            raise HTTPException(401, "Missing Bearer token")
        token = auth_header[len("Bearer "):].strip()
        if not JWT_SECRET:
            raise HTTPException(500, "OPENHANDS_JWT_SECRET not configured")
        try:
            payload = jwt.decode(token, JWT_SECRET, algorithms=[JWT_ALG])
        except jwt.ExpiredSignatureError:
            raise HTTPException(401, "Token expired")
        except jwt.InvalidTokenError as e:
            raise HTTPException(401, f"Invalid token: {e}")
        sub = payload.get("sub")
        login = payload.get("login")
        if not isinstance(sub, str) or not sub.startswith("github:"):
            raise HTTPException(401, "Malformed token: bad sub")
        return cls(_user_id=sub, _login=login, _access_token=SecretStr(token))

    @classmethod
    async def get_for_user(cls, user_id: str) -> UserAuth:
        # Used for non-request-bound work (e.g. background hooks). user_id must
        # already be in the canonical `github:<id>` form.
        if not user_id.startswith("github:"):
            raise ValueError(f"Bad user_id for GitHubOAuthUserAuth: {user_id!r}")
        return cls(_user_id=user_id, _login=None, _access_token=None)
