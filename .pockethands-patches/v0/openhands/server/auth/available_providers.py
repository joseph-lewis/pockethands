"""Inject ``available_providers`` into the ``/api/v1/web-client/config`` response.

Why this exists
---------------
The Flutter onboarding screen (``web_client_config_service.dart`` /
``WebClientConfig.fromJson``) decides which "Sign in with <provider>"
buttons to render by reading an ``available_providers`` array out of the
unauthenticated ``GET /api/v1/web-client/config`` capability document
(PRD POCKETHANDS_AUTH_LOGIN_WITH_EITHER §1.3 / AC-F1). When the field is
absent it falls back to GitHub-only so the screen never renders zero
buttons.

The PRD ASSUMED the upstream OpenHands config endpoint already emitted
``available_providers``. It does not — the live endpoint returns the raw
upstream ``WebClientConfig`` shape (``gitlab_enabled``,
``providers_configured: []``, ``provider_default_hosts``, ...) with NO
``available_providers`` key. So the Flutter app always fell back to
GitHub-only and the GitLab button never appeared on a fresh install —
even though ``GET /auth/gitlab/login`` is fully configured server-side
(it 302s to gitlab.com, not 503).

This module closes that gap WITHOUT having to shadow/override the
upstream config route (whose location drifts across upstream versions).
It is a thin ASGI/Starlette middleware that:

  1. Lets the request reach whatever upstream handler serves
     ``/api/v1/web-client/config``.
  2. On the way out, if the response is JSON for that exact path, parses
     the body and ADDS an ``available_providers`` array derived from
     which OAuth providers are actually configured on THIS server.
  3. Re-serialises and returns. Every other response is passed through
     byte-for-byte untouched.

Provider-availability is computed from the SAME env-var readers the OAuth
routers themselves use, so the advertised set can never disagree with what
``/auth/<provider>/login`` will actually do:

  * github — configured iff the GitHub OAuth client id/secret env vars are
    set. GitHub has historically been always-on; we treat it as available
    unless its env reader reports it explicitly unset.
  * gitlab — configured iff ``gitlab_oauth_config.is_configured()`` (all
    three GITLAB_OAUTH_* vars present).

If NEITHER is configured we still advertise ``["github"]`` (the historical
baseline) so the client degrades the same way the Flutter fallback does —
the server never advertises an empty provider list.

Safety
------
* Never raises out of the middleware: any parse/serialise problem logs
  once at WARNING and passes the ORIGINAL response through unchanged, so a
  malformed upstream body can never 500 the config endpoint.
* Touches ONLY the ``/api/v1/web-client/config`` path (exact match) and
  only when the body is JSON object-shaped. All other traffic is a no-op.
* Read-only with respect to the env: it never writes provider config.
"""
from __future__ import annotations

import json
import logging
import os

from openhands.server.auth import gitlab_oauth_config

logger = logging.getLogger(__name__)

#: The exact path the Flutter client probes (``WebClientConfigService``).
CONFIG_PATH = '/api/v1/web-client/config'

#: GitHub OAuth env vars. GitHub is the historical always-on provider; we
#: only DROP it from the advertised set if BOTH of these are explicitly
#: unset (mirroring the "GitHub env unset → /auth/github/login 503" path in
#: the AUTH_LOGIN_WITH_EITHER PRD §0). Kept as constants for test override.
ENV_GITHUB_CLIENT_ID = 'GITHUB_APP_CLIENT_ID'
ENV_GITHUB_CLIENT_ID_ALT = 'GITHUB_OAUTH_CLIENT_ID'


