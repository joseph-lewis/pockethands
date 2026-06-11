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

import json
import logging
import os
import re
import secrets as csprng
import time
from dataclasses import dataclass, field
from urllib.parse import quote, urlencode, urlparse

import httpx
import jwt
from fastapi import APIRouter, HTTPException, Request, Response
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse
from fastapi.templating import Jinja2Templates
from pydantic import SecretStr

from openhands.app_server.user_auth.default_user_auth import DefaultUserAuth
from openhands.app_server.user_auth.user_auth import AuthType, UserAuth
from openhands.server.auth import (
    identity_aliases,
    oauth_config,
    oauth_state_store,
    provider_token_store,
    refresh_tokens,
)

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


def _mint_jwt(
    canonical_user_id: str,
    login: str,
    auth_provider: str,
    auth_provider_id: str,
) -> str:
    """Mint a PocketHands access JWT (PRD §2.2).

    ``canonical_user_id`` is the canonical identity (``<provider>:<id>``) that
    the alias lookup resolved to — it is written VERBATIM as the ``sub`` claim
    and is the single value every downstream path-construction call consumes.
    NEVER reconstruct ``sub`` as ``f"github:{...}"`` here; the caller already
    resolved the canonical id (which may belong to a different provider after
    aliasing). ``auth_provider`` / ``auth_provider_id`` record the provider used
    THIS session — informational only (surfaced in ``/auth/whoami``), NEVER read
    by ``get_user_id()`` or any per-user file-access code (PRD §1.1).
    """
    if not JWT_SECRET:
        raise RuntimeError(
            "OPENHANDS_JWT_SECRET is empty — refusing to mint a JWT. "
            "Generate one with `openssl rand -hex 64` and set in env."
        )
    now = int(time.time())
    payload = {
        "sub": canonical_user_id,
        "auth_provider": auth_provider,
        "auth_provider_id": auth_provider_id,
        "login": login,
        "iat": now,
        "exp": now + JWT_TTL_SECONDS,
    }
    return jwt.encode(payload, JWT_SECRET, algorithm=JWT_ALG)


def _numeric_id_from_user_id(user_id: str) -> int | None:
    """Extract the numeric GitHub id from a canonical ``github:<id>`` user_id.

    The JWT ``sub`` (and the refresh-token's out-of-band user-id prefix) is
    ``github:<numeric_id>`` (PRD §1.1). ``/auth/github/refresh`` needs the
    numeric id back to re-mint the access JWT. Returns ``None`` for any value
    that isn't a clean ``github:<digits>`` so a malformed/forged user-id can
    never reach :func:`_mint_jwt`.
    """
    prefix = "github:"
    if not isinstance(user_id, str) or not user_id.startswith(prefix):
        return None
    tail = user_id[len(prefix):]
    if not tail.isdigit():
        return None
    return int(tail)


#: Canonical user-id shape the JWT ``sub`` (and the ``get_for_user`` user-id)
#: may take. PRD §1.1 ships exactly two primary providers — GitHub and GitLab —
#: so a canonical id is ``github:<digits>`` OR ``gitlab:<digits>``. T-LE-S20
#: widens ``get_instance`` / ``get_for_user`` from the github-only prefix check
#: to this set: without it a GitLab-primary user (canonical ``gitlab:<id>``)
#: 401s on every authenticated request — their JWT carries ``sub=gitlab:<id>``
#: after the alias-aware mint, so the login-with-either feature is unusable for
#: them (recon ``docs/test-reports/2026-05-28-login-with-either-recon.md``
#: §"get_instance"; AC-11). Anchored (``\A``/``\Z``) and digits-only so a forged
#: or traversal ``sub`` (``github:../../etc``, ``gitlab:``) is STILL rejected —
#: that rejection is the malformed-token isolation guard (AC-11 assertion 4).
#: The set stays deliberately closed to two members; a future provider PRD
#: extends this regex rather than opening it to arbitrary ``[a-z]+:`` prefixes.
_CANONICAL_SUB_RE = re.compile(r"\A(?:github|gitlab):[0-9]+\Z")


