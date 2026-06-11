"""FastAPI surface for the GitLab connect path (Git-Push Auto-Deploy, T-G6).

Mounts the JWT-scoped routes the app drives to connect a GitLab project for
auto-deploy (PRD §3.2 GitLab / §4 GitLab connect flow), all under
``/api/v1/web/git/gitlab``:

  GET    /projects                   -> [{repoId, repoFullName, defaultBranch}]  (JWT)
  POST   /connect                    -> create project hook + store connection    (JWT)
  GET    /connections                -> [{connectionId, ...}]  (JWT, owner-scoped)
  DELETE /connections/{connection_id}-> tear down hook + drop connection          (JWT)

The flow (PRD §4 GitLab connect):

1. The app lists the user's **/projects** (their Maintainer+ GitLab repos) using the
   user's OWN GitLab OAuth token (resolved server-side from the per-user provider-
   token store the existing GitLab link flow writes — PRD §3.2 GitLab / §5.4).
2. The user picks a project + branch + the owned site to redeploy; **/connect**
   validates the caller owns that site (owner-scoped site registry — a foreign/
   missing slug → 404, never a cross-user deploy target), generates a per-connection
   ``X-Gitlab-Token`` secret, registers a push **project webhook** on GitLab pointed
   at ``/api/v1/web/git-hook/gitlab`` carrying that token, and stores a
   :class:`GitConnection` (the secret persisted **hashed only**, T-G2). GitLab then
   echoes the token on every push; the inbound endpoint (T-G4) verifies it via
   :meth:`GitConnectionRegistry.secret_matches`.
3. **/connections** lists the caller's GitLab connections; **DELETE** tears down the
   GitLab hook AND drops the local record so no further deploys fire (PRD §4).

**Isolation (PRD §5.2/§5.5):** every route is owner-scoped — the connection store and
the site registry are both keyed by the JWT ``sub``, so a user can neither connect a
site they don't own, enumerate another user's connections, nor delete one. The
per-connection secret is generated server-side, sent ONLY to GitLab, and persisted
as a hash (never returned to any caller).

The GitLab REST client + the user-token resolver are process-wide **injected seams**
(:func:`configure_gitlab_connect`) the app factory binds once and tests replace with
mocks — exactly the ``configure_github_app`` / ``configure_web_deploy`` precedent. All
testable provider logic lives in :mod:`openhands.server.routes.gitlab_connect_flow`
(FastAPI-free, Mac-unit-tested). The site registry is referenced through the
``web_deploy`` module object (``wd._site_registry``) so the per-test reset is honoured
(same discipline as :mod:`openhands.server.routes.web_git_hook`).
"""
from __future__ import annotations

import logging
import time
from typing import Callable, Optional

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict

import openhands.server.routes.web_deploy as wd
from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.routes.apk_build_flow import BuildError
from openhands.server.routes.git_connection import (
    GitConnection,
    GitConnectionRegistry,
    hash_secret,
    new_connection_id,
    new_webhook_secret,
)
from openhands.server.routes.gitlab_connect_flow import (
    GitlabClient,
    build_hook_url,
    create_project_hook,
    default_gitlab_client,
    delete_project_hook,
    gitlab_connect_config,
    list_grantable_projects,
)

logger = logging.getLogger(__name__)

gitlab_connect_router = APIRouter(prefix='/api/v1/web/git/gitlab', tags=['web'])


# --------------------------------------------------------------------------
# Process-wide seams (configured once at app start; tests inject mocks).
# Mirrors github_app.configure_github_app / web_deploy.configure_web_deploy.
# --------------------------------------------------------------------------

#: A resolver from a GoCode ``user_id`` to that user's GitLab OAuth access token
#: (or ``None`` if GitLab isn't linked). Default reads the per-user provider-token
#: store the GitLab link flow writes; tests inject a fake.
GitlabTokenResolver = Callable[[str], Optional[str]]


def _default_token_resolver(user_id: str) -> Optional[str]:
    """Read the user's GitLab access token from the per-user provider-token store.

    Lazily imports :mod:`provider_token_store` so merely importing this route stays
    light (the store pulls in fcntl/lock machinery). Returns ``None`` when GitLab
    isn't linked or the file is absent — the route then degrades to 503/`not linked`.
    """
    from openhands.server.auth import provider_token_store

    try:
        doc = provider_token_store.read(user_id)
    except Exception:  # noqa: BLE001 - missing/corrupt store → treat as not linked
        return None
    entry = doc.get('gitlab') if isinstance(doc, dict) else None
    token = entry.get('token') if isinstance(entry, dict) else None
    return token if isinstance(token, str) and token else None