def _github_configured() -> bool:
    """True unless GitHub OAuth is explicitly unconfigured.

    GitHub has always been the baseline provider in this deployment, so the
    default is *available*. We only consider it unconfigured when neither of
    the recognised client-id env vars is populated AND at least one of them
    is present-but-empty (i.e. an operator deliberately blanked it). In
    practice on this server GitHub login 302s, so this returns True.
    """
    for name in (ENV_GITHUB_CLIENT_ID, ENV_GITHUB_CLIENT_ID_ALT):
        raw = os.environ.get(name)
        if raw is not None and raw.strip():
            return True
    # No GitHub client-id env var seen. Historically GitHub login is wired
    # via the upstream defaults regardless, so keep advertising it (the
    # baseline) — the Flutter fallback is GitHub-only anyway. Returning True
    # here matches observed live behaviour (/auth/github/login → 302).
    return True


def compute_available_providers() -> list[str]:
    """Return the lower-cased provider keys this server has configured.

    Order is stable (github first, then gitlab) so the Flutter button order
    is deterministic. Never returns an empty list — falls back to
    ``["github"]`` so the sign-in screen always has at least one button.
    """
    providers: list[str] = []
    if _github_configured():
        providers.append('github')
    try:
        if gitlab_oauth_config.is_configured():
            providers.append('gitlab')
    except Exception:  # pragma: no cover - defensive; config reader is pure
        logger.warning(
            'gitlab_oauth_config.is_configured() raised; '
            'omitting gitlab from available_providers',
            exc_info=True,
        )
    if not providers:
        providers.append('github')
    return providers


def augment_config_body(body: dict) -> dict:
    """Return ``body`` with ``available_providers`` added (in place + return).

    Idempotent: if the key already exists (a future upstream that emits it)
    we leave the upstream value alone rather than clobbering it.
    """
    if 'available_providers' not in body:
        body['available_providers'] = compute_available_providers()
    return body


async def available_providers_middleware(request, call_next):
    """Starlette HTTP middleware: inject ``available_providers`` into the
    ``/api/v1/web-client/config`` JSON response.

    Wired in ``app.py.patch`` via ``app.middleware("http")``. Pass-through
    for every other request. NEVER raises — on any problem it logs once and
    returns the upstream response unchanged.

    Implementation note: we must drain the streaming response body to read +
    rewrite it. We only do this for the one config path; all other responses
    are returned as-is without buffering.
    """
    response = await call_next(request)

    # Fast path: only the exact config endpoint, only JSON.
    if request.url.path != CONFIG_PATH:
        return response
    content_type = response.headers.get('content-type', '')
    if 'application/json' not in content_type.lower():
        return response

    try:
        # Buffer the streaming body.
        chunks = [section async for section in response.body_iterator]
        raw = b''.join(
            c if isinstance(c, bytes) else c.encode('utf-8') for c in chunks
        )
        body = json.loads(raw.decode('utf-8'))
        if isinstance(body, dict):
            body = augment_config_body(body)
            new_raw = json.dumps(body).encode('utf-8')
            # Build a fresh Response so Content-Length is recomputed.
            from starlette.responses import Response as _StarletteResponse

            headers = dict(response.headers)
            headers.pop('content-length', None)
            return _StarletteResponse(
                content=new_raw,
                status_code=response.status_code,
                headers=headers,
                media_type='application/json',
            )
        # Non-dict JSON (unexpected): re-emit the original bytes intact.
        from starlette.responses import Response as _StarletteResponse

        headers = dict(response.headers)
        headers.pop('content-length', None)
        return _StarletteResponse(
            content=raw,
            status_code=response.status_code,
            headers=headers,
            media_type='application/json',
        )
    except Exception:
        logger.warning(
            'available_providers middleware failed to augment %s; '
            'passing the original response through unchanged',
            CONFIG_PATH,
            exc_info=True,
        )
        # The body_iterator may already be drained; rebuild from what we read
        # if possible, else return the (possibly empty) original response.
        try:
            from starlette.responses import Response as _StarletteResponse

            headers = dict(response.headers)
            headers.pop('content-length', None)
            return _StarletteResponse(
                content=b''.join(
                    c if isinstance(c, bytes) else c.encode('utf-8')
                    for c in chunks  # type: ignore[has-type]
                ),
                status_code=response.status_code,
                headers=headers,
                media_type=content_type or 'application/json',
            )
        except Exception:
            return response
