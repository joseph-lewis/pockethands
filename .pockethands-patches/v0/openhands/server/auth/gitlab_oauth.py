"""FastAPI router for the GitLab OAuth link flow.

T-GL-S6 / PRD §1.2 + §2.2. Two endpoints:

* ``GET /auth/gitlab/link/start`` — Bearer JWT (or ``?jwt=`` query
  fallback) → 302 to ``https://gitlab.com/oauth/authorize`` with a
  signed state cookie that binds the calling ``user_id`` to the dance.
* ``GET /auth/gitlab/link/callback`` — ``code`` + ``state`` from GitLab
  → exchanges the code for an access token, fetches the GitLab
  identity, writes the per-provider entry into
  ``~/.openhands/users/<user_id>/provider_tokens.json``, then 302s back
  to the Flutter app at the saved redirect URL.

Per-user isolation (AGENTS.md rule 3 / PRD §2.3): the ``user_id`` that
the callback persists tokens against is read **only** from the signed
state cookie minted at ``link/start`` — never from a client-controlled
query / body field. The HMAC binds the cookie to the user_id, so a
callback that fires under user B's browser cannot land user A's tokens
onto user B's file (and vice versa).

Degrade path (PRD §1.5): when the GitLab OAuth credentials are not
configured (``gitlab_oauth_config.is_configured() == False``) BOTH
endpoints return 503 with the JSON body
``{"error": "gitlab_oauth_not_configured"}`` — the Flutter
linked-providers screen surfaces this as "GitLab linking is not
enabled on this server".

Logging policy (PRD §5 rule 12): each link attempt logs the
``user_id`` plus success/failure plus the GitLab username on success.
The access token, refresh token, OAuth client secret, raw state cookie
and the inbound ``?jwt=`` value are NEVER logged.
"""
from __future__ import annotations

import datetime as _dt
import logging
from typing import Optional
from urllib.parse import quote, unquote, urlencode, urlparse

import httpx
from fastapi import APIRouter, HTTPException, Request, Response, status
from fastapi.responses import JSONResponse, RedirectResponse

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from . import gitlab_oauth_config as cfg
from . import provider_token_store
from .state_cookie import (
    DEFAULT_TTL_SECONDS,
    StateCookieInvalid,
    StateCookieMisconfigured,
    mint as mint_state,
    verify as verify_state,
)

logger = logging.getLogger(__name__)

gitlab_oauth_router = APIRouter(prefix='/auth/gitlab', tags=['gitlab-oauth'])

#: Cookie holding the HMAC-signed state value (PRD §2.4 — set on
#: link/start, verified on link/callback).
STATE_COOKIE_NAME = 'gl_link_state'

#: Cookie carrying the client-supplied redirect URL across the OAuth
#: dance (the OAuth redirect can't preserve our own ``?redirect=`` query
#: param, and stuffing it into the OAuth ``state`` would break the
#: defence-in-depth comparison in §2.4 part 4).
REDIRECT_COOKIE_NAME = 'gl_link_redirect'

#: Path scope for the two link-flow cookies — restricts them to
#: ``/auth/gitlab/*`` so they aren't sent on every request to the API.
COOKIE_PATH = '/auth/gitlab'

#: Default Flutter callback URL (PRD §6 step 4) when the client omits
#: ``?redirect=`` or supplies a non-``oh://`` value.
DEFAULT_REDIRECT_URL = 'oh://auth/linked'

#: Only redirects starting with this prefix are honoured — keeps the
#: link flow from being used as an open-redirect to arbitrary HTTP(S)
#: targets. PRD §6 step 4 fixes the scheme to ``oh://``.
ALLOWED_REDIRECT_PREFIX = 'oh://'

#: GitLab OAuth scopes (PRD §2.2 step 3). ``read_user`` for identity,
#: ``read_api`` for general queries, ``read_repository`` /
#: ``write_repository`` for the agent's clone+push. Explicitly NOT
#: ``api`` (full write) — the agent never needs to delete projects.
GITLAB_OAUTH_SCOPES = 'read_user read_api read_repository write_repository'

