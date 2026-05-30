"""GitLab access-token background refresher (Fix C part 3 / T-OH-S8).

PRD POCKETHANDS_OAUTH_HARDENING §1.4 + §3 T-OH-S8. GitLab.com OAuth access
tokens are short-lived (2 h by default) but ship with a ``refresh_token`` that
the linking callback (:mod:`gitlab_oauth`) already persists into the per-user
``provider_tokens.json[gitlab]`` block. This module performs a **lazy**
refresh: when the user opens the Linked-Providers screen
(:func:`linked_providers.list_linked_providers`), we refresh the stored GitLab
access token if it is within :data:`REFRESH_WINDOW_SECONDS` (7 days) of expiry.

Single public entry point::

    refreshed = await maybe_refresh(user_id)

Contract (PRD §1.4):

* Reads ``provider_tokens.json[user_id].gitlab``. If there is no gitlab block,
  no ``refresh_token``, or no ``expires_at`` on file → **no-op**, returns
  ``False`` (nothing to refresh / can't decide).
* If the access token is still fresh (``expires_at - now >= 7 days``) → no-op,
  returns ``False``.
* Otherwise POST ``grant_type=refresh_token`` to GitLab's ``/oauth/token``. On
  success, atomically merge the new ``token`` / ``refresh_token`` /
  ``expires_at`` into the gitlab block **via**
  :func:`provider_token_store.set_provider_token` (which holds ``LOCK_EX`` and
  honours the never-clobber-other-keys invariant — the ``github`` block is
  untouched). Returns ``True``.
* On ANY failure (network error, non-200, malformed body, persistence error)
  the stored token is **left exactly as it was** and the function returns
  ``False`` — the downstream GitLab API call then surfaces its own 401, which
  is the pre-existing behaviour the Flutter app already handles (PRD §1.4,
  "leave the access token in place and let the upstream call surface a 401").

Design notes:

* ``expires_at`` is the gitlab block's optional epoch-seconds field. The
  linking callback as shipped does not yet persist it; until it does,
  :func:`maybe_refresh` is a safe no-op for those blocks (it cannot determine
  near-expiry without an expiry timestamp). Once a refresh succeeds here we DO
  write ``expires_at`` (computed from GitLab's ``expires_in``), so subsequent
  refreshes become self-sustaining. This keeps T-OH-S8 narrowly scoped — it
  does not modify the callback's write path.
* The HTTP client is built by the module-level :func:`_http_client` so tests
  can monkeypatch it to inject an ``httpx.MockTransport`` (mirrors
  :mod:`gitlab_oauth`).
* Never logs the access token, refresh token, or client secret (PRD §5
  logging policy, mirrored from :mod:`gitlab_oauth`).
"""
from __future__ import annotations

import logging
import time
from typing import Any

import httpx

from . import gitlab_oauth_config as cfg
from . import provider_token_store

logger = logging.getLogger(__name__)

#: Provider key for the GitLab entry inside ``provider_tokens.json`` (matches
#: ``linked_providers.GITLAB_PROVIDER_KEY`` / upstream ``ProviderType.GITLAB``).
GITLAB_PROVIDER_KEY = 'gitlab'

#: Refresh when the stored access token is within this many seconds of expiry.
#: PRD §1.4 fixes the window at 7 days; mirrors the Flutter-side §1.3 window.
REFRESH_WINDOW_SECONDS = 7 * 24 * 60 * 60  # 604_800

#: Per-request timeout for the outbound refresh POST (mirror gitlab_oauth.py).
GITLAB_HTTP_TIMEOUT_SECONDS = 10.0


def _http_client() -> httpx.AsyncClient:
    """Build the outbound HTTP client for the refresh POST.

    A module-level factory so tests can monkeypatch it (via
    ``monkeypatch.setattr(gitlab_refresher, '_http_client', lambda: mock())``)
    to inject an ``httpx.MockTransport``-backed client without patching the
    global ``httpx.AsyncClient`` class — identical idiom to
    :func:`gitlab_oauth._http_client`.
    """
    return httpx.AsyncClient(timeout=GITLAB_HTTP_TIMEOUT_SECONDS)


def _read_gitlab_block(user_id: str) -> dict[str, Any] | None:
    """Return the user's gitlab provider block, or ``None`` if absent/invalid.

    Swallows the store's structural errors into ``None`` so a missing file,
    malformed user_id, or corrupt JSON degrades to "nothing to refresh" rather
    than propagating — the caller (linked-providers GET) must always 200.
    """
    try:
        tokens = provider_token_store.read(user_id)
    except provider_token_store.InvalidUserId:
        logger.error('gitlab refresh: refusing malformed user_id')
        return None
    except provider_token_store.ProviderTokenStoreCorrupted as exc:
        logger.warning('gitlab refresh: provider token store corrupted: %s', exc)
        return None
    block = tokens.get(GITLAB_PROVIDER_KEY)
    return block if isinstance(block, dict) else None