def _validate_redirect(redirect: str) -> str:
    """Allow-list redirect schemes to prevent open-redirect."""
    if not redirect:
        raise HTTPException(400, "Missing redirect parameter")
    parsed = urlparse(redirect)
    scheme = (parsed.scheme or "").lower()
    if scheme not in ALLOWED_REDIRECT_SCHEMES:
        raise HTTPException(400, f"Redirect scheme not allowed: {scheme!r}")
    return redirect


# ── Friendly retry surface (Fix B, T-OH-S5). ─────────────────────────────────
# The callback used to dead-end on a raw `{"detail":"Expired state"}` JSON
# page whenever state expired/missing or GitHub failed — the exact failure
# traced in PRD §0.1. Fix B renders a branded HTML page instead (inline CSS,
# no JS, no external requests so it paints in the in-app Chrome Custom Tab),
# carrying the user's original `redirect` in a single-click "Try again" form
# that POSTs to /auth/github/restart and bounces straight back into /login.
_TEMPLATES_DIR = os.path.join(os.path.dirname(__file__), "templates")
_templates = Jinja2Templates(directory=_TEMPLATES_DIR)

# Human-language summaries shown on the error page. Deliberately vague about
# internals (PRD §1.2) — operator detail stays in the server logs; the user
# sees a calm next step.
_ERR_INVALID_STATE = (
    "We couldn't verify this sign-in link. It may have already been used or "
    "opened in a different browser. Please head back to PocketHands and start "
    "sign-in again."
)
_ERR_EXPIRED_STATE = (
    "Your sign-in took a little longer than the secure window allows, so the "
    "link expired. No problem — tap the button below to try again."
)
_ERR_GITHUB = (
    "We couldn't finish signing you in with GitHub. This is usually temporary "
    "— please try again."
)
_ERR_NOT_ALLOWED = (
    "The GitHub account “{login}” isn't authorized for this "
    "PocketHands instance. If you have access through a different account, "
    "you can try again."
)
_ERR_BAD_REDIRECT = (
    "We couldn't safely return you to PocketHands. Please open the app and "
    "start sign-in again from there."
)


def _render_oauth_error(
    *, error_summary: str, redirect: str, can_retry: bool
) -> HTMLResponse:
    """Render the branded OAuth error page (Fix B, T-OH-S5).

    Status 200 (NOT 4xx) so the in-app Chrome Custom Tab paints OUR page
    rather than its own "site can't be reached" overlay (PRD §1.2). The
    template is pure HTML + inline CSS — no JavaScript, no external requests
    — and autoescapes ``error_summary`` / ``redirect`` (Starlette default),
    so a hostile redirect cannot inject markup. ``can_retry`` is forced off
    when no ``redirect`` is available (there'd be nothing to retry into).
    """
    html = _templates.env.get_template("oauth_error.html").render(
        error_summary=error_summary,
        redirect=redirect or "",
        can_retry=bool(can_retry and redirect),
    )
    return HTMLResponse(content=html, status_code=200)


