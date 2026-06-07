"""FastAPI surface for the GitHub App connect path (Git-Push Auto-Deploy, T-G5).

Mounts the JWT-scoped routes the app drives to connect a GitHub repo for
auto-deploy (PRD §3.2 GitHub / §4 GitHub connect flow), all under
``/api/v1/web/git/github``:

  GET  /install-url                         -> {installUrl, state}   (JWT)
  GET  /setup                               -> store installation->user (signed state)
  GET  /installations                       -> [{installationId, ...}]  (JWT, owner)
  GET  /installations/{installation_id}/repos -> [{repoId, ...}]  (JWT, owner)

The flow:

1. The app calls **/install-url**; the server mints an HMAC-signed ``state`` that
   binds the calling ``user_id`` (reusing :mod:`state_cookie` / ``OPENHANDS_JWT_SECRET``
   — no new secret) and returns the GitHub App install URL carrying it.
2. The user installs the GoCode App on their repos; GitHub redirects to the App's
   setup URL → **/setup** with ``installation_id`` + the echoed ``state``. The
   callback has NO JWT, so the user is recovered from the **signed state only**
   (PRD §5.2 — identity never client-trusted), and the installation→user binding
   is persisted.
3. The app lists the user's **/installations** and the **/repos** grantable under a
   chosen installation (mocked GitHub API in tests, guardrail rule 7); the user
   picks repo+branch and the connection is created (T-G6/T-G8 reuse the
   :class:`GitConnection` store from T-G2).

**Isolation (PRD §5.2/§5.5):** every JWT route is owner-scoped — the repo listing
resolves the installation via the owner-scoped store
(``GithubInstallationRegistry.get(user_id, …)``), so a foreign/unknown installation
reads as 404 and a user can never enumerate another user's repos. The token minted
to list repos is short-lived and never persisted (PRD §5.4).

The GitHub REST client + the App-JWT signer are process-wide **injected seams**
(:func:`configure_github_app`) the app factory binds once and tests replace with
mocks — exactly the ``configure_web_deploy`` precedent. All testable logic lives in
:mod:`openhands.server.routes.github_app_flow` (FastAPI-free, Mac-unit-tested).
"""
from __future__ import annotations

import logging
import time
from typing import Callable, Optional

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import JSONResponse

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.auth import state_cookie
from openhands.server.routes.apk_build_flow import BuildError
from openhands.server.routes.github_app_flow import (
    AppJwtSigner,
    GithubAppClient,
    GithubInstallation,
    GithubInstallationRegistry,
    build_install_url,
    default_app_jwt,
    default_github_app_client,
    github_app_config,
    list_grantable_repos,
)

logger = logging.getLogger(__name__)

github_app_router = APIRouter(prefix='/api/v1/web/git/github', tags=['web'])


# --------------------------------------------------------------------------
# Process-wide seams (configured once at app start; tests inject mocks).
# Mirrors web_deploy.configure_web_deploy.
# --------------------------------------------------------------------------

#: Factory for the GitHub REST client (token mint + repo listing). Default hits
#: the real API; tests inject a fake (PRD §10 / guardrail rule 7).
_client_factory: Callable[[], GithubAppClient] = default_github_app_client
#: Signer for the short-lived App JWT. Default = RS256 via PyJWT + the host
#: private key; tests inject a deterministic fake.
_jwt_signer: AppJwtSigner = default_app_jwt
#: Per-user installation store (installation->user binding). A module-level
#: instance like web_deploy._site_registry so the app factory + tests share a root.
_installation_registry = GithubInstallationRegistry()


def configure_github_app(
    *,
    client_factory: Optional[Callable[[], GithubAppClient]] = None,
    jwt_signer: Optional[AppJwtSigner] = None,
) -> None:
    """Install the process-wide GitHub REST client factory + App-JWT signer.

    Called once from the app factory. Defaults hit the real GitHub API; tests pass
    fakes via the same call (the ``configure_web_deploy`` precedent).
    """
    global _client_factory, _jwt_signer
    if client_factory is not None:
        _client_factory = client_factory
    if jwt_signer is not None:
        _jwt_signer = jwt_signer


def _reset_github_app_state_for_tests(
    registry: Optional[GithubInstallationRegistry] = None,
) -> None:
    """Test hook — fresh installation store (temp root). Never called in prod."""
    global _installation_registry
    _installation_registry = (
        registry if registry is not None else GithubInstallationRegistry()
    )


async def _require_user_id(request: Request) -> str:
    """JWT ``sub`` or 401 (mirror web_deploy._require_user_id)."""
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