#: Per-request timeout for outbound GitLab calls (T-GL-S6 — 10s).
GITLAB_HTTP_TIMEOUT_SECONDS = 10.0


def _unconfigured_response() -> JSONResponse:
    """Return the canonical 503 body when env vars are unset (PRD §1.5)."""
    return JSONResponse(
        status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
        content={'error': 'gitlab_oauth_not_configured'},
    )


def _http_client() -> httpx.AsyncClient:
    """Build the outbound HTTP client for GitLab calls.

    Wrapped in a module-level function so tests can monkeypatch it (via
    ``monkeypatch.setattr('openhands.server.auth.gitlab_oauth._http_client',
    ...)``) to inject an ``httpx.MockTransport``-backed client without
    having to patch the global ``httpx.AsyncClient`` class.
    """
    return httpx.AsyncClient(timeout=GITLAB_HTTP_TIMEOUT_SECONDS)


def _safe_redirect(redirect: Optional[str]) -> str:
    """Return ``redirect`` iff it parses to an ``oh://`` URL, else default.

    Open-redirect guard — without this an attacker could craft
    ``/auth/gitlab/link/start?redirect=https://evil.example`` and pivot
    the user there after a successful link. The client always wants
    ``oh://auth/linked``; anything else is dropped silently.
    """
    if isinstance(redirect, str) and redirect.startswith(
        ALLOWED_REDIRECT_PREFIX
    ):
        return redirect
    return DEFAULT_REDIRECT_URL


def _append_query(url: str, params: dict[str, str]) -> str:
    """Append ``params`` to ``url`` as additional query string."""
    sep = '&' if '?' in url else '?'
    return f'{url}{sep}{urlencode(params)}'


def _failure_redirect(redirect: str, reason: str) -> str:
    return _append_query(
        redirect,
        {'provider': 'gitlab', 'link': 'failed', 'reason': reason},
    )


def _success_redirect(redirect: str, username: str) -> str:
    return _append_query(
        redirect,
        {'provider': 'gitlab', 'link': 'ok', 'username': username},
    )


async def _user_id_from_request(request: Request) -> Optional[str]:
    """Resolve the JWT-derived ``user_id`` from ``Authorization`` only."""
    if not request.headers.get('authorization'):
        return None
    try:
        user_auth: UserAuth = await get_user_auth(request)
        return await user_auth.get_user_id()
    except HTTPException:
        return None
    except Exception:  # pragma: no cover - defensive: surface as 401
        return None


async def _user_id_for_link_start(request: Request) -> Optional[str]:
    """Resolve ``user_id`` for ``link/start`` — Authorization beats ``?jwt=``.

    PRD §2.2 step 1: the browser redirect dance cannot carry headers, so
    ``link/start`` accepts ``?jwt=<token>`` as a fallback. When BOTH the
    ``Authorization`` header AND ``?jwt=`` are present, the header wins
    (T-GL-S14). The ``?jwt=`` fallback is strictly scoped to this one
    endpoint (PRD §5 rule 11 — enforced by every other endpoint reading
    JWT from headers only).
    """
    header_user = await _user_id_from_request(request)
    if header_user:
        return header_user
    jwt_query = request.query_params.get('jwt')
    if not jwt_query:
        return None
    # Synthesize a Request whose headers carry the query JWT, so the
    # standard get_user_auth chain validates it the same way as a real
    # Bearer would be validated. Avoids re-implementing JWT verification
    # in this module (which would drift from upstream's auth code).
    new_headers = [
        (name, value)
        for (name, value) in request.scope.get('headers', [])
        if name.lower() != b'authorization'
    ]
    new_headers.append(
        (b'authorization', f'Bearer {jwt_query}'.encode('ascii'))
    )
    synthetic_scope = dict(request.scope)
    synthetic_scope['headers'] = new_headers
    # request.state is shared across the original + synthetic Request
    # via the scope dict — that's fine, get_user_auth caches into state.
    synthetic_request = Request(synthetic_scope, request.receive)
    try:
        user_auth = await get_user_auth(synthetic_request)
        return await user_auth.get_user_id()
    except HTTPException:
        return None
    except Exception:  # pragma: no cover - defensive
        return None