def _render_oauth_success(deeplink_url: str) -> HTMLResponse:
    """Render the branded "Signed in — return to PocketHands" interstitial.

    Fix (2026-05-28 deploy-plan §"Sign-in couldn't complete"): the
    OAuth/link callbacks used to ``302 → oh://auth/callback?token=…``
    directly. On Android Chrome that 302 sometimes (a) fires the deeplink
    AND (b) leaves the browser tab parked on the consumed callback URL.
    When the user navigates back from the tab to recover, the second
    request hits the now-already-popped ``oauth_state_store`` entry and
    falls into ``_render_oauth_error(_ERR_INVALID_STATE)`` — the
    "Sign-in couldn't complete" page the user reported in screenshot 1
    of the bug write-up, **even though the sign-in actually succeeded**.

    This helper replaces that 302 with a **200 OK HTML interstitial**
    that:

    1. Carries an immediate ``<meta http-equiv="refresh" content="0;url=…">``
       to the same ``oh://`` deeplink the 302 used to send. This is the
       authoritative deeplink trigger and works with JavaScript disabled.
    2. ALSO fires the deeplink via ``window.location.replace(…)`` in an
       inline ``<script>`` for the faster path on JS-enabled clients.
       ``location.replace`` (not ``.href=``) is used so the consumed
       callback URL is NOT pushed onto the browser's back stack — if the
       user does end up back in the tab, ``back`` returns them to
       whatever came BEFORE the OAuth dance, not into the consumed
       callback URL that would render the misleading error page.
    3. Shows a calm "Signed in — return to PocketHands" success card so
       if the deeplink hand-off fails entirely (custom-scheme handler
       not registered, app uninstalled, etc.) the user has a clear
       graceful next step instead of a confused empty/error tab.

    Security/cache notes:

    * The interstitial body contains the JWT and refresh token (they're
      in the ``deeplink_url`` query string, same as today's 302). We set
      ``Cache-Control: no-store`` so no browser / proxy / CDN caches
      this response — a regression-free improvement over the previous
      302 which had no cache-control at all (status_code=302 carries
      headers but FastAPI's default doesn't set no-store).
    * Jinja autoescapes ``deeplink_url`` in the ``<meta refresh>`` URL
      (HTML attribute context). The inline ``<script>`` receives the
      JSON-encoded form (``deeplink_url_json``) via ``|safe`` because
      JSON's escape rules are stricter than HTML's for JS-string
      context, so passing it raw would be wrong — and double-escaping
      via the Jinja autoescaper would corrupt the string. The JSON
      escape is performed in Python (``json.dumps``) on a controlled
      input we built ourselves (no untrusted user content reaches
      this codepath; ``redirect`` was already validated against the
      ``oh,https`` allow-list earlier in the callback).
    """
    # ``json.dumps`` is exactly the JS-string escape we need: it quotes the
    # string, escapes embedded quotes, and (critically) escapes ``</`` so a
    # token whose base64 happens to contain ``</script>`` cannot break out
    # of the inline script context.
    # In-app auth-session fast path (re-opened deeplink bug, 2026-05-30).
    # The 200 HTML interstitial relies on JS/<meta refresh> to fire the oh://
    # deeplink, which the app's flutter_web_auth_2 Custom Tab does NOT reliably
    # intercept -> the tab parks on the success page and the user must tap X.
    # A Custom Tab DOES reliably intercept a top-level 302 to its registered
    # callbackUrlScheme. So when the app marks itself with client=app in the
    # redirect, 302 straight to the deeplink (auto-closes the tab, returns to
    # the app). Plain browsers (no marker) still get the interstitial, keeping
    # the 2026-05-28 "Sign-in couldn't complete" fix intact.
    if _redirect_is_app_client(deeplink_url):
        return RedirectResponse(
            url=deeplink_url,
            status_code=302,
            headers={"Cache-Control": "no-store"},
        )

    deeplink_url_json = json.dumps(deeplink_url)
    html = _templates.env.get_template("oauth_success.html").render(
        deeplink_url=deeplink_url,
        deeplink_url_json=deeplink_url_json,
    )
    return HTMLResponse(
        content=html,
        status_code=200,
        headers={"Cache-Control": "no-store"},
    )


