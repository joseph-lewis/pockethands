"""FastAPI router for the GitHub OAuth LINK flow (symmetric to GitLab).

T-LE-S17 / PRD §1.2 (rows 7-8) + §2.1 + §2.3. The symmetric counterpart to
``gitlab_oauth.py``'s link/start + link/callback, for the "GitLab-primary user
links a GitHub account" case (PRD §0 Scenario B step 2). Two endpoints:

* ``GET /auth/github/link/start`` — Bearer JWT (or ``?jwt=`` query fallback)
  → 302 to ``https://github.com/login/oauth/authorize`` with a signed state
  cookie that binds the calling ``user_id`` to the dance.
* ``GET /auth/github/link/callback`` — ``code`` + ``state`` from GitHub →
  exchanges the code for an access token, fetches the GitHub identity, then
  runs the SAME PRD §2.3 LINK PATH step 3 logic as the GitLab callback:
  3b already-linked-elsewhere → 302 ``link=failed&reason=already_linked_elsewhere``;
  3c orphan-conflict → record the conflict in the caller's
  ``pending_merges.json`` and 302 back with
  ``?provider=github&link=conflict&conflict_id=<id>&orphan_chats=<n>`` so the
  Flutter merge dialog (AC-F5) can offer abandon/migrate (writes NOTHING else);
  3d no-conflict → write the alias row ``github:<id> → <canonical>`` via
  ``identity_aliases.link`` THEN the ``github`` provider-tokens entry, as one
  all-or-nothing unit (the alias goes first — the identity-critical artifact —
  with a best-effort rollback if the token write then fails).

State machinery mirrors the GitLab LINK flow verbatim: the signed
``state_cookie`` (HMAC over the authenticated ``user_id``) is the SOLE authority
for whose account the callback persists against — never a client-controlled
query/body field (AGENTS.md rule 3 / PRD §2.3 isolation invariant). The login
(``/auth/github/login``) and link callbacks are distinct URLs, so the endpoint
itself is the discriminator and no extra ``kind`` token is threaded through
``oauth_state_store`` — the same minimal-change stance the GitLab login flow
adopted (recon T-LE-S0 §(b)); the LINK flow does not touch ``oauth_state_store``
at all, it uses the user-bound ``state_cookie`` like its GitLab twin.

The link-flow cookies are scoped to ``/auth/github`` and named ``gh_link_*`` so
they never collide with the GitLab flow's ``gl_link_*`` cookies (path-scoped to
``/auth/gitlab``).

Degrade path (PRD §1.3): when GitHub OAuth is not configured
(``GITHUB_OAUTH_CLIENT_ID`` / ``GITHUB_OAUTH_CLIENT_SECRET`` /
``OPENHANDS_PUBLIC_BASE_URL`` unset) BOTH endpoints return 503 with the JSON body
``{"error": "github_oauth_not_configured"}``.

Logging policy (PRD §5 rule 12): each link attempt logs the ``user_id`` plus
success/failure plus the GitHub login on success. The access token, refresh
token, OAuth client secret, raw state cookie and the inbound ``?jwt=`` value are
NEVER logged.
"""
from __future__ import annotations

import datetime as _dt
import fcntl
import json
import logging
import os
from pathlib import Path
from typing import Optional
from urllib.parse import quote, unquote, urlencode

import httpx
from fastapi import APIRouter, HTTPException, Request, Response, status
from fastapi.responses import JSONResponse, RedirectResponse

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from . import identity_aliases
from . import provider_token_store
from .state_cookie import (
    DEFAULT_TTL_SECONDS,
    StateCookieInvalid,
    StateCookieMisconfigured,
    mint as mint_state,
    verify as verify_state,
)

logger = logging.getLogger(__name__)

github_link_router = APIRouter(prefix='/auth/github', tags=['github-link'])

#: Cookie holding the HMAC-signed state value (PRD §2.4 — set on link/start,
#: verified on link/callback). ``gh_`` prefix keeps it distinct from the GitLab
#: flow's ``gl_link_state``.
STATE_COOKIE_NAME = 'gh_link_state'

#: Cookie carrying the client-supplied redirect URL across the OAuth dance.
REDIRECT_COOKIE_NAME = 'gh_link_redirect'