def _utcnow_iso() -> str:
    """Return ``now`` as an RFC-3339 ``YYYY-MM-DDTHH:MM:SSZ`` string."""
    return _dt.datetime.now(tz=_dt.timezone.utc).strftime(
        '%Y-%m-%dT%H:%M:%SZ'
    )


@gitlab_oauth_router.get('/link/start')
async def link_start(request: Request) -> Response:
    """Initiate the GitLab OAuth link flow.

    Returns 503 when not configured, 401 when no valid JWT is present
    (via header or ``?jwt=``), else a 302 to GitLab's
    ``/oauth/authorize`` carrying a signed ``state`` parameter that
    also lives in a sibling cookie for defence-in-depth at callback
    time (PRD §2.4 part 4).
    """
    if not cfg.is_configured():
        return _unconfigured_response()
    user_id = await _user_id_for_link_start(request)
    if not user_id:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail='Missing user identity',
        )
    redirect = _safe_redirect(request.query_params.get('redirect'))
    try:
        state = mint_state(user_id)
    except StateCookieMisconfigured as exc:
        logger.error(
            'gitlab link start: state cookie misconfigured: %s', exc
        )
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail='State cookie misconfigured',
        ) from exc
    params = {
        'client_id': cfg.client_id() or '',
        'redirect_uri': cfg.redirect_uri() or '',
        'response_type': 'code',
        'scope': GITLAB_OAUTH_SCOPES,
        'state': state,
    }
    target = f'{cfg.authorize_url()}?{urlencode(params, quote_via=quote)}'
    response = RedirectResponse(url=target, status_code=302)
    response.set_cookie(
        STATE_COOKIE_NAME,
        state,
        max_age=DEFAULT_TTL_SECONDS,
        path=COOKIE_PATH,
        httponly=True,
        secure=True,
        samesite='lax',
    )
    response.set_cookie(
        REDIRECT_COOKIE_NAME,
        quote(redirect, safe=''),
        max_age=DEFAULT_TTL_SECONDS,
        path=COOKIE_PATH,
        httponly=True,
        secure=True,
        samesite='lax',
    )
    logger.info('gitlab link start: user_id=%s', user_id)
    return response