def _redirect_is_app_client(deeplink_url: str) -> bool:
    """True if the deeplink carries the client=app marker (in-app Custom Tab
    session). Parse failures degrade to False -> safe interstitial path."""
    try:
        from urllib.parse import parse_qs, urlparse

        return "app" in parse_qs(urlparse(deeplink_url).query).get("client", [])
    except Exception:  # noqa: BLE001 — never break sign-in on a parse error.
        return False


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
async def github_callback(
    request: Request, code: str | None = None, state: str | None = None
):
    """Complete GitHub OAuth flow. Mints JWT on success; redirects with token.

    Fix B (T-OH-S5): every error path now renders the branded friendly-retry
    page (200 text/html via :func:`_render_oauth_error`) instead of raising
    raw-JSON HTTPExceptions — so a 2FA-delayed user gets single-click recovery
    rather than the dead-end traced in PRD §0.1. ``code`` / ``state`` are
    optional so a *missing* query param renders the page too (FastAPI would
    otherwise 422 before this handler runs).

    Fix C (T-OH-S6): on the happy path we ALSO mint a PocketHands refresh
    token and append ``&refresh=<rt>`` to the redirect so the app can renew
    its access JWT silently (PRD §1.3). ``request`` is injected (not a query
    param) to record the caller's user-agent / IP on the stored token; older
    app builds simply ignore the extra param (PRD §2.5 BC contract).
    """
    # Missing or unknown/already-consumed state: no redirect to recover into,
    # so the page asks the app to restart sign-in (no retry button).
    if not state:
        return _render_oauth_error(
            error_summary=_ERR_INVALID_STATE, redirect="", can_retry=False
        )
    entry = oauth_state_store.pop(state)
    if entry is None:
        # Custom Tab double-request: the FIRST callback hit already consumed
        # this state and signed the user in. Re-emit the SAME success deeplink
        # instead of the scary "Sign-in couldn't complete" page (2026-05-30
        # deeplink double-request fix). Only a state we just minted a token
        # for is in this cache, so this never weakens CSRF.
        replay = oauth_state_store.consume_success(state)
        if replay is not None:
            logger.info("OAuth callback replay for already-consumed state — re-emitting success deeplink")
            return _render_oauth_success(replay)
        return _render_oauth_error(
            error_summary=_ERR_INVALID_STATE, redirect="", can_retry=False
        )
    redirect, expires_at = entry
    if expires_at < time.time():
        return _render_oauth_error(
            error_summary=_ERR_EXPIRED_STATE, redirect=redirect, can_retry=True
        )
    if not code:
        return _render_oauth_error(
            error_summary=_ERR_GITHUB, redirect=redirect, can_retry=True
        )

    try:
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
            except Exception:
                logger.warning("oauth token-exchange: non-JSON response from GitHub")
                return _render_oauth_error(
                    error_summary=_ERR_GITHUB, redirect=redirect, can_retry=True
                )
            access_token = token_data.get("access_token")
            if not access_token:
                logger.warning(
                    "oauth token-exchange failed: %s",
                    token_data.get("error", "no_token"),
                )
                return _render_oauth_error(
                    error_summary=_ERR_GITHUB, redirect=redirect, can_retry=True
                )

            user_resp = await client.get(
                "https://api.github.com/user",
                headers={
                    "Authorization": f"Bearer {access_token}",
                    "Accept": "application/vnd.github+json",
                },
            )
            if user_resp.status_code != 200:
                logger.warning("oauth /user fetch failed: %s", user_resp.status_code)
                return _render_oauth_error(
                    error_summary=_ERR_GITHUB, redirect=redirect, can_retry=True
                )
            user = user_resp.json()
            login_raw = user.get("login") or ""
            login = login_raw.lower()
            numeric_id = user.get("id")
            if not login or not isinstance(numeric_id, int):
                logger.warning("oauth /user response missing login/id")
                return _render_oauth_error(
                    error_summary=_ERR_GITHUB, redirect=redirect, can_retry=True
                )
    except httpx.HTTPError as e:
        logger.warning("oauth upstream HTTP error: %s", e)
        return _render_oauth_error(
            error_summary=_ERR_GITHUB, redirect=redirect, can_retry=True
        )

    # Allow-list semantics: empty env = OPEN (anyone with a GitHub account can
    # sign in). Non-empty env = strict allow-list. The PocketHands envfile
    # documents this and the deploy runbook explains the cost/security trade.
    # Fix B: a rejection now renders the friendly page (in HTML) rather than a
    # `?error=not_allowed` redirect, with retry so the user can try a different
    # account.
    if ALLOWED_LOGINS and login not in ALLOWED_LOGINS:
        logger.warning(
            "oauth_rejected login=%s id=%s reason=not_in_allow_list size=%d",
            login,
            numeric_id,
            len(ALLOWED_LOGINS),
        )
        return _render_oauth_error(
            error_summary=_ERR_NOT_ALLOWED.format(login=login),
            redirect=redirect,
            can_retry=True,
        )
    elif not ALLOWED_LOGINS:
        logger.info(
            "oauth_open_signin login=%s id=%s (no allow-list configured)",
            login,
            numeric_id,
        )

    # T-PH-GH1 (PocketHands §5.3): persist `access_token` into the user's
    # per-user provider_tokens.json as the `github` ProviderToken so
    # OpenHands' built-in git ops (repo list / clone / push / open-pr) can
    # act as the GitHub user.
    #
    # Why this is required: get_provider_tokens() (below) reads ONLY from
    # provider_token_store (provider_tokens.json). For a GitHub-PRIMARY user
    # the OAuth callback used to leave that file without a `github` key (the
    # access token lived only in the short-lived OAuth exchange), so
    # GET /api/v1/git/repositories/search?provider=github 403'd
    # ("No github token connected") and NO GitHub repos ever loaded for the
    # user — only a linked GitLab account showed up. Mirrors exactly what the
    # GitLab link callback already does for the `gitlab` key.
    #
    # Best-effort: a store write failure must NOT block sign-in. The JWT is a
    # fully working login on its own; a missing github token only degrades the
    # repo list (recoverable on the next sign-in / token refresh), so we log
    # and continue rather than 500 the OAuth callback.
    #
    # Wire shape matches provider_token_store's documented `github` block
    # ({"token", "user_id", "host"}) so upstream's GitHubService reads it
    # via the standard ProviderToken contract.
    try:
        provider_token_store.set_provider_token(
            f"github:{numeric_id}",
            # Literal "github" (the provider_tokens.json key) rather than
            # importing linked_providers.GITHUB_PROVIDER_KEY — avoids an
            # import cycle and the on-disk key is contractually "github".
            "github",
            {
                "token": access_token,
                "user_id": str(numeric_id),
                "host": "github.com",
            },
        )
    except Exception as e:  # noqa: BLE001 — never block sign-in on a store error.
        logger.warning(
            "github provider-token persist failed for github:%s: %s",
            numeric_id,
            e,
        )

    # T-LE-S9: resolve the canonical identity via the alias table BEFORE
    # minting (PRD §2.2 / §2.3 SIGN-IN PATH step 3). For the ~all existing
    # GitHub-primary users github:<id> is self-aliased (no row), so
    # resolve_canonical returns it verbatim — no behaviour change. A user who
    # linked GitHub as a SECONDARY provider resolves to their ORIGINAL
    # canonical (e.g. gitlab:<id>), so the JWT `sub` lands them back in the
    # same account ("login with either", §0 Scenario A/B). A corrupt alias
    # table is a HARD 503 — NEVER a silent fall-through to canonical =
    # auth-provider-id (PRD §1.3 silent-merge landmine; §7 oracle guidance).
    candidate_user_id = f"github:{numeric_id}"
    try:
        canonical_user_id = identity_aliases.resolve_canonical(candidate_user_id)
    except identity_aliases.IdentityAliasCorruptedError:
        logger.error(
            "identity alias table unreadable; refusing to mint JWT for %s "
            "(restore from identity_aliases.json.bak.<ts>)",
            candidate_user_id,
        )
        return JSONResponse(
            {"error": "identity_table_unavailable"}, status_code=503
        )
    token = _mint_jwt(
        canonical_user_id,
        login,
        auth_provider="github",
        auth_provider_id=candidate_user_id,
    )

    # Fix C (T-OH-S6): pair the access JWT with a PocketHands refresh token so
    # the Flutter app can renew silently before the 30-day JWT expires (PRD
    # §1.3). Best-effort: a refresh-store failure must NOT block sign-in — the
    # JWT alone is a fully working login (today's behavior), and the BC
    # contract (PRD §2.5) lets old/degraded clients run without `refresh`.
    user_id = f"github:{numeric_id}"
    user_agent = request.headers.get("user-agent", "")
    ip = request.client.host if request.client else ""
    refresh_part = ""
    try:
        refresh_wire, _ = refresh_tokens.mint(user_id, user_agent, ip)
        refresh_part = f"&refresh={refresh_wire}"
    except Exception as e:  # noqa: BLE001 — degrade to JWT-only on any RT error.
        logger.warning("refresh-token mint failed for %s: %s", user_id, e)

    sep = "&" if "?" in redirect else "?"
    logger.info("OAuth ok: login=%s id=%s refresh=%s", login, numeric_id, bool(refresh_part))
    # 2026-05-28 fix: render the success interstitial (200 HTML + <meta refresh>
    # + JS deeplink fire) instead of 302ing directly to ``oh://…``. The 302
    # path can leave Chrome on Android parked on the consumed callback URL,
    # which the user then accidentally re-requests on back-navigation and
    # sees the "Sign-in couldn't complete" page. See _render_oauth_success
    # docstring for the full reasoning.
    deeplink_url = f"{redirect}{sep}token={token}{refresh_part}"
    # Cache the success deeplink so a Custom Tab double-request (which would
    # find the state already consumed) re-emits THIS deeplink instead of the
    # "Sign-in couldn't complete" page (2026-05-30 deeplink double-request fix).
    oauth_state_store.record_success(state, deeplink_url)
    return _render_oauth_success(deeplink_url)