#: Path scope for the two link-flow cookies — restricts them to
#: ``/auth/github/*`` so they aren't sent on every API request AND never
#: collide with the GitLab flow's ``/auth/gitlab``-scoped cookies.
COOKIE_PATH = '/auth/github'

#: Default Flutter callback URL (PRD §6 step 4) when the client omits
#: ``?redirect=`` or supplies a non-``oh://`` value.
DEFAULT_REDIRECT_URL = 'oh://auth/linked'

#: Only redirects starting with this prefix are honoured — open-redirect guard
#: (PRD §6 step 4 fixes the scheme to ``oh://``).
ALLOWED_REDIRECT_PREFIX = 'oh://'

#: GitHub OAuth scopes for the LINK flow. Mirrors the repository access the
#: existing ``/auth/github/login`` requests (``github_oauth_user_auth
#: .GITHUB_OAUTH_SCOPES``) so the agent's clone+push works against the linked
#: GitHub account — the GitHub counterpart of the GitLab link scopes
#: (``read_api read_repository write_repository``).
GITHUB_LINK_SCOPES = 'repo,read:org'

#: Per-request timeout for outbound GitHub calls (mirrors the GitLab flow's 10s
#: and the existing GitHub callback's ``httpx.AsyncClient(timeout=10)``).
GITHUB_HTTP_TIMEOUT_SECONDS = 10.0

#: GitHub OAuth + API endpoints (fixed — gitlab.com has a self-hosted base-URL
#: stub, GitHub does not; GitHub Enterprise is out of scope per PRD §0).
GITHUB_AUTHORIZE_URL = 'https://github.com/login/oauth/authorize'
GITHUB_TOKEN_URL = 'https://github.com/login/oauth/access_token'
GITHUB_USERINFO_URL = 'https://api.github.com/user'

#: Env vars carrying the GitHub OAuth credentials + the server's public origin.
#: Read fresh per request (matches the ``gitlab_oauth_config`` "rotate via env +
#: restart, no rebuild" convention) so a deploy can change them without a
#: rebuild and tests can ``monkeypatch.setenv`` them.
ENV_CLIENT_ID = 'GITHUB_OAUTH_CLIENT_ID'
ENV_CLIENT_SECRET = 'GITHUB_OAUTH_CLIENT_SECRET'
ENV_PUBLIC_BASE_URL = 'OPENHANDS_PUBLIC_BASE_URL'


def _client_id() -> str:
    """Return :data:`ENV_CLIENT_ID` (stripped), or ``''`` when unset."""
    return os.environ.get(ENV_CLIENT_ID, '').strip()


def _client_secret() -> str:
    """Return :data:`ENV_CLIENT_SECRET` (stripped), or ``''`` when unset.

    NEVER logged — only ever used as the ``client_secret`` field in the POST
    body to the GitHub token endpoint.
    """
    return os.environ.get(ENV_CLIENT_SECRET, '').strip()


def _public_base() -> str:
    """Return :data:`ENV_PUBLIC_BASE_URL` (trailing slash trimmed), or ``''``.

    GitHub derives its link callback URL from the public origin (it has no
    separate ``*_REDIRECT_URI`` env var like GitLab), so an unset value means
    the flow can't build a valid OAuth ``redirect_uri`` → treated as
    un-configured.
    """
    return os.environ.get(ENV_PUBLIC_BASE_URL, '').rstrip('/')


def _is_configured() -> bool:
    """Return True iff the GitHub OAuth credentials AND public origin are set.

    The credentials gate the OAuth dance; the public origin is required to
    build the absolute ``/auth/github/link/callback`` ``redirect_uri`` GitHub
    needs on the authorize request. Any missing → the 503 degrade path (PRD
    §1.3).
    """
    return bool(_client_id() and _client_secret() and _public_base())


def _link_callback_url() -> str:
    """Absolute URL GitHub redirects the LINK dance back to."""
    return f'{_public_base()}/auth/github/link/callback'


def _unconfigured_response() -> JSONResponse:
    """Return the canonical 503 body when env vars are unset (PRD §1.3)."""
    return JSONResponse(
        status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
        content={'error': 'github_oauth_not_configured'},
    )


def _http_client() -> httpx.AsyncClient:
    """Build the outbound HTTP client for GitHub calls.

    Wrapped in a module-level function so tests can monkeypatch it (via
    ``monkeypatch.setattr('openhands.server.auth.github_link._http_client',
    ...)``) to inject an ``httpx.MockTransport``-backed client — the same seam
    the GitLab flow + the ``mock_github_http`` fixture rely on.
    """
    return httpx.AsyncClient(timeout=GITHUB_HTTP_TIMEOUT_SECONDS)