#: Factory for the GitLab REST client. Default hits the real API; tests inject a fake.
_client_factory: Callable[[], GitlabClient] = default_gitlab_client
#: Resolver for the user's GitLab token (above).
_token_resolver: GitlabTokenResolver = _default_token_resolver
#: Per-user connection store. A module-level instance like
#: web_git_hook._connection_registry so the app factory + tests share a root.
_connection_registry = GitConnectionRegistry()


def configure_gitlab_connect(
    *,
    client_factory: Optional[Callable[[], GitlabClient]] = None,
    token_resolver: Optional[GitlabTokenResolver] = None,
) -> None:
    """Install the process-wide GitLab REST client factory + token resolver.

    Called once from the app factory. Defaults hit the real GitLab API + the real
    provider-token store; tests pass fakes via the same call (the
    ``configure_github_app`` precedent).
    """
    global _client_factory, _token_resolver
    if client_factory is not None:
        _client_factory = client_factory
    if token_resolver is not None:
        _token_resolver = token_resolver


def _reset_gitlab_connect_state_for_tests(
    registry: Optional[GitConnectionRegistry] = None,
) -> None:
    """Test hook — fresh connection store (temp root). Never called in prod."""
    global _connection_registry
    _connection_registry = (
        registry if registry is not None else GitConnectionRegistry()
    )


# --------------------------------------------------------------------------
# Request body + helpers
# --------------------------------------------------------------------------


class GitlabConnectBody(BaseModel):
    """`POST /connect` body. ``extra='forbid'`` so a client can NOT smuggle a
    ``user_id`` (PRD §5) — the owner identity is taken from the JWT only."""

    model_config = ConfigDict(extra='forbid')

    repoId: str
    repoFullName: str
    branch: str
    siteSlug: str


class GitConnectionToggleBody(BaseModel):
    """`PATCH /connections/{id}` body — pause/resume auto-deploy (PRD §4 "Manage:
    toggle"). ``extra='forbid'`` so only the one flippable field is accepted; the
    owner identity is taken from the JWT (a client can NOT smuggle a ``user_id``)."""

    model_config = ConfigDict(extra='forbid')

    autoDeployEnabled: bool


async def _require_user_id(request: Request) -> str:
    """JWT ``sub`` or 401 (mirror github_app._require_user_id)."""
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


def _require_gitlab_token(user_id: str) -> str:
    """Resolve the caller's GitLab token or 503 ``gitlab_not_linked`` (PRD §4.1).

    The connect path needs the user's OWN token to talk to the GitLab API; if GitLab
    isn't linked we can't, so surface a clean 503 the app maps to "Connect GitLab
    first" rather than a generic 500.
    """
    token = _token_resolver(user_id)
    if not token:
        raise HTTPException(
            503,
            {'reason': 'gitlab_not_linked',
             'detail': 'No GitLab account is linked for this user'},
        )
    return token


# --------------------------------------------------------------------------
# Routes
# --------------------------------------------------------------------------


@gitlab_connect_router.get('/projects')
async def gitlab_list_projects(request: Request) -> dict:
    """`GET …/git/gitlab/projects` — the caller's grantable GitLab projects (PRD §4).

    JWT-scoped. Lists the user's Maintainer+ projects via the injected GitLab client
    (authenticated by the user's OWN token, resolved server-side), normalized to the
    ``{repoId, repoFullName, defaultBranch}`` picker shape. 503 if GitLab isn't linked.
    """
    user_id = await _require_user_id(request)
    token = _require_gitlab_token(user_id)
    client = _client_factory()
    try:
        projects = list_grantable_projects(client=client, access_token=token)
    except BuildError as exc:
        return _error_response(exc)
    return {'projects': [p.to_public() for p in projects]}