@auth_router.post("/auth/github/restart")
async def github_restart(request: Request):
    """Friendly-retry button target (Fix B, T-OH-S5).

    Reads the ``redirect`` the error page preserved in its hidden form field,
    re-validates it through the same allow-list as ``/auth/github/login``,
    and 302s straight back into the login flow — single-click recovery. A
    redirect that fails validation re-renders the friendly page WITHOUT a
    retry button (the app must restart sign-in itself). ``Cache-Control:
    no-store`` on every response so the (possibly sensitive) redirect never
    lands in a browser/proxy cache (PRD §1.2). POST (not GET) keeps the
    redirect out of the URL bar / history.
    """
    form = await request.form()
    redirect = (form.get("redirect") or "").strip()
    try:
        validated = _validate_redirect(redirect)
    except HTTPException:
        resp = _render_oauth_error(
            error_summary=_ERR_BAD_REDIRECT, redirect=redirect, can_retry=False
        )
        resp.headers["Cache-Control"] = "no-store"
        return resp

    login_url = f"/auth/github/login?redirect={quote(validated, safe='')}"
    resp = RedirectResponse(login_url, status_code=302)
    resp.headers["Cache-Control"] = "no-store"
    return resp


# ── Refresh + logout endpoints (Fix C part 2, T-OH-S7). ──────────────────────
# The 30-day access JWT is now paired with a long-lived PocketHands refresh
# token (minted in the callback, T-OH-S6). These two routes let the Flutter
# app renew its JWT silently before expiry and revoke every device on logout:
#
#   POST /auth/github/refresh   — anonymous; body {"refresh_token": "<rt>"}.
#       Verifies + rotates the refresh token (old one dies, fresh one issued)
#       and returns a new access JWT. PRD §1.3 response shape.
#   POST /api/v1/auth/logout    — Bearer-JWT-gated; revokes ALL of the caller's
#       refresh tokens so any other signed-in device must re-OAuth. 204.