def _safe_redirect(
    redirect: Optional[str], default: str = DEFAULT_REDIRECT_URL
) -> str:
    """Return ``redirect`` iff it parses to an ``oh://`` URL, else ``default``.

    Open-redirect guard mirroring ``gitlab_oauth._safe_redirect``: anything not
    starting with ``oh://`` is dropped silently.
    """
    if isinstance(redirect, str) and redirect.startswith(
        ALLOWED_REDIRECT_PREFIX
    ):
        return redirect
    return default


def _append_query(url: str, params: dict[str, str]) -> str:
    """Append ``params`` to ``url`` as additional query string."""
    sep = '&' if '?' in url else '?'
    return f'{url}{sep}{urlencode(params)}'


def _failure_redirect(redirect: str, reason: str) -> str:
    return _append_query(
        redirect,
        {'provider': 'github', 'link': 'failed', 'reason': reason},
    )


def _success_redirect(redirect: str, username: str) -> str:
    return _append_query(
        redirect,
        {'provider': 'github', 'link': 'ok', 'username': username},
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

    The browser redirect dance cannot carry headers, so ``link/start`` accepts
    ``?jwt=<token>`` as a fallback (PRD §2.2 step 1). When BOTH the
    ``Authorization`` header AND ``?jwt=`` are present, the header wins. The
    ``?jwt=`` fallback is strictly scoped to this one endpoint. Mirrors
    ``gitlab_oauth._user_id_for_link_start``.
    """
    header_user = await _user_id_from_request(request)
    if header_user:
        return header_user
    jwt_query = request.query_params.get('jwt')
    if not jwt_query:
        return None
    # Synthesize a Request whose headers carry the query JWT, so the standard
    # get_user_auth chain validates it the same way a real Bearer would be —
    # avoids re-implementing JWT verification here (which would drift from
    # upstream's auth code).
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


#: Sub-dir / file whose presence makes a ``~/.openhands/users/<id>/`` dir a REAL
#: account rather than an empty placeholder (PRD §2.3 LINK PATH step 3c).
CHATS_DIRNAME = 'chats'
SETTINGS_FILENAME = 'settings.json'

#: Transient file recording an outstanding link-conflict for the signed-in
#: canonical user (PRD §2.3 LINK PATH step 3c). Read by
#: ``POST /api/v1/auth/linked-providers/merge`` (T-LE-S21). SAME filename +
#: schema the GitLab flow writes, so the merge endpoint reads either direction's
#: conflicts uniformly.
PENDING_MERGES_FILENAME = 'pending_merges.json'
PENDING_MERGES_SCHEMA_VERSION = 1

#: Owner-only perms for the per-user state dir / pending-merges file.
_USER_DIR_MODE = 0o700
_PENDING_MERGES_FILE_MODE = 0o600


def _user_dir(user_id: str) -> Path:
    """Return ``~/.openhands/users/<user_id>/`` (PRD §0.2 / §2.3 root).

    Resolved via :func:`provider_token_store._users_root` so the alias + token
    stores agree on where ``<user_id>/`` lives (the ``OPENHANDS_USERS_DIR`` /
    ``$HOME`` override the rest of the auth overlay honours applies here too).
    """
    return provider_token_store._users_root() / user_id


def _orphan_chat_count(provider_id: str) -> Optional[int]:
    """Return the orphan's conversation count, or ``None`` if not an orphan.

    Implements the "exists AS A REAL ACCOUNT (i.e. has chats / settings)" test
    of PRD §2.3 LINK PATH step 3c — the SAME logic as
    ``gitlab_oauth._orphan_chat_count``, just keyed on a ``github:<id>``
    provider id. Counts as a REAL account when the dir holds at least one
    conversation dir under ``chats/`` OR a ``settings.json`` file; returns the
    conversation count (``0`` when real only by virtue of ``settings.json``) so
    the caller can surface ``orphan_chats=<n>``. Returns ``None`` — the "no
    conflict, proceed" sentinel — when the dir is absent or an empty placeholder.

    AGENTS.md rule 3 guard: a malformed (non ``^[a-z]+:[0-9]+$``) provider id
    can never name a real on-disk account dir, so it is rejected before any path
    concatenation and treated as "no conflict".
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

    ``?provider=github&link=conflict&conflict_id=<id>&orphan_chats=<n>`` — the
    Flutter app parses these to show the merge dialog (AC-F5) and passes
    ``conflict_id`` back verbatim as ``orphan_provider_id`` to
    ``POST /api/v1/auth/linked-providers/merge``.
    """
    return _append_query(
        redirect,
        {
            'provider': 'github',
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

    Writes / merges ``~/.openhands/users/<canonical>/pending_merges.json`` (PRD
    §2.3 LINK PATH step 3c) so the merge endpoint (T-LE-S21 / PRD §2.3 MERGE
    PATH step 2) can confirm the caller has a real outstanding conflict for
    ``orphan_provider_id`` before touching any data. SAME shape + lock protocol
    as ``gitlab_oauth._write_pending_merge`` so the merge endpoint reads either
    direction's conflicts uniformly: keyed by orphan provider id (a user
    mid-conflict on two providers keeps both rows; re-detecting the same orphan
    overwrites its row, idempotent under racing callbacks). Held under
    ``fcntl.LOCK_EX`` with the durable seek+truncate+write+fsync pattern of the
    sibling stores; the dir and file are created owner-only on first write. A
    pre-existing but corrupt transient file is rebuilt rather than treated as a
    hard error — it carries no authority on its own (the merge endpoint
    re-validates).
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

    The link callback's no-conflict path (PRD §2.3 LINK PATH step 3d) writes the
    alias row BEFORE the provider tokens — the identity-critical artifact first,
    so a later "Sign in with GitHub" can never resolve to a fresh orphan (PRD §9
    silent-orphan landmine). If the subsequent token write fails we unwind the
    alias so the failed link is truly all-or-nothing (tracker T-LE-S16/S17
    "atomically"). Rollback failures are swallowed: the caller is already
    returning a failure redirect, and a leftover row is self-healing — a retried
    link overwrites it idempotently and it still resolves the user to the SAME
    canonical, never an orphan.
    """
    try:
        identity_aliases.unlink(provider_id)
    except Exception as exc:  # pragma: no cover - defensive
        logger.error(
            'github link callback: alias rollback failed for %s (%s)',
            provider_id,
            exc,
        )


@github_link_router.get('/link/start')
async def link_start(request: Request) -> Response:
    """Initiate the GitHub OAuth link flow.

    Returns 503 when not configured, 401 when no valid JWT is present (via
    header or ``?jwt=``), else a 302 to GitHub's ``/login/oauth/authorize``
    carrying a signed ``state`` parameter that also lives in a sibling cookie
    for defence-in-depth at callback time (PRD §2.4 part 4). Mirrors
    ``gitlab_oauth.link_start``.
    """
    if not _is_configured():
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
            'github link start: state cookie misconfigured: %s', exc
        )
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail='State cookie misconfigured',
        ) from exc
    params = {
        'client_id': _client_id(),
        'redirect_uri': _link_callback_url(),
        'response_type': 'code',
        'scope': GITHUB_LINK_SCOPES,
        'state': state,
        'allow_signup': 'false',
    }
    target = f'{GITHUB_AUTHORIZE_URL}?{urlencode(params, quote_via=quote)}'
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
    logger.info('github link start: user_id=%s', user_id)
    return response


