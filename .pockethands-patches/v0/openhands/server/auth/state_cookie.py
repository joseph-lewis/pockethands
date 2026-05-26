"""HMAC-signed state cookie for the GitLab OAuth link flow.

T-GL-S4 / PRD §2.4. The OAuth dance redirects out to gitlab.com and back,
so HTTP request headers (including ``Authorization: Bearer``) cannot be
preserved across the redirect. The state cookie carries the bits that
``/auth/gitlab/link/callback`` would otherwise have to trust from the
client:

* The authenticated ``user_id`` — so a callback firing under user B's
  session cannot land tokens onto user A's ``provider_tokens.json`` and
  vice versa (PRD §2.4 part 2 + §2.3 isolation invariant).
* A random nonce — so the cookie is unguessable even if both ``user_id``
  and ``exp`` are known.
* An expiry — bounds replay attacks. PRD §2.4 part 3 mandates 10 minutes
  (``DEFAULT_TTL_SECONDS``).
* An HMAC-SHA256 over the wire payload using ``OPENHANDS_JWT_SECRET``
  (re-uses the existing JWT-signing secret per PRD §2.4 — no new secret
  introduced, so the deploy surface stays single-secret).

Wire format (JWT-style, URL-safe so it survives both ``Set-Cookie`` and
query-string round-trips with no further encoding):

    state.v1.<base64url(payload-json)>.<base64url(hmac)>

The literal ``state.v1.`` prefix is included in the HMAC input, so a
future v2 format cannot round-trip as v1 (no "alg: none"-style
version-downgrade hole). Bumping ``PREFIX`` invalidates all in-flight
cookies; v2 must be added alongside, not in place of, the v1 verifier.

This module is pure (no I/O beyond ``os.environ`` reads and ``time.time``);
it is safe to import at server boot regardless of OAuth configuration.
``OPENHANDS_JWT_SECRET`` is consulted lazily on every ``mint`` / ``verify``
call so a deploy can rotate the secret without a process restart.
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import secrets
import time

#: Env var holding the HMAC secret. Same secret the GitHub OAuth callback
#: signs JWTs with — by design, per PRD §2.4. Re-using the secret keeps
#: the deploy surface small (one secret to rotate, one to redact).
ENV_SECRET = 'OPENHANDS_JWT_SECRET'

#: Wire-format version prefix. The literal string is part of the HMAC
#: input, so a v2 cookie cannot replay as v1.
PREFIX = 'state.v1.'

#: Historical cookie lifetime literal (PRD §2.4 part 3 — 10 minutes).
#: Retained as a named constant for callers that want the legacy value
#: explicitly and as a documented floor reference. As of OAuth-hardening
#: Fix A (PRD §1.1) the *effective* default when ``mint(user_id)`` is
#: called with no ``ttl_seconds`` is no longer this constant — it
#: delegates to ``oauth_config.state_ttl_seconds()`` (default 1800),
#: read lazily so the env var can change at restart. This constant stays
#: 600 so secret-rotation / replay-window contracts that pin it remain
#: backward compatible.
DEFAULT_TTL_SECONDS = 600


class StateCookieInvalid(Exception):
    """The presented state cookie failed verification.

    Raised by :func:`verify` for malformed, tampered, or expired cookies.
    The router (T-GL-S6) converts this into HTTP 400 with a redirect back
    through ``link/start`` rather than surfacing the parse-level reason.
    """


class StateCookieMisconfigured(RuntimeError):
    """``OPENHANDS_JWT_SECRET`` is unset or empty.

    A server-side configuration problem, not a user-input issue. Raised
    by both :func:`mint` and :func:`verify` so a misconfigured deploy
    fails loudly (HTTP 500 from the router) rather than silently
    rejecting every cookie as :class:`StateCookieInvalid` — which would
    mask the real problem during operator triage.
    """


def _secret() -> bytes:
    raw = os.environ.get(ENV_SECRET, '')
    if not raw:
        raise StateCookieMisconfigured(
            f'{ENV_SECRET} is unset; cannot mint/verify state cookies'
        )
    return raw.encode('utf-8')


def _b64encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def _b64decode(text: str) -> bytes:
    pad = '=' * (-len(text) % 4)
    return base64.urlsafe_b64decode(text + pad)


def _hmac(payload_b64: str, secret: bytes) -> str:
    """HMAC ``PREFIX + payload_b64`` with ``secret``; base64url-encoded."""
    mac = hmac.new(
        secret,
        (PREFIX + payload_b64).encode('ascii'),
        hashlib.sha256,
    ).digest()
    return _b64encode(mac)


def mint(user_id: str, ttl_seconds: int | None = None) -> str:
    """Mint a signed state cookie binding ``user_id`` for ``ttl_seconds``.

    Returns a single ASCII string safe for ``Set-Cookie`` value and
    query-string transport (per PRD §2.4 part 4: carried as BOTH and
    compared exactly at the callback).

    When ``ttl_seconds`` is ``None`` (the default) the lifetime delegates
    lazily to ``oauth_config.state_ttl_seconds()`` — OAuth-hardening Fix A
    (PRD §1.1), default 1800s, env-overridable at restart. An explicit
    ``ttl_seconds`` (any positive int) bypasses the env entirely, so
    callers that want a fixed window (and the existing tests) are
    unaffected.

    Raises :class:`StateCookieMisconfigured` if ``OPENHANDS_JWT_SECRET``
    is unset and :class:`ValueError` for caller-side programming errors
    (empty ``user_id``, non-positive TTL).
    """
    if not isinstance(user_id, str) or not user_id:
        raise ValueError('user_id must be a non-empty string')
    if ttl_seconds is None:
        # Lazy import: keeps this module's import graph minimal and avoids
        # any import-ordering coupling. oauth_config is pure os.environ +
        # logging, mirroring this module's own purity contract.
        from openhands.server.auth import oauth_config

        ttl_seconds = oauth_config.state_ttl_seconds()
    if ttl_seconds <= 0:
        raise ValueError('ttl_seconds must be positive')
    secret = _secret()
    payload = {
        'user_id': user_id,
        'nonce': secrets.token_urlsafe(16),
        'exp': int(time.time()) + int(ttl_seconds),
    }
    payload_b64 = _b64encode(
        json.dumps(payload, sort_keys=True, separators=(',', ':')).encode(
            'utf-8'
        )
    )
    mac_b64 = _hmac(payload_b64, secret)
    return f'{PREFIX}{payload_b64}.{mac_b64}'


def verify(token: str) -> str:
    """Verify ``token`` and return the bound ``user_id``.

    Raises :class:`StateCookieInvalid` for any of: wrong prefix, wrong
    segment shape, empty segment, HMAC mismatch (tampered payload OR
    wrong secret), undecodable payload, missing ``exp``, or expired
    ``exp``. Raises :class:`StateCookieMisconfigured` if the server
    secret is unset, so callers can distinguish "your cookie is bad"
    from "the server is broken" when reporting errors to the operator.
    """
    if not isinstance(token, str) or not token.startswith(PREFIX):
        raise StateCookieInvalid('state cookie has wrong prefix')
    body = token[len(PREFIX):]
    parts = body.split('.')
    if len(parts) != 2:
        raise StateCookieInvalid(
            'state cookie shape is not <payload>.<hmac>'
        )
    payload_b64, mac_b64 = parts
    if not payload_b64 or not mac_b64:
        raise StateCookieInvalid('state cookie has empty segment')
    secret = _secret()
    expected_mac = _hmac(payload_b64, secret)
    if not hmac.compare_digest(expected_mac, mac_b64):
        raise StateCookieInvalid('state cookie HMAC mismatch')
    try:
        payload_bytes = _b64decode(payload_b64)
        payload = json.loads(payload_bytes)
    except (ValueError, json.JSONDecodeError) as exc:
        raise StateCookieInvalid(
            f'state cookie payload not decodable: {exc}'
        ) from exc
    if not isinstance(payload, dict):
        raise StateCookieInvalid(
            'state cookie payload must be a JSON object'
        )
    exp = payload.get('exp')
    if not isinstance(exp, int) or isinstance(exp, bool):
        raise StateCookieInvalid(
            'state cookie payload missing integer exp'
        )
    if exp < int(time.time()):
        raise StateCookieInvalid('state cookie has expired')
    user_id = payload.get('user_id')
    if not isinstance(user_id, str) or not user_id:
        raise StateCookieInvalid('state cookie payload missing user_id')
    return user_id