@auth_router.post("/auth/github/refresh")
async def github_refresh(request: Request):
    """Rotate a refresh token for a fresh access JWT (Fix C part 2, T-OH-S7).

    Anonymous (no Bearer header) — the refresh token in the body IS the
    credential (PRD §1.3 / test ``test_refresh_anonymous_no_jwt_required``).
    On success rotates the token (the old one is invalidated, a new one
    minted under the same 365-day hard cap) and returns::

        {"access_token": "<jwt>", "refresh_token": "<new_rt>", "expires_in": 2592000}

    Any failure (missing / malformed / invalid / expired / revoked / unknown
    user) collapses to ``401 {"error": "invalid_refresh_token"}`` — no detail
    leak about which check failed. A disk-write failure during rotation is
    surfaced as ``503`` with the OLD token still valid (rotation invariant,
    PRD §1.3) so the client can retry without being logged out.

    The re-minted JWT carries the same ``sub`` (``github:<id>``) but an empty
    ``login`` claim: the login handle isn't persisted on the refresh token
    (PRD §1.3 schema), and ``sub`` is the authoritative identity — ``login``
    is cosmetic/logging only (see ``GitHubOAuthUserAuth.get_instance``).
    """
    try:
        body = await request.json()
    except Exception:  # noqa: BLE001 — empty/non-JSON body → invalid request.
        body = None
    rt = body.get("refresh_token") if isinstance(body, dict) else None
    if not isinstance(rt, str) or not rt:
        return JSONResponse({"error": "invalid_refresh_token"}, status_code=401)

    verified = refresh_tokens.verify(rt)
    if verified is None:
        return JSONResponse({"error": "invalid_refresh_token"}, status_code=401)
    user_id, _entry = verified
    # Provider-agnostic since 2026-06-11: the refresh token's stored ``user_id``
    # IS the canonical identity the JWT ``sub`` must carry. Accept any canonical
    # ``github:<id>`` OR ``gitlab:<id>`` (the same closed set ``get_instance``
    # honours via ``_CANONICAL_SUB_RE``). Before this, the endpoint hard-coded
    # the GitHub-only ``_numeric_id_from_user_id`` guard, so a GitLab-primary
    # user's refresh token 401'd here — which (combined with the GitLab callback
    # not minting one at all) is exactly why GitLab users got the "session
    # expired" bounce. A malformed/forged ``user_id`` still fails closed.
    if not _CANONICAL_SUB_RE.match(user_id):
        return JSONResponse({"error": "invalid_refresh_token"}, status_code=401)

    user_agent = request.headers.get("user-agent", "")
    ip = request.client.host if request.client else ""
    try:
        rotated = refresh_tokens.rotate(rt, user_agent, ip)
    except Exception as e:  # noqa: BLE001 — persist failure: old RT stays valid.
        logger.warning("refresh-token rotate failed for %s: %s", user_id, e)
        return JSONResponse({"error": "refresh_unavailable"}, status_code=503)
    if rotated is None:
        # Lost a rotation race (token consumed between verify and rotate) or
        # otherwise no longer valid — treat as an invalid refresh attempt.
        return JSONResponse({"error": "invalid_refresh_token"}, status_code=401)
    new_wire, _new_entry = rotated

    # Re-mint with ``sub`` = the canonical user_id verbatim (NEVER reconstructed
    # as ``github:<...>`` — that would mislabel a GitLab/aliased user). The
    # session's ``auth_provider`` is derived from the canonical prefix so
    # ``/auth/whoami`` keeps showing the right provider after a silent refresh.
    canonical_user_id = user_id
    provider = canonical_user_id.split(":", 1)[0]
    access_token = _mint_jwt(
        canonical_user_id,
        "",
        auth_provider=provider,
        auth_provider_id=canonical_user_id,
    )
    logger.info("refresh ok: user_id=%s", user_id)
    return JSONResponse(
        {
            "access_token": access_token,
            "refresh_token": new_wire,
            "expires_in": JWT_TTL_SECONDS,
        }
    )


