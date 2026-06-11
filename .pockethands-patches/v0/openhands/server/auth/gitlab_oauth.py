"""FastAPI router for the GitLab OAuth link + primary-sign-in flows.

T-GL-S6 / T-LE-S10 / PRD §1.2 + §2.2 + §2.3. Four endpoints:

* ``GET /auth/gitlab/link/start`` — Bearer JWT (or ``?jwt=`` query
  fallback) → 302 to ``https://gitlab.com/oauth/authorize`` with a
  signed state cookie that binds the calling ``user_id`` to the dance.
* ``GET /auth/gitlab/link/callback`` — ``code`` + ``state`` from GitLab
  → exchanges the code for an access token, fetches the GitLab
  identity, then (T-LE-S15 / PRD §2.3 LINK PATH step 3c) checks whether
  the GitLab id being linked ALREADY owns a real PocketHands account on
  disk. If it does (an "orphan" from a prior independent sign-up) it does
  NOT persist anything — it records the outstanding conflict in the
  caller's ``pending_merges.json`` and 302s back with
  ``?link=conflict&conflict_id=<id>`` so the Flutter merge dialog can offer
  abandon/migrate. Otherwise it writes the per-provider entry into
  ``~/.openhands/users/<user_id>/provider_tokens.json``, then 302s back
  to the Flutter app at the saved redirect URL.
* ``GET /auth/gitlab/login`` — NONE (sign-in surface; T-LE-S10 / PRD
  §1.2 row 1) → 302 to ``https://gitlab.com/oauth/authorize`` with scope
  ``read_user`` only and a CSRF ``state`` persisted in the file-backed
  ``oauth_state_store`` (the SAME store ``/auth/github/login`` uses; no
  ``kind`` discriminator — the callback URLs are already distinct, recon
  T-LE-S0 §(b)).
* ``GET /auth/gitlab/login/callback`` — ``code`` + ``state`` from GitLab
  → exchanges the code, resolves the GitLab numeric id through the
  identity-alias table (PRD §2.3 SIGN-IN PATH), then mints a
  canonical-aware JWT (via the single ``github_oauth_user_auth._mint_jwt``
  signer, so the token is byte-identical to the GitHub flow) and 302s to
  ``oh://auth/callback?token=<jwt>``.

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
import fcntl
import json
import logging
import os
import secrets as csprng
import time
from pathlib import Path
from typing import Optional
from urllib.parse import quote, unquote, urlencode, urlparse

import httpx
from fastapi import APIRouter, HTTPException, Request, Response, status
from fastapi.responses import JSONResponse, RedirectResponse

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from . import gitlab_oauth_config as cfg
from . import identity_aliases
from . import oauth_config
from . import oauth_state_store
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

#: GitLab OAuth scopes for the LINK flow (PRD §2.2 step 3). ``read_user``
#: for identity, ``read_api`` for general queries, ``read_repository`` /
#: ``write_repository`` for the agent's clone+push. Explicitly NOT
#: ``api`` (full write) — the agent never needs to delete projects.
GITLAB_OAUTH_SCOPES = 'read_user read_api read_repository write_repository'

#: GitLab OAuth scope for the PRIMARY SIGN-IN flow (T-LE-S10 / PRD §1.2
#: row 1 / AC-1). Identity ONLY — sign-in doesn't yet have a project, so
#: it needs none of the repository scopes the LINK flow requests (the
#: user opts into those later via ``/auth/gitlab/link/start``).
GITLAB_LOGIN_SCOPES = 'read_user'

#: Per-request timeout for outbound GitLab calls (T-GL-S6 — 10s).
GITLAB_HTTP_TIMEOUT_SECONDS = 10.0

#: Default Flutter callback the LOGIN flow returns the minted JWT to when
#: the client omits ``?redirect=`` (AC-F2 — the app opens
#: ``/auth/gitlab/login?redirect=oh://auth/callback``). Distinct from
#: :data:`DEFAULT_REDIRECT_URL` (the LINK flow's ``oh://auth/linked``).
DEFAULT_LOGIN_REDIRECT_URL = 'oh://auth/callback'

#: Env var carrying the server's public origin (e.g.
#: ``https://oh.jeltechsolutions.com``). The LOGIN flow needs it to build
#: the absolute ``/auth/gitlab/login/callback`` ``redirect_uri`` GitLab
#: requires on BOTH the authorize request AND the token exchange (RFC 6749
#: — GitLab enforces the match). Mirrors
#: ``github_oauth_user_auth.PUBLIC_BASE``.
ENV_PUBLIC_BASE_URL = 'OPENHANDS_PUBLIC_BASE_URL'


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


def _safe_redirect(
    redirect: Optional[str], default: str = DEFAULT_REDIRECT_URL
) -> str:
    """Return ``redirect`` iff it parses to an ``oh://`` URL, else ``default``.

    Open-redirect guard — without this an attacker could craft
    ``/auth/gitlab/link/start?redirect=https://evil.example`` and pivot
    the user there after a successful link. The LINK flow wants
    ``oh://auth/linked`` (the default); the LOGIN flow passes
    ``default=DEFAULT_LOGIN_REDIRECT_URL`` (``oh://auth/callback``).
    Anything not starting with ``oh://`` is dropped silently.
    """
    if isinstance(redirect, str) and redirect.startswith(
        ALLOWED_REDIRECT_PREFIX
    ):
        return redirect
    return default


def _public_base() -> str:
    """Return :data:`ENV_PUBLIC_BASE_URL` (trailing slash trimmed), or ``''``.

    Read fresh per request (matches ``gitlab_oauth_config``'s "rotate via
    env + restart, no rebuild" convention). Empty when unset — the LOGIN
    start treats that as un-configured (it can't build a valid OAuth
    callback URL).
    """
    return os.environ.get(ENV_PUBLIC_BASE_URL, '').rstrip('/')


def _login_callback_url() -> str:
    """Absolute URL GitLab redirects the LOGIN dance back to (PRD §1.2 row 1)."""
    return f'{_public_base()}/auth/gitlab/login/callback'


def _login_failure_redirect(redirect: str, reason: str) -> str:
    """Build the LOGIN failure 302 target (``?provider=gitlab&error=<reason>``)."""
    return _append_query(
        redirect, {'provider': 'gitlab', 'error': reason}
    )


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


#: Sub-dir holding a user's per-conversation dirs, and the per-user
#: settings document (recon ``docs/test-reports/
#: 2026-05-28-login-with-either-recon.md`` "WSL user-dir shape"). Their
#: presence is what makes a ``~/.openhands/users/<id>/`` dir a REAL account
#: rather than an empty placeholder (PRD §2.3 LINK PATH step 3c).
CHATS_DIRNAME = 'chats'
SETTINGS_FILENAME = 'settings.json'

#: Transient file recording an outstanding link-conflict for the signed-in
#: canonical user. Written under the canonical's own per-user dir by the
#: link callback when it detects an orphan (PRD §2.3 LINK PATH step 3c);
#: read by ``POST /api/v1/auth/linked-providers/merge`` (T-LE-S21 / PRD §2.3
#: MERGE PATH step 2) to verify the caller has a real outstanding conflict
#: for the requested ``orphan_provider_id``.
PENDING_MERGES_FILENAME = 'pending_merges.json'

#: Schema version stamped into ``pending_merges.json`` so the merge endpoint
#: can branch on shape if it ever evolves.
PENDING_MERGES_SCHEMA_VERSION = 1

#: Owner-only perms for the per-user state dir / pending-merges file
#: (mirrors ``provider_token_store`` 0o700 / 0o600).
_USER_DIR_MODE = 0o700
_PENDING_MERGES_FILE_MODE = 0o600


def _user_dir(user_id: str) -> Path:
    """Return ``~/.openhands/users/<user_id>/`` (PRD §0.2 / §2.3 root).

    Resolved via :func:`provider_token_store._users_root` so the
    ``$HOME`` / ``OPENHANDS_USERS_DIR`` override the rest of the auth
    overlay honours applies here too (the alias + token stores must agree
    on where ``<user_id>/`` lives).
    """
    return provider_token_store._users_root() / user_id


def _orphan_chat_count(provider_id: str) -> Optional[int]:
    """Return the orphan's conversation count, or ``None`` if not an orphan.

    Implements the "exists AS A REAL ACCOUNT (i.e. has chats / settings)"
    test of PRD §2.3 LINK PATH step 3c. ``provider_id`` (e.g.
    ``gitlab:9001``) names a per-user dir; it counts as a REAL account when
    the dir holds at least one conversation dir under ``chats/`` OR a
    ``settings.json`` file. Returns the number of conversation dirs under
    ``chats/`` (``0`` when the account is real only by virtue of
    ``settings.json``) so the caller can surface ``orphan_chats=<n>`` (PRD
    §1.2 row 6). Returns ``None`` — the "no conflict, proceed with the link"
    sentinel — when the dir is absent or an empty placeholder.

    AGENTS.md rule 3 guard: a malformed (non ``^[a-z]+:[0-9]+$``) provider
    id can never name a real on-disk account dir, so it is rejected before
    any path concatenation and treated as "no conflict".
    """
    try:
        provider_token_store._validate_user_id(provider_id)
    except provider_token_store.InvalidUserId:
        return None
    user_dir = _user_dir(provider_id)
    if not user_dir.is_dir():
        return None
    chats_dir = user_dir / CHATS_DIRNAME
    chat_count = 0
    if chats_dir.is_dir():
        chat_count = sum(1 for child in chats_dir.iterdir() if child.is_dir())
    has_settings = (user_dir / SETTINGS_FILENAME).is_file()
    if chat_count > 0 or has_settings:
        return chat_count
    return None


def _conflict_redirect(
    redirect: str, conflict_id: str, orphan_chats: int
) -> str:
    """Build the orphan-conflict 302 target (PRD §1.2 row 6 / §2.3 step 3c).

    ``?provider=gitlab&link=conflict&conflict_id=<id>&orphan_chats=<n>`` — the
    Flutter app parses these to show the merge dialog (AC-F5) and passes
    ``conflict_id`` back verbatim as ``orphan_provider_id`` to
    ``POST /api/v1/auth/linked-providers/merge``.
    """
    return _append_query(
        redirect,
        {
            'provider': 'gitlab',
            'link': 'conflict',
            'conflict_id': conflict_id,
            'orphan_chats': str(orphan_chats),
        },
    )


def _write_pending_merge(
    canonical_user_id: str,
    orphan_provider_id: str,
    orphan_chats: int,
    *,
    orphan_username: str,
) -> None:
    """Record an outstanding link-conflict under the canonical user's dir.

    Writes / merges ``~/.openhands/users/<canonical>/pending_merges.json``
    (PRD §2.3 LINK PATH step 3c) so the merge endpoint (T-LE-S21 / PRD §2.3
    MERGE PATH step 2) can confirm the caller has a real outstanding
    conflict for ``orphan_provider_id`` before touching any data. Keyed by
    orphan provider id so a user mid-conflict on two providers keeps both
    rows; re-detecting the same orphan overwrites its row (idempotent under
    a racing pair of callbacks — no alias row is written on this path, so
    the global identity-aliases lock is not needed here).

    Held under ``fcntl.LOCK_EX`` on the file itself with the durable
    seek+truncate+write+fsync pattern of the sibling stores; the dir and
    file are created owner-only on first write. A pre-existing but corrupt
    transient file is rebuilt rather than treated as a hard error — it
    carries no authority on its own (the merge endpoint re-validates).
    """
    user_dir = _user_dir(canonical_user_id)
    user_dir.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    path = user_dir / PENDING_MERGES_FILENAME
    fd = os.open(str(path), os.O_RDWR | os.O_CREAT, _PENDING_MERGES_FILE_MODE)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            os.lseek(fd, 0, os.SEEK_SET)
            chunks: list[bytes] = []
            while True:
                buf = os.read(fd, 65536)
                if not buf:
                    break
                chunks.append(buf)
            raw = b''.join(chunks)
            doc: dict[str, object] = {
                'version': PENDING_MERGES_SCHEMA_VERSION,
                'pending': {},
            }
            if raw.strip():
                try:
                    parsed = json.loads(raw)
                except ValueError:
                    parsed = None
                if (
                    isinstance(parsed, dict)
                    and isinstance(parsed.get('pending'), dict)
                ):
                    doc = parsed
                    doc.setdefault('version', PENDING_MERGES_SCHEMA_VERSION)
            pending = doc['pending']
            assert isinstance(pending, dict)  # narrowed above
            pending[orphan_provider_id] = {
                'orphan_provider_id': orphan_provider_id,
                'orphan_chats': orphan_chats,
                'orphan_username': orphan_username,
                'detected_at': _utcnow_iso(),
            }
            doc['last_modified'] = _utcnow_iso()
            serialised = json.dumps(
                doc, indent=2, sort_keys=True, ensure_ascii=False
            ).encode('utf-8')
            os.lseek(fd, 0, os.SEEK_SET)
            os.ftruncate(fd, 0)
            written = 0
            while written < len(serialised):
                written += os.write(fd, serialised[written:])
            os.fsync(fd)
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def _rollback_alias(provider_id: str) -> None:
    """Best-effort removal of an alias row written moments ago.

    The link callback's no-conflict path (PRD §2.3 LINK PATH step 3d) writes
    the alias row BEFORE the provider tokens — the identity-critical artifact
    first, so a later "Sign in with GitLab" can never resolve to a fresh
    orphan (PRD §9 silent-orphan landmine). If the subsequent token write
    fails we unwind the alias so the failed link is truly all-or-nothing
    (tracker T-LE-S16 "atomically"). Rollback failures are swallowed: the
    caller is already returning a failure redirect, and a leftover row is
    self-healing — a retried link overwrites it idempotently and it still
    resolves the user to the SAME canonical, never an orphan.
    """
    try:
        identity_aliases.unlink(provider_id)
    except Exception as exc:  # pragma: no cover - defensive
        logger.error(
            'gitlab link callback: alias rollback failed for %s (%s)',
            provider_id,
            exc,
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

    Orphan-conflict (T-LE-S15 / PRD §2.3 LINK PATH step 3c): if the GitLab
    id being linked already owns a real PocketHands account on disk, the
    callback persists NOTHING — it records the conflict in the caller's
    ``pending_merges.json`` and 302s back with
    ``?provider=gitlab&link=conflict&conflict_id=<id>&orphan_chats=<n>`` so
    the Flutter merge dialog can resolve it. The link-flow cookies are
    cleared on this path too (the dance is over; resolution happens via the
    JWT-authed merge endpoint, not by re-running this callback).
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

    # The link callback runs PRD §2.3 LINK PATH step 3 in order on the
    # GitLab-provided id, BEFORE persisting anything: 3b already-linked-
    # elsewhere → refuse; 3c orphan-conflict → record pending merge + 302
    # link=conflict; 3d no-conflict → write alias row + tokens (below).
    target_id = f'gitlab:{gitlab_id}'

    # ─── Already-linked-elsewhere guard (PRD §2.3 LINK PATH step 3b) ────
    # Before the orphan check / any write: if target_id already carries an
    # alias row pointing at a DIFFERENT canonical, refuse. Re-pointing it
    # here would silently steal another PocketHands user's linked provider
    # (the account-takeover vector in PRD §9 "Attacker steals a JWT and
    # tries to claim a victim's account"). A row already pointing at THIS
    # caller is an idempotent re-link and falls through (the step-3d write
    # below overwrites it harmlessly). A corrupt/unreadable alias table
    # fails the link safely (302 link=failed) instead of proceeding blind —
    # the same hard-fail stance as the sign-in path's 503 (PRD §1.3
    # silent-merge landmine). lookup() builds no path from target_id (pure
    # dict get), so there is no traversal surface here (AGENTS.md rule 3).
    try:
        existing_alias = identity_aliases.lookup(target_id)
    except identity_aliases.IdentityAliasCorruptedError:
        logger.error(
            'gitlab link callback: identity alias table unreadable, '
            'user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'identity_table_unavailable'),
            status_code=302,
        )
    if existing_alias is not None and existing_alias.canonical != user_id:
        logger.info(
            'gitlab link callback: target already linked elsewhere '
            'user_id=%s target=%s existing_canonical=%s',
            user_id,
            target_id,
            existing_alias.canonical,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'already_linked_elsewhere'),
            status_code=302,
        )

    # ─── Orphan-conflict check (PRD §2.3 LINK PATH step 3c, T-LE-S15) ──
    # If the GitLab id being linked ALREADY owns a real PocketHands account
    # on disk (an "orphan" from a prior independent sign-up — PRD §0
    # Scenario C), write NOTHING here: record the outstanding conflict in
    # the caller's pending_merges.json and 302 back with ?link=conflict so
    # the Flutter merge dialog (AC-F5) can offer abandon/migrate. The
    # ``target_id != user_id`` guard keeps a (degenerate) self-link from
    # being misread as a conflict.
    orphan_chats = _orphan_chat_count(target_id)
    if target_id != user_id and orphan_chats is not None:
        try:
            _write_pending_merge(
                user_id, target_id, orphan_chats, orphan_username=username
            )
        except OSError as exc:
            logger.error(
                'gitlab link callback: failed to record pending merge '
                '(%s), user_id=%s',
                exc,
                user_id,
            )
            return RedirectResponse(
                url=_failure_redirect(redirect, 'persistence'),
                status_code=302,
            )
        logger.info(
            'gitlab link callback: orphan conflict user_id=%s '
            'conflict_id=%s orphan_chats=%d',
            user_id,
            target_id,
            orphan_chats,
        )
        response = RedirectResponse(
            url=_conflict_redirect(redirect, target_id, orphan_chats),
            status_code=302,
        )
        response.delete_cookie(STATE_COOKIE_NAME, path=COOKIE_PATH)
        response.delete_cookie(REDIRECT_COOKIE_NAME, path=COOKIE_PATH)
        return response

    # ─── Persist alias row + provider tokens (PRD §2.3 LINK PATH 3d) ────
    # No-conflict path: link target_id → canonical AND store the GitLab
    # tokens as one all-or-nothing unit (tracker T-LE-S16 "atomically").
    # The alias row goes FIRST because it is the identity-critical artifact:
    # without it a later "Sign in with GitLab" would resolve to a FRESH
    # gitlab:<id> orphan instead of THIS account (the silent-orphan landmine
    # PRD §9 "ends up with TWO orphan accounts"). If the token write below
    # then fails we roll the alias back (best-effort _rollback_alias) so a
    # user-visible "link failed" never leaves a half-linked identity.
    #
    # A self-link (target_id == user_id — a GitLab-primary user re-authorising
    # their OWN gitlab account) writes NO alias row: self-aliases are implicit
    # (PRD §2.4) and identity_aliases.link refuses them. The token refresh
    # still runs, preserving today's link=ok outcome. (Surfacing the explicit
    # cannot_link_to_self / already_linked_elsewhere codes of PRD §2.3 step 3a
    # as 400/409 — vs the browser-redirect link=failed here — lands with the
    # symmetric github_link work, T-LE-S17/S18.)
    alias_written = False
    if target_id != user_id:
        try:
            identity_aliases.link(target_id, user_id)
        except identity_aliases.IdentityAliasCorruptedError:
            logger.error(
                'gitlab link callback: identity alias table unreadable on '
                'write, user_id=%s target=%s',
                user_id,
                target_id,
            )
            return RedirectResponse(
                url=_failure_redirect(redirect, 'identity_table_unavailable'),
                status_code=302,
            )
        except OSError as exc:
            logger.error(
                'gitlab link callback: alias write failed (%s), user_id=%s',
                exc,
                user_id,
            )
            return RedirectResponse(
                url=_failure_redirect(redirect, 'persistence'),
                status_code=302,
            )
        alias_written = True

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
        if alias_written:
            _rollback_alias(target_id)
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
        if alias_written:
            _rollback_alias(target_id)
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


@gitlab_oauth_router.get('/login')
async def gitlab_login(request: Request) -> Response:
    """Begin the GitLab PRIMARY SIGN-IN flow (T-LE-S10 / PRD §1.2 row 1 / AC-1).

    Mirrors ``/auth/github/login``: returns 503 when GitLab OAuth is
    unconfigured OR :data:`ENV_PUBLIC_BASE_URL` is unset (we can't build a
    valid callback ``redirect_uri``), else a 302 to GitLab
    ``/oauth/authorize`` carrying a high-entropy CSRF ``state`` persisted in
    the file-backed :mod:`oauth_state_store` (restart-safe, the SAME store
    ``github_login`` uses). Scope is ``read_user`` ONLY (PRD §1.2 row 1).

    NO ``kind`` discriminator is written to :mod:`oauth_state_store`: the
    login (``/auth/gitlab/login/callback``) and link
    (``/auth/gitlab/link/callback``) callbacks are already distinct URLs, so
    the endpoint IS the discriminator — keep the change minimal (recon
    T-LE-S0 §(b), which defers the ``kind`` decision to this task).
    """
    if not cfg.is_configured() or not _public_base():
        return _unconfigured_response()
    redirect = _safe_redirect(
        request.query_params.get('redirect'),
        default=DEFAULT_LOGIN_REDIRECT_URL,
    )
    oauth_state_store.gc()
    state = csprng.token_urlsafe(32)
    oauth_state_store.put(
        state, redirect, time.time() + oauth_config.state_ttl_seconds()
    )
    params = {
        'client_id': cfg.client_id() or '',
        'redirect_uri': _login_callback_url(),
        'response_type': 'code',
        'scope': GITLAB_LOGIN_SCOPES,
        'state': state,
    }
    target = f'{cfg.authorize_url()}?{urlencode(params, quote_via=quote)}'
    logger.info('gitlab login start')
    return RedirectResponse(url=target, status_code=302)


@gitlab_oauth_router.get('/login/callback')
async def gitlab_login_callback(
    request: Request, code: Optional[str] = None, state: Optional[str] = None
) -> Response:
    """Complete the GitLab PRIMARY SIGN-IN flow (T-LE-S10 / PRD §1.2 row 2 / §2.3).

    Exchanges the code for an access token, resolves the GitLab numeric id
    via ``GET /api/v4/user``, then runs the canonical SIGN-IN PATH (PRD §2.3):

    1. ``identity_aliases.resolve_canonical("gitlab:<id>")`` — alias lookup.
       A corrupt/unparseable alias table is a HARD **503**
       ``identity_table_unavailable``, NEVER a silent fall-through to
       ``canonical = auth-provider-id`` (PRD §1.3 silent-merge landmine; the
       same handling ``github_callback`` uses).
    2. Verify ``~/.openhands/users/<canonical>/`` (PRD §2.3 step 4):
       * ``canonical == candidate`` and the dir is absent → first sign-in:
         create the user dir (AC-3 — symmetric to today's GitHub first
         sign-in dir materialisation).
       * ``canonical != candidate`` and the canonical dir is absent →
         **dangling alias**: 500 ``identity_alias_dangling``, and NEVER fall
         through to creating a fresh user under ``gitlab:<id>`` (PRD §1.3 —
         the force-yourself-into-a-new-account attack).
    3. Mint the JWT with ``sub = canonical`` (verbatim), ``auth_provider =
       "gitlab"``, ``auth_provider_id = "gitlab:<id>"`` (informational only,
       PRD §2.2) via the single ``github_oauth_user_auth._mint_jwt`` signer
       so the token shape is byte-identical to the GitHub flow.

    On success 302s to ``<redirect>?token=<jwt>&refresh=<rt>``
    (``oh://auth/callback``). OAuth / state failures 302 back with
    ``?provider=gitlab&error=<reason>``. Unlike the LINK callback this stores
    NO ``provider_tokens.json`` (a primary sign-in has no second provider to
    link).

    2026-06-11 fix: the GitLab primary sign-in now ALSO mints a PocketHands
    refresh token (``&refresh=<rt>``), exactly like the GitHub callback. Until
    this fix, GitLab-primary users got only ``?token=<jwt>`` and so the
    Flutter background ``RefreshService`` had nothing to renew with — when the
    30-day access JWT expired they were bounced to the "session expired / sign
    in required" screen, whereas GitHub users were silently refreshed forever.
    The refresh token is keyed on the CANONICAL user_id (which may be
    ``github:<id>`` after aliasing), so ``/auth/github/refresh`` (now
    provider-agnostic) re-mints a canonical-aware JWT for it.
    """
    if not cfg.is_configured():
        return _unconfigured_response()

    if not state:
        return RedirectResponse(
            url=_login_failure_redirect(
                DEFAULT_LOGIN_REDIRECT_URL, 'invalid_state'
            ),
            status_code=302,
        )
    entry = oauth_state_store.pop(state)
    if entry is None:
        # Custom Tab double-request: the FIRST callback hit already consumed
        # this state and signed the user in. Re-emit the SAME success deeplink
        # instead of bouncing to ?error=invalid_state (2026-05-30 deeplink
        # double-request fix; mirrors the GitHub callback). Only a state we
        # just minted a token for is in this cache, so CSRF is unaffected.
        replay = oauth_state_store.consume_success(state)
        if replay is not None:
            from . import github_oauth_user_auth
            logger.info(
                'gitlab login callback replay for already-consumed state — '
                're-emitting success deeplink'
            )
            return github_oauth_user_auth._render_oauth_success(replay)
        return RedirectResponse(
            url=_login_failure_redirect(
                DEFAULT_LOGIN_REDIRECT_URL, 'invalid_state'
            ),
            status_code=302,
        )
    redirect_raw, expires_at = entry
    redirect = _safe_redirect(
        redirect_raw, default=DEFAULT_LOGIN_REDIRECT_URL
    )
    if expires_at < time.time():
        logger.info('gitlab login callback: state expired')
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'expired_state'),
            status_code=302,
        )
    if not code:
        logger.info('gitlab login callback: missing code')
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'missing_code'),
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
                    'redirect_uri': _login_callback_url(),
                },
            )
    except httpx.TimeoutException:
        logger.info('gitlab login callback: token exchange timed out')
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'network'), status_code=302
        )
    except httpx.HTTPError as exc:
        logger.info(
            'gitlab login callback: token exchange network error (%s)',
            type(exc).__name__,
        )
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'network'), status_code=302
        )

    if token_resp.status_code != 200:
        logger.info(
            'gitlab login callback: token exchange failed (%d)',
            token_resp.status_code,
        )
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'token_exchange'),
            status_code=302,
        )
    try:
        token_payload = token_resp.json()
    except ValueError:
        logger.info('gitlab login callback: token exchange non-JSON')
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'token_exchange'),
            status_code=302,
        )
    access_token = token_payload.get('access_token')
    if not access_token or not isinstance(access_token, str):
        logger.info('gitlab login callback: token payload missing access_token')
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'token_exchange'),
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
        logger.info('gitlab login callback: /user request timed out')
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'network'), status_code=302
        )
    except httpx.HTTPError as exc:
        logger.info(
            'gitlab login callback: /user network error (%s)',
            type(exc).__name__,
        )
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'network'), status_code=302
        )

    if user_resp.status_code != 200:
        logger.info(
            'gitlab login callback: /user failed (%d)', user_resp.status_code
        )
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'userinfo'), status_code=302
        )
    try:
        user_payload = user_resp.json()
    except ValueError:
        logger.info('gitlab login callback: /user non-JSON')
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'userinfo'), status_code=302
        )
    gitlab_id = user_payload.get('id')
    username = user_payload.get('username')
    # GitLab /api/v4/user returns ``id`` as a JSON number → Python int. Reject
    # bool (a subclass of int) and any non-int so ``gitlab:<id>`` is always a
    # clean ``<provider>:<numeric>`` path component (AGENTS.md rule 3 guard).
    if (
        not isinstance(gitlab_id, int)
        or isinstance(gitlab_id, bool)
        or not isinstance(username, str)
        or not username
    ):
        logger.info('gitlab login callback: /user payload missing id/username')
        return RedirectResponse(
            url=_login_failure_redirect(redirect, 'userinfo'), status_code=302
        )

    candidate_user_id = f'gitlab:{gitlab_id}'

    # ─── SIGN-IN PATH alias resolution (PRD §2.3 step 3) ───────────────
    # A corrupt alias table is a HARD 503 — never a silent fall-through to
    # canonical = auth-provider-id (PRD §1.3 silent-merge landmine).
    try:
        canonical_user_id = identity_aliases.resolve_canonical(
            candidate_user_id
        )
    except identity_aliases.IdentityAliasCorruptedError:
        logger.error(
            'identity alias table unreadable; refusing to mint JWT for %s '
            '(restore from identity_aliases.json.bak.<ts>)',
            candidate_user_id,
        )
        return JSONResponse(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            content={'error': 'identity_table_unavailable'},
        )

    # ─── SIGN-IN PATH user-dir verification (PRD §2.3 step 4) ──────────
    user_dir = provider_token_store._users_root() / canonical_user_id
    if not user_dir.exists():
        if canonical_user_id == candidate_user_id:
            # First sign-in for this GitLab id — materialise the user dir
            # (PRD §2.3 step 4 "create the folder"; AC-3).
            user_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        else:
            # Alias points at a canonical user whose folder is gone — a
            # server-side data-integrity bug. 500, and NEVER fall through to
            # creating a fresh user under the auth-provider id (PRD §1.3 /
            # §2.3 step 4 — the force-yourself-into-a-new-account attack).
            logger.error(
                'identity alias dangling: %s → %s but no user dir on disk',
                candidate_user_id,
                canonical_user_id,
            )
            return JSONResponse(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                content={'error': 'identity_alias_dangling'},
            )

    # ─── Mint the canonical-aware JWT (PRD §2.2) ───────────────────────
    # Reuse the single JWT signer in ``github_oauth_user_auth`` so the token
    # shape is byte-identical to the GitHub flow ("mint identically", PRD
    # §2.2). LAZY import (call-time, not module-level): that module imports
    # ``Jinja2Templates`` at load for its branded OAuth-error pages, so a
    # module-level import here would make merely IMPORTING ``gitlab_oauth``
    # (e.g. for the LINK-flow endpoints / their tests) require jinja2 — an
    # unwanted coupling. Deferring it keeps the LINK path import-light; by
    # the time a sign-in actually reaches here the dependency is loaded.
    from . import github_oauth_user_auth
    from . import refresh_tokens

    token = github_oauth_user_auth._mint_jwt(
        canonical_user_id,
        username,
        auth_provider='gitlab',
        auth_provider_id=candidate_user_id,
    )

    # 2026-06-11 fix: pair the access JWT with a PocketHands refresh token so
    # the Flutter background RefreshService can renew silently before the
    # 30-day JWT expires — exactly like the GitHub callback (PRD §1.3 Fix C).
    # WITHOUT this, GitLab-primary users had no refresh token and were bounced
    # to the "session expired / sign in required" screen every 30 days. The
    # token is keyed on the CANONICAL user_id (NOT candidate_user_id) so that
    # after aliasing — e.g. a GitLab login that resolves to a github:<id>
    # canonical — the refresh maps back to the same canonical identity that the
    # JWT ``sub`` carries. Best-effort: a refresh-store failure must NOT block
    # sign-in (the JWT alone is a fully working login), and old/degraded
    # clients that ignore ``&refresh=`` keep working (BC).
    user_agent = request.headers.get('user-agent', '')
    ip = request.client.host if request.client else ''
    refresh_part = ''
    try:
        refresh_wire, _ = refresh_tokens.mint(canonical_user_id, user_agent, ip)
        refresh_part = refresh_wire
    except Exception as exc:  # noqa: BLE001 — degrade to JWT-only on any RT error.
        logger.warning(
            'gitlab login: refresh-token mint failed for %s: %s',
            canonical_user_id,
            exc,
        )

    logger.info(
        'gitlab login ok: gitlab_username=%s candidate=%s canonical=%s refresh=%s',
        username,
        candidate_user_id,
        canonical_user_id,
        bool(refresh_part),
    )
    # 2026-05-28 fix: render the success interstitial (200 HTML + <meta refresh>
    # + JS deeplink fire) instead of 302ing directly to ``oh://…`` — same fix
    # we applied to the GitHub callback, for the same reason. See
    # ``github_oauth_user_auth._render_oauth_success`` for the full rationale.
    # The helper lives in github_oauth_user_auth.py because that's where the
    # shared ``Jinja2Templates`` instance lives; both callbacks render from
    # the same ``templates/`` directory so the success page is byte-identical
    # regardless of which provider you signed in with.
    deeplink_params = {'token': token}
    if refresh_part:
        deeplink_params['refresh'] = refresh_part
    deeplink_url = _append_query(redirect, deeplink_params)
    # Cache the success deeplink so a Custom Tab double-request (state already
    # consumed) re-emits THIS deeplink instead of ?error=invalid_state
    # (2026-05-30 deeplink double-request fix; mirrors the GitHub callback).
    oauth_state_store.record_success(state, deeplink_url)
    return github_oauth_user_auth._render_oauth_success(deeplink_url)
