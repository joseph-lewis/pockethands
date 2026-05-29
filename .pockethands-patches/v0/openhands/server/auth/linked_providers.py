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

import fcntl
import json
import logging
import os
import shutil
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

import jwt

from fastapi import APIRouter, HTTPException, Request, Response, status
from fastapi.responses import JSONResponse

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from . import gitlab_refresher, identity_aliases, provider_token_store

logger = logging.getLogger(__name__)

linked_providers_router = APIRouter(
    prefix='/api/v1/auth/linked-providers', tags=['linked-providers']
)

#: Sibling router for the identity-surface endpoint that lives DIRECTLY under
#: ``/api/v1/auth`` (NOT the ``/linked-providers`` sub-prefix) — the whoami GET
#: (T-LE-S29 / PRD §1.2 / AC-10). Kept in this module so it can reuse the GET
#: listing's entry-builders (``_build_github_entry`` / ``_build_gitlab_entry``)
#: rather than duplicating the provider-row machinery. Mounted alongside
#: ``linked_providers_router`` wherever the auth overlay is wired.
whoami_router = APIRouter(prefix='/api/v1/auth', tags=['whoami'])

#: Provider key for the GitLab entry inside ``provider_tokens.json``
#: (matches the upstream ``ProviderType.GITLAB.value`` — README §A.2).
GITLAB_PROVIDER_KEY = 'gitlab'

#: Provider key for the GitHub entry. The JWT alone proves GitHub
#: linkage, but if the per-user file contains a GitHub block we still
#: surface its ``username`` / ``linked_at`` metadata for a richer GET
#: response.
GITHUB_PROVIDER_KEY = 'github'

#: Transient per-user file recording an outstanding link-conflict for the
#: signed-in canonical user. WRITTEN by the link callbacks
#: (``gitlab_oauth._write_pending_merge`` / ``github_link``) when they detect
#: an orphan account (PRD §2.3 LINK PATH step 3c); READ + cleared here by
#: ``POST /merge`` (T-LE-S21 / PRD §2.3 MERGE PATH steps 2 + 5). The name MUST
#: stay identical to ``gitlab_oauth.PENDING_MERGES_FILENAME`` /
#: ``github_link.PENDING_MERGES_FILENAME`` — the two writers and this reader
#: address the SAME file under the canonical user's dir.
PENDING_MERGES_FILENAME = 'pending_merges.json'

#: §1.3 rule: a merge is refused (409 ``orphan_recently_active``) when the
#: orphan account has been touched within this window. There is no per-sign-in
#: last-seen marker in the overlay today (the login callback only mints a JWT —
#: ``gitlab_oauth.gitlab_login_callback``), so the orphan user-dir mtime is the
#: available activity proxy: it is set when the dir is first materialised on
#: first sign-in and advances whenever the orphan writes chats/settings. A
#: future PRD can add a precise ``last_seen.json`` (FOLLOW-UP) — until then this
#: keeps the §9 "attacker steals a live account by linking it as their orphan"
#: footgun guarded. T-LE-S25 simulates recent activity via ``os.utime`` on the
#: orphan dir.
RECENTLY_ACTIVE_WINDOW_SECONDS = 300

#: The two merge strategies the wire contract accepts (PRD §1.2 ``/merge`` body).
#: ``abandon_orphan`` ships in T-LE-S21; ``migrate_into_current`` is the
#: high-risk path isolated to T-LE-S23 (§7 oracle guidance — "abandon first,
#: migrate second"). Both ship in this file.
_STRATEGY_ABANDON = 'abandon_orphan'
_STRATEGY_MIGRATE = 'migrate_into_current'
_VALID_STRATEGIES = frozenset({_STRATEGY_ABANDON, _STRATEGY_MIGRATE})

#: Owner-only perms mirrored from the sibling stores (provider_token_store
#: 0o700/0o600) for any dir/file this module touches on the merge path.
_USER_DIR_MODE = 0o700
_PENDING_MERGES_FILE_MODE = 0o600
#: Owner-only mode for per-user files the migrate path writes/rewrites under the
#: canonical dir (settings.json, mcp_opt_ins.json, notification token files).
_USER_FILE_MODE = 0o600

#: Per-user sub-trees + files the §4.1 migrate path touches. The orphan's
#: sandbox container is deliberately NOT migrated (§4.1 last row / §7 oracle
#: guidance) — see docs/follow_ups.md for the archival follow-up.
_CHATS_DIRNAME = 'chats'
_SETTINGS_FILENAME = 'settings.json'
_LLM_PROFILES_DIRNAME = 'llm_profiles'
_RULES_DIRNAME = 'rules'
_MCP_OPT_INS_FILENAME = 'mcp_opt_ins.json'
_NOTIFICATIONS_DIRNAME = 'notifications'
#: Append-only audit-style trees copied (suffix-on-collision) by the migrate
#: path (§4.1 "oauth_logs/, secret_metadata/, other audit-style trees").
_AUDIT_DIRNAMES = ('oauth_logs', 'secret_metadata')

#: Collision suffix for a migrated conversation dir whose name already exists
#: under the canonical's ``chats/`` (§4.1 — "never overwrite a canonical chat").
_CHAT_COLLISION_SUFFIX = '.from-merged-orphan'
#: Collision suffix for a migrated profile / rule / audit entry whose name
#: clashes with the canonical's (§4.1 — none overwritten, both sets coexist).
_ORPHAN_COLLISION_SUFFIX = '.from-orphan'