@auth_router.post("/api/v1/auth/logout", status_code=204)
async def github_logout(request: Request):
    """Revoke ALL of the caller's refresh tokens (Fix C part 2, T-OH-S7).

    Bearer-JWT-gated: signing out on one device invalidates every other
    device's silent refresh (defense-in-depth, PRD §1.3 / §2.4). Auth runs
    through :meth:`GitHubOAuthUserAuth.get_instance`, the module's canonical
    JWT path — a missing/invalid ``Authorization: Bearer`` header raises 401
    there before any revocation (test ``test_logout_requires_jwt``). The
    revoke is scoped to the JWT-derived ``user_id`` only, so one user's
    logout never touches another user's tokens (test
    ``test_logout_other_users_unaffected``). Returns 204 (idempotent — zero
    tokens to revoke is still a successful logout).
    """
    auth = await GitHubOAuthUserAuth.get_instance(request)
    user_id = await auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")
    revoked = refresh_tokens.revoke_all(user_id)
    logger.info("logout: user_id=%s revoked=%d", user_id, revoked)
    return Response(status_code=204)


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
        # The git provider token (clone/push/repo-list) is sourced from
        # PocketHands' per-user provider_tokens.json via get_provider_tokens().
        return self._access_token

    async def get_provider_tokens(self):
        """Bridge PocketHands' provider_tokens.json into the upstream
        provider_tokens contract the git endpoints read (re-opened issue #12).

        The OAuth callbacks persist the access token into
        ~/.openhands/users/<user_id>/provider_tokens.json, but upstream's
        DefaultUserAuth.get_provider_tokens() reads the SEPARATE
        settings.json -> secrets_store.provider_tokens map (empty for OAuth
        users) -> GET /api/v1/git/repositories/search 403'd "Git provider
        token required" -> no repos ever loaded. We bridge at the single READ
        point: merge provider_tokens.json over the secrets store and return the
        upstream Mapping[ProviderType, ProviderToken]. Covers GitHub + GitLab,
        existing AND future users, no callback edits.

        Per-user isolation (AGENTS.md rule 3): tokens read ONLY for THIS auth
        context's own user_id (JWT sub); read() validates the <provider>:<num>
        shape and rejects path traversal. Never raises: any error logs once and
        falls back to the secrets-store value.
        """
        from openhands.app_server.integrations.provider import (
            ProviderToken,
            ProviderType,
        )

        base = await super().get_provider_tokens()
        merged: dict = dict(base) if base else {}

        user_id = await self.get_user_id()
        if not user_id:
            return merged or None

        try:
            stored = provider_token_store.read(user_id)
        except Exception:  # noqa: BLE001 — never break auth on a store error.
            logger.warning(
                "provider_token_store.read failed for %s; git tokens "
                "unavailable this request",
                user_id,
                exc_info=True,
            )
            return merged or None

        # GitLab access tokens expire ~2h. The LINK flow stored a token +
        # refresh_token but historically no expires_at, and the LOGIN flow
        # re-persists nothing -> the stored GitLab token is routinely STALE and
        # 401s the git endpoints. If a GitLab block has a refresh_token but no
        # usable expires_at, force a one-shot refresh (which backfills
        # expires_at too) and re-read, so we hand the FRESH token onward.
        gl = stored.get("gitlab") if isinstance(stored, dict) else None
        if (
            isinstance(gl, dict)
            and gl.get("refresh_token")
            and not isinstance(gl.get("expires_at"), (int, float))
        ):
            try:
                from . import gitlab_refresher

                if await gitlab_refresher.maybe_refresh(user_id, force=True):
                    stored = provider_token_store.read(user_id)
            except Exception:  # noqa: BLE001 — refresh is best-effort.
                logger.warning(
                    "gitlab force-refresh failed for %s; using stored token",
                    user_id,
                    exc_info=True,
                )

        for provider_key, payload in (stored or {}).items():
            if not isinstance(payload, dict):
                continue
            token_val = payload.get("token")
            if not token_val:
                continue
            try:
                provider_type = ProviderType(provider_key)
            except ValueError:
                continue
            merged[provider_type] = ProviderToken(
                token=SecretStr(token_val),
                user_id=payload.get("user_id"),
                host=payload.get("host"),
            )

        return merged or None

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
        if not isinstance(sub, str) or not _CANONICAL_SUB_RE.match(sub):
            raise HTTPException(401, "Malformed token: bad sub")
        return cls(_user_id=sub, _login=login, _access_token=SecretStr(token))

    @classmethod
    async def get_for_user(cls, user_id: str) -> UserAuth:
        # Used for non-request-bound work (e.g. background hooks). user_id must
        # already be in the canonical `github:<id>` or `gitlab:<id>` form
        # (PRD §1.1 — login-with-either canonical set; T-LE-S20).
        if not isinstance(user_id, str) or not _CANONICAL_SUB_RE.match(user_id):
            raise ValueError(f"Bad user_id for GitHubOAuthUserAuth: {user_id!r}")
        return cls(_user_id=user_id, _login=None, _access_token=None)