@gitlab_oauth_router.get('/link/callback')
async def link_callback(request: Request) -> Response:
    """Complete the GitLab OAuth link flow.

    The signed state cookie is the sole authority for the target
    ``user_id`` (PRD §2.3 / §2.4). On any failure mode the response is
    a 302 back to the saved redirect URL with ``?provider=gitlab&link=failed
    &reason=<code>``; on success the redirect carries ``link=ok&username=<u>``
    and the link-flow cookies are cleared.
    """
    if not cfg.is_configured():
        return _unconfigured_response()
    cookie_state = request.cookies.get(STATE_COOKIE_NAME)
    query_state = request.query_params.get('state')
    code = request.query_params.get('code')
    redirect_raw = request.cookies.get(REDIRECT_COOKIE_NAME)
    redirect = (
        _safe_redirect(unquote(redirect_raw))
        if redirect_raw
        else DEFAULT_REDIRECT_URL
    )

    if not cookie_state or not query_state or cookie_state != query_state:
        logger.info(
            'gitlab link callback: state mismatch '
            '(cookie_present=%s, query_present=%s)',
            bool(cookie_state),
            bool(query_state),
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'state_mismatch'),
            status_code=302,
        )

    try:
        user_id = verify_state(cookie_state)
    except StateCookieInvalid as exc:
        logger.info('gitlab link callback: state cookie invalid: %s', exc)
        return RedirectResponse(
            url=_failure_redirect(redirect, 'state_invalid'),
            status_code=302,
        )
    except StateCookieMisconfigured as exc:
        logger.error(
            'gitlab link callback: state cookie misconfigured: %s', exc
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'server_error'),
            status_code=302,
        )

    if not code:
        logger.info(
            'gitlab link callback: missing code, user_id=%s', user_id
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'missing_code'),
            status_code=302,
        )

    # ─── Token exchange ────────────────────────────────────────────────
    try:
        async with _http_client() as client:
            token_resp = await client.post(
                cfg.token_url(),
                data={
                    'client_id': cfg.client_id() or '',
                    'client_secret': cfg.client_secret() or '',
                    'code': code,
                    'grant_type': 'authorization_code',
                    'redirect_uri': cfg.redirect_uri() or '',
                },
            )
    except httpx.TimeoutException:
        logger.info(
            'gitlab link callback: token exchange timed out, user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'network'), status_code=302
        )
    except httpx.HTTPError as exc:
        logger.info(
            'gitlab link callback: token exchange network error (%s), '
            'user_id=%s',
            type(exc).__name__,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'network'), status_code=302
        )

    if token_resp.status_code != 200:
        logger.info(
            'gitlab link callback: token exchange failed (%d), '
            'user_id=%s',
            token_resp.status_code,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'token_exchange'),
            status_code=302,
        )
    try:
        token_payload = token_resp.json()
    except ValueError:
        logger.info(
            'gitlab link callback: token exchange non-JSON, user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'token_exchange'),
            status_code=302,
        )
    access_token = token_payload.get('access_token')
    refresh_token = token_payload.get('refresh_token')
    if not access_token or not isinstance(access_token, str):
        logger.info(
            'gitlab link callback: token payload missing access_token, '
            'user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'token_exchange'),
            status_code=302,
        )

    # ─── /api/v4/user lookup ───────────────────────────────────────────
    try:
        async with _http_client() as client:
            user_resp = await client.get(
                cfg.userinfo_url(),
                headers={'Authorization': f'Bearer {access_token}'},
            )
    except httpx.TimeoutException:
        logger.info(
            'gitlab link callback: /user request timed out, user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'network'), status_code=302
        )
    except httpx.HTTPError as exc:
        logger.info(
            'gitlab link callback: /user network error (%s), user_id=%s',
            type(exc).__name__,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'network'), status_code=302
        )

    if user_resp.status_code != 200:
        logger.info(
            'gitlab link callback: /user failed (%d), user_id=%s',
            user_resp.status_code,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'userinfo'), status_code=302
        )
    try:
        user_payload = user_resp.json()
    except ValueError:
        logger.info(
            'gitlab link callback: /user non-JSON, user_id=%s', user_id
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'userinfo'), status_code=302
        )
    gitlab_id = user_payload.get('id')
    username = user_payload.get('username')
    if gitlab_id in (None, '') or not isinstance(username, str) or not username:
        logger.info(
            'gitlab link callback: /user payload missing id/username, '
            'user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'userinfo'), status_code=302
        )

    # ─── Persist tokens ────────────────────────────────────────────────
    base = cfg.base_url()
    host = urlparse(base).hostname or 'gitlab.com'
    payload: dict[str, object] = {
        'token': access_token,
        'user_id': str(gitlab_id),
        'host': host,
        'username': username,
        'linked_at': _utcnow_iso(),
    }
    if isinstance(refresh_token, str) and refresh_token:
        payload['refresh_token'] = refresh_token

    try:
        provider_token_store.set_provider_token(user_id, 'gitlab', payload)
    except (
        provider_token_store.InvalidUserId,
        provider_token_store.InvalidProvider,
    ) as exc:
        logger.error(
            'gitlab link callback: refusing to persist — invalid id '
            '(%s) for user_id=%s',
            exc,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'invalid_user'),
            status_code=302,
        )
    except OSError as exc:
        logger.error(
            'gitlab link callback: persistence error (%s), user_id=%s',
            exc,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'persistence'),
            status_code=302,
        )

    logger.info(
        'gitlab link callback: success user_id=%s gitlab_username=%s',
        user_id,
        username,
    )
    response = RedirectResponse(
        url=_success_redirect(redirect, username), status_code=302
    )
    response.delete_cookie(STATE_COOKIE_NAME, path=COOKIE_PATH)
    response.delete_cookie(REDIRECT_COOKIE_NAME, path=COOKIE_PATH)
    return response