@gitlab_connect_router.post('/connect')
async def gitlab_connect(request: Request, body: GitlabConnectBody) -> JSONResponse:
    """`POST …/git/gitlab/connect` — register a push hook + store the connection (§4).

    JWT + owner-scoped: the caller must own ``siteSlug`` (a foreign/missing slug →
    404, never a cross-user deploy target, PRD §5.2). Generates a per-connection
    ``X-Gitlab-Token`` secret, registers a push project webhook on GitLab pointed at
    the inbound endpoint carrying it, and persists a :class:`GitConnection` (secret
    stored hashed only). 503 if GitLab isn't linked / the public origin is unset.
    """
    user_id = await _require_user_id(request)

    # Isolation (PRD §5.2): only connect a site the caller owns. Resolve through the
    # web_deploy module object so the per-test site-registry reset is honoured.
    site = wd._site_registry.get(user_id, body.siteSlug)
    if site is None:
        raise HTTPException(
            404,
            {'reason': 'site_not_found',
             'detail': 'unknown site, or not owned by caller'},
        )

    config = gitlab_connect_config()
    if not config.can_build_hook_url:
        raise HTTPException(
            503,
            {'reason': 'public_origin_unconfigured',
             'detail': 'server public origin (OPENHANDS_PUBLIC_BASE_URL) is not set'},
        )

    token = _require_gitlab_token(user_id)
    hook_url = build_hook_url(config.public_base)
    secret = new_webhook_secret()
    client = _client_factory()
    try:
        hook_id = create_project_hook(
            body.repoId,
            hook_url=hook_url,
            token=secret,
            client=client,
            access_token=token,
        )
    except BuildError as exc:
        return _error_response(exc)

    conn = GitConnection(
        connection_id=new_connection_id(),
        user_id=user_id,
        provider='gitlab',
        repo_full_name=body.repoFullName,
        repo_id=str(body.repoId),
        branch=body.branch,
        site_slug=body.siteSlug,
        webhook_secret_hash=hash_secret(secret),
        gitlab_project_hook_id=str(hook_id),
        created_at=time.time(),
    )
    try:
        _connection_registry.put(conn)
    except BuildError as exc:
        return _error_response(exc)
    logger.info(
        'gitlab connect: user_id=%s repo=%s branch=%s slug=%s hook=%s',
        user_id, conn.repo_full_name, conn.branch, conn.site_slug, hook_id,
    )
    return JSONResponse(
        status_code=201,
        content={'status': 'connected', 'connection': conn.to_public()},
    )


@gitlab_connect_router.get('/connections')
async def gitlab_list_connections(request: Request) -> dict:
    """`GET …/git/gitlab/connections` — the caller's GitLab connections (owner-scoped)."""
    user_id = await _require_user_id(request)
    records = [
        c for c in _connection_registry.list_for_user(user_id)
        if c.provider == 'gitlab'
    ]
    return {'connections': [c.to_public() for c in records]}


@gitlab_connect_router.patch('/connections/{connection_id}')
async def gitlab_set_auto_deploy(
    request: Request, connection_id: str, body: GitConnectionToggleBody
) -> JSONResponse:
    """`PATCH …/git/gitlab/connections/:id` — pause/resume auto-deploy (PRD §4).

    JWT + owner-scoped: flips ``auto_deploy_enabled`` on the caller's OWN GitLab
    connection so a user can pause pushes without tearing down the hook (a paused
    connection is skipped by the inbound resolver's ``enabled_only`` filter). A
    foreign/unknown/non-gitlab connection → 404 (never touches another user's row).
    """
    user_id = await _require_user_id(request)
    conn = _connection_registry.get(user_id, connection_id)
    if conn is None or conn.provider != 'gitlab':
        raise HTTPException(
            404,
            {'reason': 'no_connection', 'detail': 'unknown connection'},
        )
    conn.auto_deploy_enabled = body.autoDeployEnabled
    try:
        _connection_registry.put(conn)
    except BuildError as exc:
        return _error_response(exc)
    return JSONResponse(
        status_code=200,
        content={'status': 'updated', 'connection': conn.to_public()},
    )


@gitlab_connect_router.delete('/connections/{connection_id}')
async def gitlab_disconnect(request: Request, connection_id: str) -> JSONResponse:
    """`DELETE …/git/gitlab/connections/:id` — tear down the hook + drop the record (§4).

    JWT + owner-scoped: a foreign/unknown connection → 404 (never deletes another
    user's connection). Best-effort deletes the GitLab project hook, then removes the
    local record — dropping the row is what actually stops further deploys, so the
    disconnect succeeds even if the GitLab-side teardown can't be reached.
    """
    user_id = await _require_user_id(request)
    conn = _connection_registry.get(user_id, connection_id)
    if conn is None or conn.provider != 'gitlab':
        raise HTTPException(
            404,
            {'reason': 'no_connection', 'detail': 'unknown connection'},
        )

    hook_removed = False
    if conn.gitlab_project_hook_id:
        token = _token_resolver(user_id)
        if token:
            hook_removed = delete_project_hook(
                conn.repo_id,
                conn.gitlab_project_hook_id,
                client=_client_factory(),
                access_token=token,
            )

    _connection_registry.delete(user_id, connection_id)
    return JSONResponse(
        status_code=200,
        content={
            'status': 'disconnected',
            'connectionId': connection_id,
            'hookRemoved': hook_removed,
        },
    )


__all__ = [
    'gitlab_connect_router',
    'configure_gitlab_connect',
    '_reset_gitlab_connect_state_for_tests',
]
