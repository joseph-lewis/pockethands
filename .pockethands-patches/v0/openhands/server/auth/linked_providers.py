"""FastAPI router for the cross-provider linked-accounts surface.

T-GL-S7 / PRD §1.2. Two endpoints, both Bearer-JWT-gated:

* ``GET  /api/v1/auth/linked-providers`` — Always 200. Returns a list
  of the providers attached to the caller's account. ``github`` is
  ALWAYS present (the JWT itself proves the GitHub login). ``gitlab``
  is present iff ``provider_tokens.json[gitlab]`` exists for the user
  (PRD §1.2).
* ``DELETE /api/v1/auth/linked-providers/gitlab`` — Idempotent. 204
  whether or not a gitlab key existed (PRD §1.2 documents this as the
  "204 either way" choice — T-GL-S19 asserts the second DELETE
  succeeds). NEVER touches the ``github`` key (per-user
  never-clobber-other-keys invariant, AGENTS.md rule 3 / PRD §2.3).

Auth model (PRD §5 rule 11 / T-GL-S14 negative assertion):

The ``?jwt=<...>`` query-param fallback is **strictly scoped to**
``/auth/gitlab/link/start``. These endpoints accept JWTs ONLY via the
``Authorization: Bearer`` header — supplying ``?jwt=`` here returns
401. The dependency ``_require_user_id`` short-circuits to 401 when the
``Authorization`` header is absent BEFORE any JWT validation runs, so a
``?jwt=`` cannot accidentally satisfy auth via the upstream
``get_user_auth`` chain (which might or might not honour query JWTs in
some deployments — we don't trust it, we check the header ourselves).

Unconfigured behaviour (PRD §1.5 / T-GL-S21):

* GET always returns 200 even when the GitLab OAuth env vars are
  unset. Listing must always work — the Flutter Linked-Providers
  screen needs to render the GitHub row regardless of whether GitLab
  linking is currently enabled (PRD §1.5 + T-GL-S21).
* DELETE always returns 204 even when the GitLab OAuth env vars are
  unset. The unlink path mutates only the local provider-tokens file
  and does NOT require the GitLab OAuth credentials to be present;
  blocking it on env-var presence would trap users who linked GitLab
  in a prior deployment and now want out. T-GL-S21 notes this is a
  judgement call and documents either behaviour as acceptable.
"""
from __future__ import annotations

import logging
from typing import Any, Optional

from fastapi import APIRouter, HTTPException, Request, Response, status

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from . import gitlab_refresher, provider_token_store

logger = logging.getLogger(__name__)

linked_providers_router = APIRouter(
    prefix='/api/v1/auth/linked-providers', tags=['linked-providers']
)

#: Provider key for the GitLab entry inside ``provider_tokens.json``
#: (matches the upstream ``ProviderType.GITLAB.value`` — README §A.2).
GITLAB_PROVIDER_KEY = 'gitlab'

#: Provider key for the GitHub entry. The JWT alone proves GitHub
#: linkage, but if the per-user file contains a GitHub block we still
#: surface its ``username`` / ``linked_at`` metadata for a richer GET
#: response.
GITHUB_PROVIDER_KEY = 'github'


async def _require_user_id(request: Request) -> str:
    """Resolve the JWT-derived ``user_id`` from the ``Authorization`` header.

    Raises 401 when:
      * The ``Authorization`` header is missing (defeats ``?jwt=`` query
        fallbacks; PRD §5 rule 11).
      * Upstream JWT validation fails (``HTTPException`` from
        ``get_user_auth`` is re-raised; any other exception collapses to
        401).
      * The validated JWT carries no ``sub`` claim.
    """
    if not request.headers.get('authorization'):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail='Missing authentication',
        )
    try:
        user_auth: UserAuth = await get_user_auth(request)
        user_id = await user_auth.get_user_id()
    except HTTPException:
        raise
    except Exception as exc:  # pragma: no cover - defensive: surface as 401
        logger.info('linked-providers auth error: %s', type(exc).__name__)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail='Invalid authentication',
        ) from exc
    if not user_id or not isinstance(user_id, str):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail='Missing user identity',
        )
    return user_id


def _read_user_tokens(user_id: str) -> dict[str, Any]:
    """Return the user's full provider-tokens dict, ``{}`` on missing file.

    A malformed ``user_id`` is treated as "no tokens" rather than an
    error — the dependency already enforces a valid JWT-derived id, so
    a regex-failure here would be a programming bug, not user input.
    Logging it loudly + returning ``{}`` keeps GET resilient.
    """
    try:
        return provider_token_store.read(user_id)
    except provider_token_store.InvalidUserId:
        logger.error(
            'linked-providers: rejected malformed user_id from JWT'
        )
        return {}
    except provider_token_store.ProviderTokenStoreCorrupted as exc:
        logger.error(
            'linked-providers: provider_tokens.json corrupted: %s', exc
        )
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail='Provider token store corrupted',
        ) from exc


def _username_from_user_id(user_id: str) -> str:
    """Extract the username portion of a ``<provider>:<id>`` user_id.

    The JWT ``sub`` is ``github:<numeric-id>`` (PRD §1.1). For the
    linked-providers GET response the GitHub username field is the
    tail after the colon — that is the "<login from jwt>" the
    T-GL-S19 test references. Falls back to the raw user_id when the
    shape is unexpected (defensive; should not happen because
    ``_require_user_id`` validates via the upstream auth chain).
    """
    _, sep, tail = user_id.partition(':')
    return tail if sep else user_id