async def maybe_refresh(user_id: str, force: bool = False) -> bool:
    """Refresh the user's GitLab access token iff it is near expiry.

    When ``force=True`` the near-expiry gate is bypassed: the refresh is
    attempted as long as a ``refresh_token`` is on file, even if there is no
    ``expires_at`` timestamp (or the token still looks fresh). This is what the
    provider-token bridge (``GitHubOAuthUserAuth.get_provider_tokens``) uses to
    self-heal tokens persisted by the LINK flow before ``expires_at`` was
    tracked — those have a valid ``refresh_token`` but a long-expired access
    token and no expiry on file, so the normal near-expiry path can't decide to
    refresh them and the git endpoints get a stale token that 401s. A forced
    refresh exchanges the refresh_token and writes back BOTH a fresh access
    token AND a real ``expires_at``, so subsequent calls fall back to the
    cheap near-expiry path (force is only needed once per stale token).

    Returns ``True`` only when a refresh round-trip succeeded AND the new token
    was persisted; every precondition-miss and every failure path returns
    ``False`` while leaving ``provider_tokens.json`` byte-for-byte unchanged.
    See the module docstring for the full contract (PRD §1.4).
    """
    block = _read_gitlab_block(user_id)
    if block is None:
        return False

    refresh_token = block.get('refresh_token')
    if not isinstance(refresh_token, str) or not refresh_token:
        logger.debug('gitlab refresh: no refresh_token on file for %s', user_id)
        return False

    now = time.time()
    expires_at = block.get('expires_at')
    has_expiry = isinstance(expires_at, (int, float)) and not isinstance(
        expires_at, bool
    )
    if not force:
        if not has_expiry:
            # No expiry timestamp → can't decide near-expiry → leave untouched.
            logger.debug(
                'gitlab refresh: no expires_at on file for %s', user_id
            )
            return False
        if expires_at - now >= REFRESH_WINDOW_SECONDS:
            return False  # token still comfortably fresh.

    # ─── Near expiry: attempt the refresh_token grant ──────────────────────
    try:
        async with _http_client() as client:
            resp = await client.post(
                cfg.token_url(),
                data={
                    'client_id': cfg.client_id() or '',
                    'client_secret': cfg.client_secret() or '',
                    'refresh_token': refresh_token,
                    'grant_type': 'refresh_token',
                    'redirect_uri': cfg.redirect_uri() or '',
                },
            )
    except httpx.HTTPError as exc:
        logger.warning(
            'gitlab refresh: token endpoint network error (%s) for %s',
            type(exc).__name__,
            user_id,
        )
        return False

    if resp.status_code != 200:
        logger.warning(
            'gitlab refresh: token endpoint returned %d for %s',
            resp.status_code,
            user_id,
        )
        return False
    try:
        payload = resp.json()
    except ValueError:
        logger.warning('gitlab refresh: non-JSON token response for %s', user_id)
        return False
    if not isinstance(payload, dict):
        logger.warning('gitlab refresh: token response not an object for %s', user_id)
        return False

    new_access = payload.get('access_token')
    if not isinstance(new_access, str) or not new_access:
        logger.warning(
            'gitlab refresh: response missing access_token for %s', user_id
        )
        return False

    # ─── Merge updated fields, preserve everything else (never-clobber) ────
    updated = dict(block)
    updated['token'] = new_access
    new_refresh = payload.get('refresh_token')
    if isinstance(new_refresh, str) and new_refresh:
        updated['refresh_token'] = new_refresh
    expires_in = payload.get('expires_in')
    if isinstance(expires_in, (int, float)) and not isinstance(expires_in, bool):
        updated['expires_at'] = int(now + expires_in)

    try:
        provider_token_store.set_provider_token(
            user_id, GITLAB_PROVIDER_KEY, updated
        )
    except (
        provider_token_store.InvalidUserId,
        provider_token_store.InvalidProvider,
    ) as exc:
        logger.error(
            'gitlab refresh: refusing to persist — invalid id (%s) for %s',
            exc,
            user_id,
        )
        return False
    except OSError as exc:
        # Persistence failed: the store's write raised before/without mutating
        # the on-disk document, so the OLD token is still valid. Surface
        # nothing to the caller beyond "no refresh happened" (PRD §1.4).
        logger.warning(
            'gitlab refresh: persistence error (%s) for %s', exc, user_id
        )
        return False

    logger.info('gitlab refresh: refreshed access token for %s', user_id)
    return True