#: GLOBAL append-only merge audit log (PRD §4.3). A SIBLING of
#: ``identity_aliases.json`` (NOT under any per-user dir) so it rides the SAME
#: ``OPENHANDS_USERS_DIR`` override and lands on the persisted ``/.openhands``
#: volume. Every successful merge appends ONE JSON line; the running code NEVER
#: reads it back — it is an audit trail only (§4.3).
MERGE_AUDIT_FILENAME = 'merge_audit.jsonl'
#: Owner-only mode for the audit log (it records identity ids + the initiating
#: JWT iat — same privacy posture as the alias-table backups).
_MERGE_AUDIT_FILE_MODE = 0o600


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
    user_id: str,
    tokens: dict[str, Any],
    jwt_login: Optional[str] = None,
) -> dict[str, Any]:
    """Build the GitHub row of the linked-providers response.

    Username resolution precedence (T-3a — fixes the "Linked Providers
    shows a number, not the handle" bug for a GitHub-primary user):

    1. ``provider_tokens.json[github].username`` — the GitHub ``login``
       persisted by the GitHub LINK callback (``github_link.py``) for a
       GitLab-primary user who linked GitHub.
    2. ``jwt_login`` — the GitHub handle carried in the sign-in JWT's
       ``login`` claim. The primary-login callback
       (``github_oauth_user_auth.github_callback``) mints a JWT with
       ``login=<handle>`` but writes NO ``provider_tokens.json[github]``
       block, so for a GitHub-primary user this is the ONLY place the
       real login lives. The caller passes it ONLY when the canonical
       primary is GitHub (so another provider's handle never populates
       the GitHub row — see :func:`list_linked_providers`).
    3. The JWT-``sub`` tail — last-resort fallback (the numeric id). This
       is what the screen used to render verbatim (the reported bug).

    Never includes the access token (PRD §1.2 — "NEVER returns the
    actual tokens").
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
    if username is None and isinstance(jwt_login, str) and jwt_login:
        username = jwt_login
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
    # T-3a: resolve the GitHub login handle (not the numeric JWT-`sub` id) for
    # the github row. The sign-in JWT carries the handle in its ``login`` claim
    # — read it (the token is already verified by ``_require_user_id``; this is
    # a claims-only read, never an auth gate). Honoured ONLY when the caller's
    # canonical primary IS github: for a gitlab-primary caller the ``login``
    # claim is the GitLab handle and must not leak into the GitHub row (the
    # github block in ``tokens`` already carries the right login in that case).
    jwt_login: Optional[str] = None
    if user_id.startswith(f'{GITHUB_PROVIDER_KEY}:'):
        login_claim = _jwt_claims_from_request(request).get('login')
        if isinstance(login_claim, str) and login_claim and not login_claim.isdigit():
            jwt_login = login_claim
    providers: list[dict[str, Any]] = [
        _build_github_entry(user_id, tokens, jwt_login=jwt_login)
    ]
    gitlab_entry = _build_gitlab_entry(tokens)
    if gitlab_entry is not None:
        providers.append(gitlab_entry)
    return {'providers': providers}


# ─── Identity surface (T-LE-S29 / PRD §1.2 / §2.2 / AC-10) ───────────────


def _jwt_claims_from_request(request: Request) -> dict[str, Any]:
    """Best-effort read of the caller JWT's claims for the whoami surface.

    The token has ALREADY been cryptographically verified by
    :func:`_require_user_id` before this runs, so an unverified claims read is
    sufficient for the purely informational ``auth_provider`` / ``auth_provider_id``
    / ``login`` fields (PRD §1.1 — these claims are NEVER used for auth or
    path-construction). Any failure (missing/malformed header, non-JWT token)
    yields ``{}`` so whoami degrades to the canonical-only surface rather than
    500-ing on a token the auth chain already accepted.
    """
    auth = request.headers.get('authorization') or ''
    if not auth.lower().startswith('bearer '):
        return {}
    token = auth[len('bearer '):].strip()
    try:
        claims = jwt.decode(token, options={'verify_signature': False})
    except jwt.PyJWTError:
        return {}
    return claims if isinstance(claims, dict) else {}


def _whoami_provider_rows(
    canonical_user_id: str, tokens: dict[str, Any]
) -> list[dict[str, Any]]:
    """Build the symmetric ``linked_providers`` list for the whoami surface.

    Reuses the GET-listing entry-builders (:func:`_build_github_entry` /
    :func:`_build_gitlab_entry`) but — unlike the github-always
    :func:`list_linked_providers` — emits rows symmetrically for either primary:

    * The PRIMARY provider (the prefix of the canonical ``sub``) is ALWAYS
      present. When no token block exists for it yet (a fresh primary sign-in
      mints a JWT without writing ``provider_tokens.json`` — recon §"login
      callback"), the row is synthesised from the canonical id.
    * The OTHER provider is present iff a token block for it exists (i.e. it has
      been linked — PRD §0 Scenario A/B).

    The primary row is listed FIRST so the Flutter Linked-Providers screen
    (AC-F4) can render it as "Primary" without re-parsing the JWT.
    """
    primary_provider = canonical_user_id.split(':', 1)[0]
    github_present = primary_provider == GITHUB_PROVIDER_KEY or isinstance(
        tokens.get(GITHUB_PROVIDER_KEY), dict
    )
    gitlab_present = primary_provider == GITLAB_PROVIDER_KEY or isinstance(
        tokens.get(GITLAB_PROVIDER_KEY), dict
    )
    rows_by_kind: dict[str, dict[str, Any]] = {}
    if github_present:
        rows_by_kind[GITHUB_PROVIDER_KEY] = _build_github_entry(
            canonical_user_id, tokens
        )
    if gitlab_present:
        gitlab_entry = _build_gitlab_entry(tokens)
        if gitlab_entry is None:
            # GitLab is the primary but no token block has been written yet —
            # synthesise the row from the canonical id (mirrors the github-side
            # fallback baked into _build_github_entry).
            gitlab_entry = {
                'kind': GITLAB_PROVIDER_KEY,
                'username': _username_from_user_id(canonical_user_id),
                'linked_at': None,
            }
        rows_by_kind[GITLAB_PROVIDER_KEY] = gitlab_entry
    ordered_kinds = [primary_provider] + [
        kind
        for kind in (GITHUB_PROVIDER_KEY, GITLAB_PROVIDER_KEY)
        if kind != primary_provider
    ]
    return [rows_by_kind[kind] for kind in ordered_kinds if kind in rows_by_kind]


@whoami_router.get('/whoami')
async def whoami(request: Request) -> dict[str, Any]:
    """Return the calling user's full identity surface (PRD §1.2 / AC-10).

    Wire shape::

        {"canonical_user_id": "github:42229769",
         "primary_provider":  "github",
         "auth_provider":     "gitlab",
         "auth_provider_id":  "gitlab:7891011",
         "login":             "joseph-on-gitlab",
         "linked_providers":  [{"kind": ..., "username": ..., "linked_at": ...}, ...]}

    ``canonical_user_id`` is the JWT ``sub`` (the canonical identity — NEVER the
    provider used this session, PRD §1.1) and ``primary_provider`` is its prefix.
    ``auth_provider`` / ``auth_provider_id`` / ``login`` are the informational
    this-session claims (PRD §2.2) read from the already-verified token; a JWT
    minted before those claims existed (pre-T-LE-S8) degrades ``auth_provider`` to
    the primary provider and ``auth_provider_id`` to the canonical id (the user
    signed in directly as their canonical). The Flutter account UI (AC-F4/F6/F7)
    uses ``primary_provider`` + ``auth_provider`` rather than parsing the JWT
    client-side.
    """
    canonical_user_id = await _require_user_id(request)
    claims = _jwt_claims_from_request(request)
    primary_provider = canonical_user_id.split(':', 1)[0]
    auth_provider = claims.get('auth_provider')
    if not isinstance(auth_provider, str) or not auth_provider:
        auth_provider = primary_provider
    auth_provider_id = claims.get('auth_provider_id')
    if not isinstance(auth_provider_id, str) or not auth_provider_id:
        auth_provider_id = canonical_user_id
    login_raw = claims.get('login')
    login = login_raw if isinstance(login_raw, str) and login_raw else None
    tokens = _read_user_tokens(canonical_user_id)
    return {
        'canonical_user_id': canonical_user_id,
        'primary_provider': primary_provider,
        'auth_provider': auth_provider,
        'auth_provider_id': auth_provider_id,
        'login': login,
        'linked_providers': _whoami_provider_rows(canonical_user_id, tokens),
    }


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


def _has_other_linked_provider(user_id: str, primary_provider: str) -> bool:
    """Return ``True`` iff a provider OTHER than ``primary_provider`` is linked.

    A provider is "linked" iff a block for it exists in the caller's
    ``provider_tokens.json`` — the SAME notion the GET listing uses
    (:func:`_build_gitlab_entry`), so the server's unlink-refusal decision stays
    consistent with what the Flutter Linked-Providers screen renders from the
    listing. Used by :func:`unlink_github` to decide whether unlinking the
    primary would leave the account with no linked provider surface (PRD §0
    Scenario E / §1.2 — "refuses to leave the user account orphan'd").
    """
    tokens = _read_user_tokens(user_id)
    return any(
        isinstance(block, dict) and key != primary_provider
        for key, block in tokens.items()
    )


@linked_providers_router.delete('/github')
async def unlink_github(request: Request) -> Response:
    """Remove the calling user's ``github`` provider entry (PRD §1.2).

    Symmetric to :func:`unlink_gitlab` with ONE extra guard (PRD §1.2 row /
    §0 Scenario E / §9): when GitHub is the caller's CURRENT canonical primary
    (the JWT ``sub`` is a ``github:<id>``) AND no other provider is linked, the
    unlink is REFUSED with 400 ``cannot_unlink_primary_provider`` — removing it
    would leave the account with no linked provider surface. When GitHub is a
    *secondary* (the canonical is ``gitlab:<id>`` and GitHub was linked later),
    the unlink always proceeds.

    Otherwise identical to the GitLab unlink: idempotent (204 whether or not a
    ``github`` block existed), the path is built server-side from the
    JWT-derived ``user_id`` (PRD §2.3 / AGENTS.md rule 3), and the other
    provider keys (e.g. ``gitlab``) survive untouched — the store deletes only
    the ``github`` key.

    Scope note: like the existing ``DELETE /gitlab``, this removes only the
    provider-token block; it does NOT delete the identity-alias row. Alias-row
    removal on unlink (PRD §0 Scenario D) is a separate symmetric change owed by
    BOTH endpoints — tracked in docs/follow_ups.md.
    """
    user_id = await _require_user_id(request)
    primary_provider = user_id.split(':', 1)[0]
    if primary_provider == GITHUB_PROVIDER_KEY and not _has_other_linked_provider(
        user_id, GITHUB_PROVIDER_KEY
    ):
        return JSONResponse(
            status_code=status.HTTP_400_BAD_REQUEST,
            content={
                'reason': 'cannot_unlink_primary_provider',
                'hint': (
                    'Sign in with your other linked provider first, then '
                    'unlink GitHub from there.'
                ),
            },
        )
    try:
        removed = provider_token_store.delete_provider_token(
            user_id, GITHUB_PROVIDER_KEY
        )
    except provider_token_store.InvalidUserId:
        logger.error(
            'linked-providers DELETE github: refusing malformed user_id'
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
            'linked-providers DELETE github: token store corrupted: %s', exc
        )
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail='Provider token store corrupted',
        ) from exc
    logger.info(
        'linked-providers DELETE github: user_id=%s removed=%s', user_id, removed
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# ─── Merge path (T-LE-S21 / PRD §2.3 MERGE PATH + §4.1) ──────────────────


def _now_iso() -> str:
    """Return the current UTC time as ``YYYY-MM-DDTHH:MM:SSZ`` (PRD §2.4 shape)."""
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _iso_from_epoch(epoch: float) -> str:
    """Render a POSIX timestamp as ``YYYY-MM-DDTHH:MM:SSZ`` UTC.

    Used for the ``last_seen_at`` field of the 409 ``orphan_recently_active``
    body (PRD §1.3) — the orphan dir's mtime turned into the same ISO shape the
    rest of the overlay emits.
    """
    return datetime.fromtimestamp(epoch, tz=timezone.utc).strftime(
        '%Y-%m-%dT%H:%M:%SZ'
    )


def _user_dir(user_id: str) -> Path:
    """Return ``~/.openhands/users/<user_id>/`` (PRD §0.2 / §2.3 root).

    Resolved via :func:`provider_token_store._users_root` so the
    ``$HOME`` / ``OPENHANDS_USERS_DIR`` override the rest of the auth overlay
    honours applies here too — the alias store, token store, and this merge
    path MUST all agree on where ``<user_id>/`` lives.
    """
    return provider_token_store._users_root() / user_id


def _read_pending_entry(
    canonical_user_id: str, orphan_provider_id: str
) -> Optional[dict[str, Any]]:
    """Return the pending-merge row for ``orphan_provider_id``, else ``None``.

    Reads ``~/.openhands/users/<canonical>/pending_merges.json`` under a shared
    lock and returns the ``pending[orphan_provider_id]`` object the link
    callback recorded (PRD §2.3 LINK PATH step 3c / MERGE PATH step 2). ``None``
    means there is NO outstanding conflict for that orphan — the endpoint turns
    that into 404 (PRD §1.2 "404 if no conflict outstanding").

    A missing OR corrupt transient file collapses to ``None`` (no conflict):
    the file carries no authority on its own — ``gitlab_oauth._write_pending_merge``
    rebuilds a corrupt one rather than trusting it, and the merge endpoint
    likewise refuses to act on an unreadable conflict record.
    """
    path = _user_dir(canonical_user_id) / PENDING_MERGES_FILENAME
    if not path.exists():
        return None
    fd = os.open(str(path), os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_SH)
        try:
            raw = _read_all(fd)
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)
    if not raw.strip():
        return None
    try:
        parsed = json.loads(raw)
    except ValueError:
        logger.warning(
            'merge: pending_merges.json for %s is corrupt; treating as no '
            'outstanding conflict',
            canonical_user_id,
        )
        return None
    if not isinstance(parsed, dict):
        return None
    pending = parsed.get('pending')
    if not isinstance(pending, dict):
        return None
    entry = pending.get(orphan_provider_id)
    return entry if isinstance(entry, dict) else None


def _clear_pending_entry(
    canonical_user_id: str, orphan_provider_id: str
) -> None:
    """Drop the ``orphan_provider_id`` row from the caller's pending merges.

    PRD §2.3 MERGE PATH step 5 ("clear pending_merges.json"). Removes ONLY the
    resolved orphan's row under ``LOCK_EX`` (a user mid-conflict on two
    providers keeps the other row); the file is left in place with the
    remaining rows. A missing/corrupt file is a no-op — there is nothing
    authoritative to clear.
    """
    path = _user_dir(canonical_user_id) / PENDING_MERGES_FILENAME
    if not path.exists():
        return
    fd = os.open(str(path), os.O_RDWR)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            raw = _read_all(fd)
            if not raw.strip():
                return
            try:
                parsed = json.loads(raw)
            except ValueError:
                return
            if not isinstance(parsed, dict):
                return
            pending = parsed.get('pending')
            if not isinstance(pending, dict) or orphan_provider_id not in pending:
                return
            del pending[orphan_provider_id]
            parsed['last_modified'] = _now_iso()
            serialised = json.dumps(
                parsed, indent=2, sort_keys=True, ensure_ascii=False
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


def _read_all(fd: int) -> bytes:
    """Read the entire file behind ``fd`` from offset 0 (caller holds the lock)."""
    os.lseek(fd, 0, os.SEEK_SET)
    chunks: list[bytes] = []
    while True:
        buf = os.read(fd, 65536)
        if not buf:
            break
        chunks.append(buf)
    return b''.join(chunks)


@linked_providers_router.post('/merge')
async def merge_linked_providers(request: Request) -> Any:
    """Resolve an outstanding orphan-account link conflict (PRD §2.3 MERGE PATH).

    Body (PRD §1.2)::

        {"orphan_provider_id": "gitlab:7891011",
         "strategy": "abandon_orphan" | "migrate_into_current"}

    Auth is Bearer-JWT-only (``_require_user_id``) and the canonical identity is
    taken from the JWT ``sub`` — NEVER from the body. The body only names which
    orphan the caller is resolving; the alias row written always points
    ``orphan → caller's-own-canonical``, so a stolen-JWT attacker can only ever
    fold an orphan into THEIR OWN account, never claim a third party's canonical
    (AC-11 isolation gate / §9 footgun table).

    Both strategies share the same pre-flight guards (§2.3 MERGE PATH):

    1. Confirm the caller has an outstanding conflict for ``orphan_provider_id``
       (read ``pending_merges.json``). 404 ``no_pending_conflict`` if not.
    2. If the orphan dir is already gone, a concurrent merge won the race —
       409 ``merge_in_progress`` (PRD §1.2 "409 if another merge is in flight").
    3. If the orphan is already aliased to a DIFFERENT canonical, 409
       ``already_linked_elsewhere`` (defends the §9 account-takeover path).
    4. If the orphan has been active within the last 5 minutes, 409
       ``orphan_recently_active`` (PRD §1.3 — stops "stealing" a live account).

    Then the two strategies diverge on step 5:

    * ``abandon_orphan`` (T-LE-S21): snapshot the orphan's provider tokens,
      rename the orphan dir to ``<orphan>.orphan-<ts>/`` (preserved, never
      deleted — §4.2), write the alias row ``orphan → canonical``, copy the
      orphan provider's tokens onto the canonical user, clear the pending row.
    * ``migrate_into_current`` (T-LE-S23): same snapshot, then migrate the
      orphan's data (chats / settings / profiles / rules / MCP opt-ins /
      notifications / audit trees — §4.1) INTO the canonical dir, rename the
      orphan dir to ``<orphan>.merged-<ts>/`` (§4.2), then the same alias +
      token + pending-row finalisation. The orphan's sandbox container is NOT
      migrated (§4.1 last row / §7 oracle guidance).

    Both return 200 with ``{canonical_user_id, orphan_archived_to}`` (PRD §1.2
    row 7 — the documented body shape for either strategy).
    """
    canonical_user_id = await _require_user_id(request)
    try:
        provider_token_store._validate_user_id(canonical_user_id)
    except provider_token_store.InvalidUserId as exc:
        # The JWT sub failed the path-safe regex — refuse before touching disk.
        logger.error('merge: refusing malformed canonical user_id from JWT')
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail='Invalid user identity',
        ) from exc

    try:
        body = await request.json()
    except Exception as exc:  # noqa: BLE001 — any decode error is a 400.
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail='Request body must be valid JSON',
        ) from exc
    if not isinstance(body, dict):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail='Request body must be a JSON object',
        )

    orphan_provider_id = body.get('orphan_provider_id')
    strategy = body.get('strategy')
    if not isinstance(orphan_provider_id, str):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail='orphan_provider_id is required',
        )
    try:
        provider_token_store._validate_user_id(orphan_provider_id)
    except provider_token_store.InvalidUserId as exc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail='orphan_provider_id is malformed',
        ) from exc
    if strategy not in _VALID_STRATEGIES:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f'strategy must be one of {sorted(_VALID_STRATEGIES)}',
        )
    if orphan_provider_id == canonical_user_id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail='cannot merge an account into itself',
        )

    # Step 1 — must have an outstanding conflict for this orphan (PRD §1.2).
    entry = _read_pending_entry(canonical_user_id, orphan_provider_id)
    if entry is None:
        return JSONResponse(
            status_code=status.HTTP_404_NOT_FOUND,
            content={'reason': 'no_pending_conflict'},
        )

    # Step 2 — orphan dir gone ⇒ a concurrent merge already moved it (§1.2 409).
    orphan_dir = _user_dir(orphan_provider_id)
    if not orphan_dir.is_dir():
        return JSONResponse(
            status_code=status.HTTP_409_CONFLICT,
            content={'reason': 'merge_in_progress'},
        )

    # Step 3 — orphan already aliased elsewhere ⇒ refuse (§9 takeover guard).
    try:
        existing = identity_aliases.lookup(orphan_provider_id)
    except identity_aliases.IdentityAliasCorruptedError:
        logger.error(
            'merge: identity alias table unreadable; refusing merge for %s '
            '(restore from identity_aliases.json.bak.<ts>)',
            orphan_provider_id,
        )
        return JSONResponse(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            content={'error': 'identity_table_unavailable'},
        )
    if existing is not None and existing.canonical != canonical_user_id:
        return JSONResponse(
            status_code=status.HTTP_409_CONFLICT,
            content={
                'reason': 'already_linked_elsewhere',
                'existing_canonical': existing.canonical,
            },
        )

    # Step 4 — orphan recently active ⇒ refuse (§1.3 live-account guard).
    last_active = orphan_dir.stat().st_mtime
    if time.time() - last_active < RECENTLY_ACTIVE_WINDOW_SECONDS:
        return JSONResponse(
            status_code=status.HTTP_409_CONFLICT,
            content={
                'reason': 'orphan_recently_active',
                'last_seen_at': _iso_from_epoch(last_active),
            },
        )

    # Step 5 — snapshot the orphan's provider tokens BEFORE any rename moves the
    # file out from under us (§2.3 MERGE PATH step 4a / §4.1), then apply the
    # chosen strategy. The snapshot is best-effort: a missing/corrupt token file
    # yields ``None`` — the alias row is the identity-critical artifact, tokens
    # only make the orphan provider authenticated (re-OAuth recovers otherwise).
    orphan_provider = orphan_provider_id.split(':', 1)[0]
    orphan_block = _snapshot_orphan_provider_block(
        orphan_provider_id, orphan_provider
    )
    # Informational §4.3 breadcrumb — the JWT is already verified by
    # _require_user_id; this is an unverified claims read, never an auth gate.
    initiated_iat = _jwt_iat_from_request(request)

    if strategy == _STRATEGY_MIGRATE:
        # Migrate the orphan's data INTO the canonical dir while the orphan dir
        # still lives at its original path (§4.1), THEN archive + finalise.
        migration = _migrate_into_current(
            orphan_dir, _user_dir(canonical_user_id)
        )
        archived = _archive_orphan_dir(orphan_dir, orphan_provider_id, 'merged')
        _finalise_merge_links(
            canonical_user_id, orphan_provider_id, orphan_provider, orphan_block
        )
        _write_merge_audit(
            canonical_user_id=canonical_user_id,
            orphan_provider_id=orphan_provider_id,
            strategy=strategy,
            orphan_archived_to=archived.name,
            initiated_by_jwt_iat=initiated_iat,
            migration_stats=migration,
        )
        logger.info(
            'merge migrate ok: canonical=%s orphan=%s archived=%s '
            'tokens_copied=%s migration=%s',
            canonical_user_id,
            orphan_provider_id,
            archived.name,
            isinstance(orphan_block, dict),
            migration,
        )
        return {
            'canonical_user_id': canonical_user_id,
            'orphan_archived_to': archived.name,
        }

    # abandon_orphan — rename the orphan dir out of the way, then finalise.
    archived = _archive_orphan_dir(orphan_dir, orphan_provider_id, 'orphan')
    _finalise_merge_links(
        canonical_user_id, orphan_provider_id, orphan_provider, orphan_block
    )
    _write_merge_audit(
        canonical_user_id=canonical_user_id,
        orphan_provider_id=orphan_provider_id,
        strategy=strategy,
        orphan_archived_to=archived.name,
        initiated_by_jwt_iat=initiated_iat,
    )
    logger.info(
        'merge abandon ok: canonical=%s orphan=%s archived=%s tokens_copied=%s',
        canonical_user_id,
        orphan_provider_id,
        archived.name,
        isinstance(orphan_block, dict),
    )
    return {
        'canonical_user_id': canonical_user_id,
        'orphan_archived_to': archived.name,
    }


# ─── Merge finalisation + archival (shared by both strategies) ───────────


def _snapshot_orphan_provider_block(
    orphan_provider_id: str, orphan_provider: str
) -> Optional[dict[str, Any]]:
    """Return the orphan's ``<provider>`` token block, or ``None`` if absent.

    Best-effort read of ``users/<orphan>/provider_tokens.json`` BEFORE any
    rename (§2.3 MERGE PATH step 4a). A missing/corrupt/invalid file yields
    ``None`` — the tokens are non-critical (the alias row is what makes "login
    with either" work; the orphan provider re-OAuths if its token is lost).
    """
    try:
        orphan_tokens = provider_token_store.read(orphan_provider_id)
    except (
        provider_token_store.InvalidUserId,
        provider_token_store.ProviderTokenStoreCorrupted,
    ):
        return None
    block = orphan_tokens.get(orphan_provider)
    return block if isinstance(block, dict) else None


def _archive_orphan_dir(
    orphan_dir: Path, orphan_provider_id: str, marker: str
) -> Path:
    """Rename ``orphan_dir`` to a preserved ``<orphan>.<marker>-<ts>/`` sibling.

    ``marker`` is ``orphan`` (abandon, §4.2) or ``merged`` (migrate, §4.2). The
    dir is MOVED, never deleted — preserved for support / accidental-loss
    recovery (§4.2). Returns the archive :class:`~pathlib.Path`.
    """
    archived = orphan_dir.with_name(
        f'{orphan_provider_id}.{marker}-{int(time.time())}'
    )
    if archived.exists():  # pragma: no cover - same-second collision is rare
        archived = orphan_dir.with_name(
            f'{orphan_provider_id}.{marker}-{time.time_ns()}'
        )
    orphan_dir.rename(archived)
    return archived


def _finalise_merge_links(
    canonical_user_id: str,
    orphan_provider_id: str,
    orphan_provider: str,
    orphan_block: Optional[dict[str, Any]],
) -> None:
    """Write the alias row, copy the orphan provider tokens, clear the pending row.

    Shared finalisation for both strategies (§2.3 MERGE PATH steps 4-5). The
    alias row ``orphan → canonical`` is written FIRST — it is the
    identity-critical artifact (§9), so any racing "Sign in with <orphan
    provider>" resolves to the canonical rather than materialising a fresh orphan
    dir. The orphan provider's token block (when present) is then copied onto the
    canonical's ``provider_tokens.json`` (§4.1), and the resolved pending row is
    dropped (§2.3 step 5).
    """
    identity_aliases.link(orphan_provider_id, canonical_user_id)
    if isinstance(orphan_block, dict):
        provider_token_store.set_provider_token(
            canonical_user_id, orphan_provider, orphan_block
        )
    _clear_pending_entry(canonical_user_id, orphan_provider_id)


# ─── Merge audit log (T-LE-S26 / PRD §4.3) ───────────────────────────────


def _merge_audit_path() -> Path:
    """Resolve the GLOBAL ``merge_audit.jsonl`` path (PRD §4.3).

    A SIBLING of ``identity_aliases.json`` (``_users_root().parent`` — NOT under
    any per-user dir), so it rides the SAME ``OPENHANDS_USERS_DIR`` override
    :func:`provider_token_store._users_root` honours and lands on the persisted
    ``/.openhands`` volume rather than the ephemeral container home. Mirrors
    ``identity_aliases._default_alias_path``.
    """
    return provider_token_store._users_root().parent / MERGE_AUDIT_FILENAME


def _jwt_iat_from_request(request: Request) -> Optional[int]:
    """Best-effort read of the caller JWT's ``iat`` for the audit row (§4.3).

    The token has ALREADY been cryptographically verified by
    :func:`_require_user_id` before this runs, so an unverified claims read is
    sufficient for the purely informational ``initiated_by_jwt_iat`` breadcrumb
    (it is NEVER used for auth). Any failure — missing/malformed header, non-JWT
    token, absent/ non-integer ``iat`` — yields ``None``: a missing audit field
    must never fail an otherwise-successful merge.
    """
    auth = request.headers.get('authorization') or ''
    if not auth.lower().startswith('bearer '):
        return None
    token = auth[len('bearer '):].strip()
    try:
        claims = jwt.decode(token, options={'verify_signature': False})
    except jwt.PyJWTError:
        return None
    iat = claims.get('iat')
    return iat if isinstance(iat, int) else None


def _write_merge_audit(
    *,
    canonical_user_id: str,
    orphan_provider_id: str,
    strategy: str,
    orphan_archived_to: str,
    initiated_by_jwt_iat: Optional[int],
    migration_stats: Optional[dict[str, Any]] = None,
) -> None:
    """Append one well-formed merge record to ``~/.openhands/merge_audit.jsonl`` (§4.3).

    APPEND-ONLY, ``LOCK_EX``-serialised, fsync'd. The running code NEVER reads
    this file back — it is an audit trail only (§4.3), so there is no parse path
    to break and a corrupt prior line cannot wedge a future write.

    A ``migrate_into_current`` merge passes ``migration_stats`` (the per-item
    counts the §4.1 helpers returned — ``chats_migrated`` / ``chats_collided`` /
    ``settings_keys_merged`` / ``settings_keys_kept_canonical`` /
    ``profiles_collided`` …), which are folded into the row to match the §4.3
    schema; an ``abandon_orphan`` merge migrates nothing, so the row is just the
    core identity / strategy / archive fields. A write failure is swallowed (and
    logged) — losing an audit breadcrumb must NOT fail a merge that already
    mutated the user's data on disk.
    """
    record: dict[str, Any] = {
        'ts': _now_iso(),
        'canonical': canonical_user_id,
        'orphan': orphan_provider_id,
        'strategy': strategy,
        'initiated_by_jwt_iat': initiated_by_jwt_iat,
        'orphan_archived_to': orphan_archived_to,
    }
    if migration_stats:
        record.update(migration_stats)
    line = (json.dumps(record, sort_keys=True, ensure_ascii=False) + '\n').encode(
        'utf-8'
    )
    path = _merge_audit_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(
            str(path),
            os.O_WRONLY | os.O_CREAT | os.O_APPEND,
            _MERGE_AUDIT_FILE_MODE,
        )
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                written = 0
                while written < len(line):
                    written += os.write(fd, line[written:])
                os.fsync(fd)
            finally:
                fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)
    except OSError as exc:  # pragma: no cover - audit write must never fail a merge
        logger.error('merge: failed to append merge_audit.jsonl row: %s', exc)


# ─── Migrate strategy (T-LE-S23 / PRD §4.1) ──────────────────────────────
#
# Each §4.1 migration item is its own helper so T-LE-S24 can exercise them
# individually. Every helper reads FROM the orphan dir and writes INTO the
# canonical dir, NEVER overwriting canonical data (collisions are suffixed),
# and returns a small stats dict the merge audit log (§4.3, written by
# T-LE-S26) will consume. ``provider_tokens.json`` is intentionally NOT one of
# these helpers — the orphan provider's token block is carried over by
# ``_finalise_merge_links`` (§4.1 "tokens for the orphan's provider get written
# under canonical's namespace; other providers' tokens are NOT overwritten").


def _migrate_into_current(orphan_dir: Path, canonical_dir: Path) -> dict[str, Any]:
    """Run every §4.1 migration step orphan → canonical; return aggregated stats.

    Called BEFORE the orphan dir is archived (it must still live at its original
    path so the per-item copies can read it). The orphan's sandbox container is
    deliberately NOT migrated (§4.1 last row / §7 oracle guidance) — see
    docs/follow_ups.md for the archival follow-up. The aggregated stats feed the
    merge audit log (§4.3, T-LE-S26).
    """
    canonical_dir.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    stats: dict[str, Any] = {}
    stats.update(_migrate_chats(orphan_dir, canonical_dir))
    stats.update(_migrate_settings(orphan_dir, canonical_dir))
    stats.update(_migrate_llm_profiles(orphan_dir, canonical_dir))
    stats.update(_migrate_rules(orphan_dir, canonical_dir))
    stats.update(_migrate_mcp_opt_ins(orphan_dir, canonical_dir))
    stats.update(_migrate_notifications(orphan_dir, canonical_dir))
    stats.update(_migrate_audit_trees(orphan_dir, canonical_dir))
    return stats


def _migrate_chats(orphan_dir: Path, canonical_dir: Path) -> dict[str, Any]:
    """Copy each orphan conversation dir into the canonical's ``chats/`` (§4.1).

    Never overwrites a canonical chat — a name collision lands the orphan
    conversation at ``<conv-id>.from-merged-orphan``. Returns
    ``{chats_migrated, chats_collided}``.
    """
    src_root = orphan_dir / _CHATS_DIRNAME
    if not src_root.is_dir():
        return {'chats_migrated': 0, 'chats_collided': 0}
    dst_root = canonical_dir / _CHATS_DIRNAME
    migrated = 0
    collided = 0
    for entry in sorted(src_root.iterdir(), key=lambda p: p.name):
        _, hit = _copy_entry_no_clobber(entry, dst_root, _CHAT_COLLISION_SUFFIX)
        migrated += 1
        collided += int(hit)
    return {'chats_migrated': migrated, 'chats_collided': collided}


def _migrate_settings(orphan_dir: Path, canonical_dir: Path) -> dict[str, Any]:
    """Diff-merge the orphan's ``settings.json`` into the canonical's (§4.1).

    For any top-level key NOT already present in the canonical settings, copy the
    orphan's value; for keys present in BOTH, the canonical value wins (the user
    chose "merge into current"). A missing/empty/corrupt orphan file is a no-op;
    a missing canonical file is created from the orphan's keys. Returns
    ``{settings_keys_merged, settings_keys_kept_canonical}`` (§4.3 audit fields).
    """
    orphan_raw = _read_json_value(orphan_dir / _SETTINGS_FILENAME)
    orphan_settings = orphan_raw if isinstance(orphan_raw, dict) else {}
    if not orphan_settings:
        return {'settings_keys_merged': [], 'settings_keys_kept_canonical': []}
    canonical_path = canonical_dir / _SETTINGS_FILENAME
    canonical_raw = _read_json_value(canonical_path)
    canonical_settings = canonical_raw if isinstance(canonical_raw, dict) else {}
    merged_keys: list[str] = []
    kept_keys: list[str] = []
    for key, value in orphan_settings.items():
        if key in canonical_settings:
            kept_keys.append(key)
        else:
            canonical_settings[key] = value
            merged_keys.append(key)
    if merged_keys:
        _write_json_value(canonical_path, canonical_settings)
    return {
        'settings_keys_merged': sorted(merged_keys),
        'settings_keys_kept_canonical': sorted(kept_keys),
    }


def _migrate_llm_profiles(
    orphan_dir: Path, canonical_dir: Path
) -> dict[str, Any]:
    """Copy orphan llm-profiles into the canonical, suffixing on collision (§4.1).

    Any orphan profile whose name does not collide is copied as-is; a collision
    lands at ``<name>.from-orphan`` so the user can reconcile in the Flutter UI.
    Returns ``{profiles_migrated, profiles_collided}``.
    """
    return _migrate_collision_tree(
        orphan_dir / _LLM_PROFILES_DIRNAME,
        canonical_dir / _LLM_PROFILES_DIRNAME,
        'profiles',
    )


def _migrate_rules(orphan_dir: Path, canonical_dir: Path) -> dict[str, Any]:
    """Copy ALL orphan rules (microagents) into the canonical (§4.1).

    None are overwritten — both sets coexist; a name collision lands the orphan
    rule at ``<name>.from-orphan``. Returns ``{rules_migrated, rules_collided}``.
    """
    return _migrate_collision_tree(
        orphan_dir / _RULES_DIRNAME,
        canonical_dir / _RULES_DIRNAME,
        'rules',
    )


def _migrate_mcp_opt_ins(
    orphan_dir: Path, canonical_dir: Path
) -> dict[str, Any]:
    """Set-union the orphan's ``mcp_opt_ins.json`` into the canonical's (§4.1).

    Per the per-user MCP isolation work, opt-ins are additive — a union, never an
    overwrite. Returns ``{mcp_opt_ins_added}`` (count of opt-ins newly added).
    """
    added = _union_json_file(
        orphan_dir / _MCP_OPT_INS_FILENAME,
        canonical_dir / _MCP_OPT_INS_FILENAME,
    )
    return {'mcp_opt_ins_added': added}


def _migrate_notifications(
    orphan_dir: Path, canonical_dir: Path
) -> dict[str, Any]:
    """Set-union the orphan's ``notifications/`` (FCM tokens) into the canonical (§4.1).

    Push tokens are additive across a user's devices (NAV_OVERHAUL §10 — "push
    tokens shouldn't conflict"), so this is a union, never an overwrite. A
    per-device entry the canonical lacks is copied verbatim; a JSON token
    list/map the canonical ALSO has is unioned in place; any other same-named
    entry is left as-is (set semantics — duplicates collapse). Returns
    ``{notifications_added}`` (count of entries newly added).
    """
    src_root = orphan_dir / _NOTIFICATIONS_DIRNAME
    if not src_root.is_dir():
        return {'notifications_added': 0}
    dst_root = canonical_dir / _NOTIFICATIONS_DIRNAME
    dst_root.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    added = 0
    for entry in sorted(src_root.iterdir(), key=lambda p: p.name):
        target = dst_root / entry.name
        if not target.exists():
            if entry.is_dir():
                shutil.copytree(entry, target)
            else:
                shutil.copy2(entry, target)
            added += 1
        elif entry.is_file() and target.is_file():
            added += _union_json_file(entry, target)
    return {'notifications_added': added}


def _migrate_audit_trees(
    orphan_dir: Path, canonical_dir: Path
) -> dict[str, Any]:
    """Copy the orphan's audit-style trees into the canonical (§4.1).

    ``oauth_logs/`` + ``secret_metadata/`` (and any other audit tree named in
    :data:`_AUDIT_DIRNAMES`) are append-only by nature, so entries are copied and
    suffixed ``.from-orphan`` on a name collision — never overwritten. Returns
    ``{audit_entries_migrated, audit_entries_collided}`` (collisions namespaced
    ``<tree>/<name>`` so the audit log can locate them).
    """
    migrated = 0
    collided: list[str] = []
    for name in _AUDIT_DIRNAMES:
        tree = _migrate_collision_tree(
            orphan_dir / name, canonical_dir / name, name
        )
        migrated += tree[f'{name}_migrated']
        collided.extend(f'{name}/{c}' for c in tree[f'{name}_collided'])
    return {
        'audit_entries_migrated': migrated,
        'audit_entries_collided': collided,
    }


# ─── Migrate-path low-level helpers ──────────────────────────────────────


def _migrate_collision_tree(
    src_root: Path, dst_root: Path, label: str
) -> dict[str, Any]:
    """Copy every entry of ``src_root`` into ``dst_root``, suffixing on collision.

    Shared by the llm-profiles + rules + audit-tree migrations (§4.1 — copy all,
    never overwrite, ``.from-orphan`` on a name clash). Returns
    ``{<label>_migrated, <label>_collided}`` where ``<label>_collided`` is the
    list of source names that hit a clash (so the §4.3 audit log can name them).
    """
    if not src_root.is_dir():
        return {f'{label}_migrated': 0, f'{label}_collided': []}
    migrated = 0
    collided: list[str] = []
    for entry in sorted(src_root.iterdir(), key=lambda p: p.name):
        _, hit = _copy_entry_no_clobber(
            entry, dst_root, _ORPHAN_COLLISION_SUFFIX
        )
        migrated += 1
        if hit:
            collided.append(entry.name)
    return {f'{label}_migrated': migrated, f'{label}_collided': collided}


def _copy_entry_no_clobber(
    src: Path, dst_dir: Path, collision_suffix: str
) -> tuple[str, bool]:
    """Copy ``src`` (file or dir) into ``dst_dir`` without overwriting (§4.1).

    On a name collision, append ``collision_suffix`` (plus a numeric tie-breaker
    if the suffixed name also exists) so a canonical entry is NEVER clobbered.
    Returns ``(destination_name, collided)``.
    """
    dst_dir.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    target = dst_dir / src.name
    collided = False
    if target.exists():
        collided = True
        target = dst_dir / f'{src.name}{collision_suffix}'
        counter = 1
        while target.exists():
            target = dst_dir / f'{src.name}{collision_suffix}.{counter}'
            counter += 1
    if src.is_dir():
        shutil.copytree(src, target)
    else:
        shutil.copy2(src, target)
    return target.name, collided


def _union_json_file(src: Path, dst: Path) -> int:
    """Set-union the JSON value at ``src`` into ``dst``; return entries added.

    Used for ``mcp_opt_ins.json`` and ``notifications/`` token files (§4.1 — both
    set-unions). When ``dst`` is missing, the whole ``src`` value is written (each
    element counts as added). When both exist: lists are set-unioned (``dst``
    order preserved, ``src``-only items appended), dicts are key-unioned (``dst``
    wins on a key conflict). A missing/corrupt ``src`` or a mismatched/non-JSON
    shape leaves ``dst`` untouched and returns 0.
    """
    src_data = _read_json_value(src)
    if src_data is None:
        return 0
    if not dst.exists():
        _write_json_value(dst, src_data)
        if isinstance(src_data, (list, dict)):
            return len(src_data)
        return 1
    dst_data = _read_json_value(dst)
    if isinstance(src_data, list) and isinstance(dst_data, list):
        seen = {json.dumps(item, sort_keys=True) for item in dst_data}
        added = 0
        for item in src_data:
            key = json.dumps(item, sort_keys=True)
            if key not in seen:
                seen.add(key)
                dst_data.append(item)
                added += 1
        if added:
            _write_json_value(dst, dst_data)
        return added
    if isinstance(src_data, dict) and isinstance(dst_data, dict):
        added = 0
        for key, value in src_data.items():
            if key not in dst_data:
                dst_data[key] = value
                added += 1
        if added:
            _write_json_value(dst, dst_data)
        return added
    return 0


def _read_json_value(path: Path) -> Any:
    """Return the parsed JSON value at ``path``, or ``None`` if missing/corrupt.

    Migration reads are best-effort: a malformed source file must not abort the
    whole merge (the orphan dir is preserved verbatim at ``.merged-<ts>/`` for
    manual recovery — §4.2), so an unreadable file degrades to "nothing to
    migrate from this source".
    """
    if not path.exists():
        return None
    try:
        return json.loads(path.read_text(encoding='utf-8'))
    except (ValueError, OSError):
        return None


def _write_json_value(path: Path, data: Any) -> None:
    """Write ``data`` to ``path`` as owner-only pretty JSON, creating parents."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=_USER_DIR_MODE)
    path.write_text(
        json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False),
        encoding='utf-8',
    )
    try:
        path.chmod(_USER_FILE_MODE)
    except OSError:  # pragma: no cover - chmod failures are non-fatal here
        pass