def _build_github_entry(
    user_id: str, tokens: dict[str, Any]
) -> dict[str, Any]:
    """Build the GitHub row of the linked-providers response.

    Prefers PocketHands metadata (``username`` / ``linked_at``) baked
    into ``provider_tokens.json[github]`` when present (future-proofs
    against the existing GitHub-OAuth callback gaining those fields),
    falling back to the JWT-derived user_id tail. Never includes the
    access token (PRD §1.2 — "NEVER returns the actual tokens").
    """
    github_block = tokens.get(GITHUB_PROVIDER_KEY)
    username: Optional[str] = None
    linked_at: Optional[str] = None
    if isinstance(github_block, dict):
        candidate = github_block.get('username')
        if isinstance(candidate, str) and candidate:
            username = candidate
        candidate_at = github_block.get('linked_at')
        if isinstance(candidate_at, str) and candidate_at:
            linked_at = candidate_at
    if username is None:
        username = _username_from_user_id(user_id)
    return {
        'kind': GITHUB_PROVIDER_KEY,
        'username': username,
        'linked_at': linked_at,
    }


def _build_gitlab_entry(
    tokens: dict[str, Any],
) -> Optional[dict[str, Any]]:
    """Build the GitLab row if a gitlab block exists, else ``None``.

    The gitlab block is written by ``/auth/gitlab/link/callback`` with
    a full metadata payload (T-GL-S6 — see ``gitlab_oauth.py``). Pulls
    the ``username`` / ``linked_at`` fields verbatim and elides every
    other field — most importantly the ``token`` / ``refresh_token``
    (PRD §1.2 wire-contract — "NEVER returns the actual tokens").
    """
    block = tokens.get(GITLAB_PROVIDER_KEY)
    if not isinstance(block, dict):
        return None
    username_raw = block.get('username')
    username: Optional[str] = (
        username_raw if isinstance(username_raw, str) and username_raw else None
    )
    linked_at_raw = block.get('linked_at')
    linked_at: Optional[str] = (
        linked_at_raw
        if isinstance(linked_at_raw, str) and linked_at_raw
        else None
    )
    return {
        'kind': GITLAB_PROVIDER_KEY,
        'username': username,
        'linked_at': linked_at,
    }


@linked_providers_router.get('')
async def list_linked_providers(request: Request) -> dict[str, Any]:
    """Return the providers attached to the calling user.

    PRD §1.2 wire shape::

        {"providers": [
            {"kind": "github", "username": "...", "linked_at": null},
            {"kind": "gitlab", "username": "...", "linked_at": "..."}
        ]}

    The GitHub entry is ALWAYS present (the JWT proves the link).
    The GitLab entry is present iff the on-disk token file carries a
    ``gitlab`` block. The response is always 200 — never 503 — even
    when the GitLab OAuth env vars are unconfigured (PRD §1.5 /
    T-GL-S21: listing must always work).
    """
    user_id = await _require_user_id(request)
    # Lazy GitLab token refresh (T-OH-S8 / PRD §1.4): opening the Linked
    # Providers screen refreshes a nearly-expired GitLab access token in the
    # background, so the stored token is current before any downstream GitLab
    # API call uses it. Strictly best-effort — a refresh failure (or any
    # unexpected error) must NOT break the listing (PRD §1.5: GET always 200).
    try:
        await gitlab_refresher.maybe_refresh(user_id)
    except Exception:  # noqa: BLE001 — best-effort; never 500 the listing.
        logger.warning(
            'linked-providers: gitlab refresh raised; serving stored token'
        )
    tokens = _read_user_tokens(user_id)
    providers: list[dict[str, Any]] = [_build_github_entry(user_id, tokens)]
    gitlab_entry = _build_gitlab_entry(tokens)
    if gitlab_entry is not None:
        providers.append(gitlab_entry)
    return {'providers': providers}


@linked_providers_router.delete(
    '/gitlab', status_code=status.HTTP_204_NO_CONTENT
)
async def unlink_gitlab(request: Request) -> Response:
    """Remove the calling user's ``gitlab`` provider entry.

    Idempotent: returns 204 whether the entry existed or not (PRD §1.2
    documents this as the "204 either way" choice). Only the calling
    user's file is mutated — the path is built server-side from the
    JWT-derived ``user_id`` (PRD §2.3 / AGENTS.md rule 3). The
    ``github`` key (and any other provider keys) survive untouched —
    the underlying store re-reads the document under the lock and
    deletes only the gitlab key (see ``provider_token_store.py``).

    Unconfigured behaviour: DELETE is permitted even when the GitLab
    OAuth env vars are unset — the unlink mutates only local state
    and does NOT need GitLab credentials (T-GL-S21 — judgement call;
    this is the user-trapping-avoidance branch).
    """
    user_id = await _require_user_id(request)
    try:
        removed = provider_token_store.delete_provider_token(
            user_id, GITLAB_PROVIDER_KEY
        )
    except provider_token_store.InvalidUserId:
        logger.error(
            'linked-providers DELETE: refusing malformed user_id'
        )
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail='Invalid user_id',
        )
    except provider_token_store.InvalidProvider:  # pragma: no cover - constant
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail='Invalid provider',
        )
    except provider_token_store.ProviderTokenStoreCorrupted as exc:
        logger.error(
            'linked-providers DELETE: token store corrupted: %s', exc
        )
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail='Provider token store corrupted',
        ) from exc
    logger.info(
        'linked-providers DELETE: user_id=%s removed=%s', user_id, removed
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)