@github_link_router.get('/link/callback')
async def link_callback(request: Request) -> Response:
    """Complete the GitHub OAuth link flow.

    The signed state cookie is the sole authority for the target ``user_id``
    (PRD §2.3 / §2.4). On any failure mode the response is a 302 back to the
    saved redirect URL with ``?provider=github&link=failed&reason=<code>``; on
    success the redirect carries ``link=ok&username=<u>`` and the link-flow
    cookies are cleared.

    Orphan-conflict (PRD §2.3 LINK PATH step 3c): if the GitHub id being linked
    already owns a real PocketHands account on disk, the callback persists
    NOTHING — it records the conflict in the caller's ``pending_merges.json``
    and 302s back with ``?provider=github&link=conflict&conflict_id=<id>
    &orphan_chats=<n>`` so the Flutter merge dialog (AC-F5) can resolve it. The
    link-flow cookies are cleared on this path too (the dance is over;
    resolution happens via the JWT-authed merge endpoint).
    """
    if not _is_configured():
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
            'github link callback: state mismatch '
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
        logger.info('github link callback: state cookie invalid: %s', exc)
        return RedirectResponse(
            url=_failure_redirect(redirect, 'state_invalid'),
            status_code=302,
        )
    except StateCookieMisconfigured as exc:
        logger.error(
            'github link callback: state cookie misconfigured: %s', exc
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'server_error'),
            status_code=302,
        )

    if not code:
        logger.info(
            'github link callback: missing code, user_id=%s', user_id
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'missing_code'),
            status_code=302,
        )

    # ─── Token exchange ────────────────────────────────────────────────
    # GitHub returns JSON only when ``Accept: application/json`` is set
    # (otherwise it returns a urlencoded body) — mirror the existing
    # ``github_callback`` token exchange exactly.
    try:
        async with _http_client() as client:
            token_resp = await client.post(
                GITHUB_TOKEN_URL,
                headers={'Accept': 'application/json'},
                data={
                    'client_id': _client_id(),
                    'client_secret': _client_secret(),
                    'code': code,
                    'grant_type': 'authorization_code',
                    'redirect_uri': _link_callback_url(),
                },
            )
    except httpx.TimeoutException:
        logger.info(
            'github link callback: token exchange timed out, user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'network'), status_code=302
        )
    except httpx.HTTPError as exc:
        logger.info(
            'github link callback: token exchange network error (%s), '
            'user_id=%s',
            type(exc).__name__,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'network'), status_code=302
        )

    if token_resp.status_code != 200:
        logger.info(
            'github link callback: token exchange failed (%d), user_id=%s',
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
            'github link callback: token exchange non-JSON, user_id=%s',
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
            'github link callback: token payload missing access_token, '
            'user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'token_exchange'),
            status_code=302,
        )

    # ─── https://api.github.com/user lookup ────────────────────────────
    try:
        async with _http_client() as client:
            user_resp = await client.get(
                GITHUB_USERINFO_URL,
                headers={
                    'Authorization': f'Bearer {access_token}',
                    'Accept': 'application/vnd.github+json',
                },
            )
    except httpx.TimeoutException:
        logger.info(
            'github link callback: /user request timed out, user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'network'), status_code=302
        )
    except httpx.HTTPError as exc:
        logger.info(
            'github link callback: /user network error (%s), user_id=%s',
            type(exc).__name__,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'network'), status_code=302
        )

    if user_resp.status_code != 200:
        logger.info(
            'github link callback: /user failed (%d), user_id=%s',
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
            'github link callback: /user non-JSON, user_id=%s', user_id
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'userinfo'), status_code=302
        )
    github_id = user_payload.get('id')
    login = user_payload.get('login')
    # GitHub /user returns ``id`` as a JSON number → Python int. Reject bool (a
    # subclass of int) and any non-int so ``github:<id>`` is always a clean
    # ``<provider>:<numeric>`` path component (AGENTS.md rule 3 guard).
    if (
        not isinstance(github_id, int)
        or isinstance(github_id, bool)
        or not isinstance(login, str)
        or not login
    ):
        logger.info(
            'github link callback: /user payload missing id/login, '
            'user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'userinfo'), status_code=302
        )

    # The link callback runs PRD §2.3 LINK PATH step 3 in order on the
    # GitHub-provided id, BEFORE persisting anything: 3b already-linked-
    # elsewhere → refuse; 3c orphan-conflict → record pending merge + 302
    # link=conflict; 3d no-conflict → write alias row + tokens (below).
    target_id = f'github:{github_id}'

    # ─── Already-linked-elsewhere guard (PRD §2.3 LINK PATH step 3b) ────
    # Before the orphan check / any write: if target_id already carries an alias
    # row pointing at a DIFFERENT canonical, refuse. Re-pointing it here would
    # silently steal another PocketHands user's linked provider (the
    # account-takeover vector in PRD §9). A row already pointing at THIS caller
    # is an idempotent re-link and falls through (the step-3d write below
    # overwrites it harmlessly). A corrupt/unreadable alias table fails the link
    # safely (302 link=failed) instead of proceeding blind — the same hard-fail
    # stance as the sign-in path's 503 (PRD §1.3 silent-merge landmine).
    # lookup() builds no path from target_id (pure dict get), so there is no
    # traversal surface here (AGENTS.md rule 3).
    try:
        existing_alias = identity_aliases.lookup(target_id)
    except identity_aliases.IdentityAliasCorruptedError:
        logger.error(
            'github link callback: identity alias table unreadable, '
            'user_id=%s',
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'identity_table_unavailable'),
            status_code=302,
        )
    if existing_alias is not None and existing_alias.canonical != user_id:
        logger.info(
            'github link callback: target already linked elsewhere '
            'user_id=%s target=%s existing_canonical=%s',
            user_id,
            target_id,
            existing_alias.canonical,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'already_linked_elsewhere'),
            status_code=302,
        )

    # ─── Orphan-conflict check (PRD §2.3 LINK PATH step 3c) ────────────
    # If the GitHub id being linked ALREADY owns a real PocketHands account on
    # disk (an "orphan" from a prior independent sign-up — PRD §0 Scenario C),
    # write NOTHING here: record the outstanding conflict in the caller's
    # pending_merges.json and 302 back with ?link=conflict so the Flutter merge
    # dialog (AC-F5) can offer abandon/migrate. The ``target_id != user_id``
    # guard keeps a (degenerate) self-link from being misread as a conflict.
    orphan_chats = _orphan_chat_count(target_id)
    if target_id != user_id and orphan_chats is not None:
        try:
            _write_pending_merge(
                user_id, target_id, orphan_chats, orphan_username=login
            )
        except OSError as exc:
            logger.error(
                'github link callback: failed to record pending merge '
                '(%s), user_id=%s',
                exc,
                user_id,
            )
            return RedirectResponse(
                url=_failure_redirect(redirect, 'persistence'),
                status_code=302,
            )
        logger.info(
            'github link callback: orphan conflict user_id=%s '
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
    # No-conflict path: link target_id → canonical AND store the GitHub tokens
    # as one all-or-nothing unit (tracker T-LE-S17 "same conflict-detection
    # logic"). The alias row goes FIRST because it is the identity-critical
    # artifact: without it a later "Sign in with GitHub" would resolve to a
    # FRESH github:<id> orphan instead of THIS account (the silent-orphan
    # landmine PRD §9). If the token write below then fails we roll the alias
    # back (best-effort _rollback_alias) so a user-visible "link failed" never
    # leaves a half-linked identity.
    #
    # A self-link (target_id == user_id — a GitHub-primary user re-authorising
    # their OWN github account) writes NO alias row: self-aliases are implicit
    # (PRD §2.4) and identity_aliases.link refuses them. The token refresh still
    # runs, preserving the link=ok outcome.
    alias_written = False
    if target_id != user_id:
        try:
            identity_aliases.link(target_id, user_id)
        except identity_aliases.IdentityAliasCorruptedError:
            logger.error(
                'github link callback: identity alias table unreadable on '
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
                'github link callback: alias write failed (%s), user_id=%s',
                exc,
                user_id,
            )
            return RedirectResponse(
                url=_failure_redirect(redirect, 'persistence'),
                status_code=302,
            )
        alias_written = True

    payload: dict[str, object] = {
        'token': access_token,
        'user_id': str(github_id),
        'host': 'github.com',
        'username': login,
        'linked_at': _utcnow_iso(),
    }
    if isinstance(refresh_token, str) and refresh_token:
        payload['refresh_token'] = refresh_token

    try:
        provider_token_store.set_provider_token(user_id, 'github', payload)
    except (
        provider_token_store.InvalidUserId,
        provider_token_store.InvalidProvider,
    ) as exc:
        if alias_written:
            _rollback_alias(target_id)
        logger.error(
            'github link callback: refusing to persist — invalid id (%s) '
            'for user_id=%s',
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
            'github link callback: persistence error (%s), user_id=%s',
            exc,
            user_id,
        )
        return RedirectResponse(
            url=_failure_redirect(redirect, 'persistence'),
            status_code=302,
        )

    logger.info(
        'github link callback: success user_id=%s github_login=%s',
        user_id,
        login,
    )
    response = RedirectResponse(
        url=_success_redirect(redirect, login), status_code=302
    )
    response.delete_cookie(STATE_COOKIE_NAME, path=COOKIE_PATH)
    response.delete_cookie(REDIRECT_COOKIE_NAME, path=COOKIE_PATH)
    return response