def _error_response(exc: BuildError) -> JSONResponse:
    """Map a :class:`BuildError` to its ``{reason, detail}`` JSON (web_deploy shape)."""
    return JSONResponse(
        status_code=exc.status, content={'reason': exc.reason, 'detail': exc.detail}
    )


# --------------------------------------------------------------------------
# Routes
# --------------------------------------------------------------------------


@github_app_router.get('/install-url')
async def github_install_url(request: Request) -> dict:
    """`GET …/git/github/install-url` — the App install URL + signed state (PRD §4).

    JWT-scoped. Mints an HMAC-signed ``state`` binding the caller (so the JWT-less
    /setup callback can rebind the installation to them) and returns the GitHub App
    install URL carrying it. 503 if the App slug isn't configured (PRD §7).
    """
    user_id = await _require_user_id(request)
    config = github_app_config()
    if not config.can_build_install_url:
        raise HTTPException(
            503,
            {'reason': 'github_app_unconfigured',
             'detail': 'GitHub App slug is not configured'},
        )
    try:
        state = state_cookie.mint(user_id)
    except state_cookie.StateCookieMisconfigured as exc:
        # OPENHANDS_JWT_SECRET unset — a server config problem, not user input.
        raise HTTPException(
            503,
            {'reason': 'state_secret_unconfigured', 'detail': str(exc)},
        ) from exc
    return {
        'installUrl': build_install_url(config.app_slug, state),
        'state': state,
    }


@github_app_router.get('/setup')
async def github_setup_callback(
    request: Request,
    installation_id: str = Query(..., alias='installation_id'),
    state: str = Query(..., alias='state'),
    setup_action: Optional[str] = Query(None, alias='setup_action'),
) -> dict:
    """`GET …/git/github/setup` — installation callback (PRD §3.2 / §4).

    PUBLIC (no JWT — GitHub redirects the user's browser here after install). The
    calling user is recovered from the **signed ``state``** ONLY (PRD §5.2), then
    the installation→user binding is persisted. A tampered/expired state → 400; an
    install on a setup_action we don't act on still acks 200.
    """
    try:
        user_id = state_cookie.verify(state)
    except state_cookie.StateCookieInvalid as exc:
        raise HTTPException(
            400, {'reason': 'invalid_state', 'detail': 'state failed verification'}
        ) from exc
    except state_cookie.StateCookieMisconfigured as exc:
        raise HTTPException(
            503, {'reason': 'state_secret_unconfigured', 'detail': str(exc)}
        ) from exc

    inst_id = str(installation_id or '').strip()
    if not inst_id:
        raise HTTPException(
            400, {'reason': 'missing_installation', 'detail': 'no installation_id'}
        )

    # 'request' means the user asked an org admin to approve — nothing to bind yet.
    if setup_action == 'request':
        return {'status': 'pending_approval', 'installationId': inst_id}

    try:
        _installation_registry.put(
            GithubInstallation(
                installation_id=inst_id,
                user_id=user_id,
                account_login=None,
                created_at=time.time(),
            )
        )
    except BuildError as exc:
        return _error_response(exc)
    return {'status': 'connected', 'installationId': inst_id}


@github_app_router.get('/installations')
async def github_list_installations(request: Request) -> dict:
    """`GET …/git/github/installations` — the caller's installations (owner-scoped)."""
    user_id = await _require_user_id(request)
    records = _installation_registry.list_for_user(user_id)
    return {'installations': [r.to_public() for r in records]}


@github_app_router.get('/installations/{installation_id}/repos')
async def github_list_installation_repos(
    request: Request, installation_id: str
) -> dict:
    """`GET …/git/github/installations/:id/repos` — grantable repos (PRD §4).

    JWT + owner-scoped: the installation must belong to the caller (a
    foreign/unknown id → 404, never a leak). Mints a fresh short-lived installation
    token (never persisted, PRD §5.4) and lists the granted repos via the injected
    GitHub client (mocked in tests). 503 if the App can't sign tokens (PRD §7).
    """
    user_id = await _require_user_id(request)
    owned = _installation_registry.get(user_id, installation_id)
    if owned is None:
        raise HTTPException(
            404,
            {'reason': 'no_installation', 'detail': 'unknown installation'},
        )
    config = github_app_config()
    if not config.can_mint_tokens:
        raise HTTPException(
            503,
            {'reason': 'github_app_unconfigured',
             'detail': 'GitHub App id/private key not configured'},
        )
    client = _client_factory()
    try:
        repos = list_grantable_repos(
            owned.installation_id,
            client=client,
            config=config,
            signer=_jwt_signer,
        )
    except BuildError as exc:
        return _error_response(exc)
    return {'repos': [r.to_public() for r in repos]}


__all__ = [
    'github_app_router',
    'configure_github_app',
    '_reset_github_app_state_for_tests',
]
