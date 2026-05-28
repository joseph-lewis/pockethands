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
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

from fastapi import APIRouter, HTTPException, Request, Response, status
from fastapi.responses import JSONResponse

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

from . import gitlab_refresher, identity_aliases, provider_token_store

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
#: ``abandon_orphan`` ships in T-LE-S21 (this file); ``migrate_into_current`` is
#: the high-risk path isolated to T-LE-S23 (§7 oracle guidance — "abandon first,
#: migrate second"), so it currently 501s here.
_STRATEGY_ABANDON = 'abandon_orphan'
_STRATEGY_MIGRATE = 'migrate_into_current'
_VALID_STRATEGIES = frozenset({_STRATEGY_ABANDON, _STRATEGY_MIGRATE})

#: Owner-only perms mirrored from the sibling stores (provider_token_store
#: 0o700/0o600) for any dir/file this module touches on the merge path.
_USER_DIR_MODE = 0o700
_PENDING_MERGES_FILE_MODE = 0o600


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

    This iter (T-LE-S21) implements ``strategy=abandon_orphan`` only (§4.1):

    1. Confirm the caller has an outstanding conflict for ``orphan_provider_id``
       (read ``pending_merges.json``). 404 ``no_pending_conflict`` if not.
    2. If the orphan dir is already gone, a concurrent merge won the race —
       409 ``merge_in_progress`` (PRD §1.2 "409 if another merge is in flight").
    3. If the orphan is already aliased to a DIFFERENT canonical, 409
       ``already_linked_elsewhere`` (defends the §9 account-takeover path).
    4. If the orphan has been active within the last 5 minutes, 409
       ``orphan_recently_active`` (PRD §1.3 — stops "stealing" a live account).
    5. Abandon: snapshot the orphan's provider tokens, rename the orphan dir to
       ``<orphan>.orphan-<ts>/`` (preserved, never deleted — §4.2), write the
       alias row ``orphan → canonical``, copy the orphan provider's tokens onto
       the canonical user, clear the pending row. 200 with
       ``{canonical_user_id, orphan_archived_to}``.

    ``strategy=migrate_into_current`` is the high-risk path; it is isolated to
    T-LE-S23 (§7 oracle guidance) and returns 501 here.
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

    if strategy == _STRATEGY_MIGRATE:
        # High-risk path; isolated to T-LE-S23 (§7 oracle guidance).
        return JSONResponse(
            status_code=status.HTTP_501_NOT_IMPLEMENTED,
            content={
                'reason': 'migrate_not_implemented',
                'hint': 'strategy=migrate_into_current ships in T-LE-S23',
            },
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

    # Step 5 — abandon. Snapshot the orphan's provider tokens BEFORE the rename
    # moves the file out from under us (§2.3 MERGE PATH step 4a / §4.1).
    orphan_provider = orphan_provider_id.split(':', 1)[0]
    try:
        orphan_tokens = provider_token_store.read(orphan_provider_id)
    except (
        provider_token_store.InvalidUserId,
        provider_token_store.ProviderTokenStoreCorrupted,
    ):
        # No usable tokens to carry over — the alias row is the identity-critical
        # artifact; tokens are best-effort (the orphan provider becomes linked
        # but unauthenticated until the user re-OAuths).
        orphan_tokens = {}
    orphan_block = orphan_tokens.get(orphan_provider)

    archived = orphan_dir.with_name(f'{orphan_provider_id}.orphan-{int(time.time())}')
    if archived.exists():  # pragma: no cover - same-second collision is rare
        archived = orphan_dir.with_name(
            f'{orphan_provider_id}.orphan-{time.time_ns()}'
        )
    orphan_dir.rename(archived)

    # Write the alias row BEFORE the tokens (PRD §2.3 step 4a order): the
    # identity-critical artifact lands first, so any racing "Sign in with
    # <orphan provider>" resolves to the canonical, never a fresh orphan dir.
    identity_aliases.link(orphan_provider_id, canonical_user_id)

    if isinstance(orphan_block, dict):
        provider_token_store.set_provider_token(
            canonical_user_id, orphan_provider, orphan_block
        )

    _clear_pending_entry(canonical_user_id, orphan_provider_id)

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
