"""Mint a Sentinel-audience JWT from a PocketHands user's identity.

POCKETHANDS_SENTINEL_MULTI_TENANT PRD §5.3 (task P1.3). This is the trust
bridge between the OH overlay and Sentinel: the overlay mints a short-claim JWT
that names the user (``sub``/``login``) and is scoped to Sentinel (``aud`` +
``token_use``); Sentinel verifies it with the MATCHING PUBLIC key
(``SENTINEL_JWT_PUBLIC_KEY``, distributed at deploy time — PRD §8/AC8) and maps
``sub`` → its own per-user provider row (PRD §3.1, sibling
``SENTINEL_CORE_MULTI_TENANT.md``).

Why RS256 (asymmetric), not HS256
---------------------------------
The token crosses a service boundary: the OH overlay SIGNS it, Sentinel (a
separate process / repo) VERIFIES it. Asymmetric signing means Sentinel only
ever holds the PUBLIC key — it can verify PocketHands-issued tokens but can
NOT forge them. A shared HMAC secret would let either side mint the other's
tokens, which is the wrong trust posture for a cross-service credential. The
PRD §5.3 code, the acceptance criterion U1 ("decodes with the matching public
key"), and the sibling PRD's ``SENTINEL_JWT_PUBLIC_KEY`` verification step all
fix the algorithm at RS256. This is deliberately DIFFERENT from the overlay's
INTERNAL OAuth state cookie (``auth/state_cookie.py``), which is HMAC-SHA256
over ``OPENHANDS_JWT_SECRET`` — symmetric is fine there because the overlay
both signs and verifies its own state cookie; nothing else touches it.

Where the signing key comes from
---------------------------------
PRD §5.3 idealises ``load_app_config().jwt_private_key_pem``. But the as-built
overlay auth signs with an HMAC SECRET (``OPENHANDS_JWT_SECRET``), so an RS256
``jwt_private_key_pem`` attribute is NOT guaranteed to exist on the live config
object. To stay deployable without papering over that drift, key resolution is
a three-tier fall-through, mirroring the overlay's own "read signing material
from env, consulted lazily at call time" convention (``auth/state_cookie.py``
reads ``OPENHANDS_JWT_SECRET`` the same way):

  1. An explicit ``private_key_pem=`` kwarg — used by the U1 unit test (which
     generates a throwaway RS256 keypair) and by any caller that already holds
     the key, so the mint path is testable without installing OpenHands.
  2. The ``SENTINEL_JWT_PRIVATE_KEY`` env var — the deploy escape hatch. The
     operator distributes the matching PUBLIC half to Sentinel as
     ``SENTINEL_JWT_PUBLIC_KEY`` (PRD §8/AC8). Read lazily so it can rotate at
     restart.
  3. PRD §5.3 fallback: ``load_app_config().jwt_private_key_pem`` — imported
     LAZILY inside the resolver so this module loads on a bare host (where
     ``openhands`` is not installed) and only touches app config inside the OH
     server process, e.g. when P2.1's ``build_user_env`` calls
     ``mint_sentinel_jwt(user.id, user.login)`` at sandbox-start.

If none of the three yields a key, :class:`SentinelJwtKeyUnavailable` is raised
so the caller (the sync service / sandbox env builder) can record the failure
on the sync-status chip rather than minting an unsigned/garbage token.

The public call signature stays ``mint_sentinel_jwt(user_id, login)`` exactly
as the tracker line / PRD §5.3 specify; ``private_key_pem`` is keyword-only and
optional, so downstream callers (P1.5 ``service.py``, P2.1 sandbox env) call it
positionally and get the env/config resolution for free.
"""

from __future__ import annotations

import os
import time
from typing import Optional

# Absolute import → resolves to the top-level PyJWT package, never this sibling
# module (Python 3 imports are absolute by default).
import jwt as pyjwt

#: ``aud`` claim — Sentinel rejects tokens not scoped to it (PRD §5.3).
SENTINEL_AUDIENCE = "sentinel"
#: ``token_use`` claim — lets the OH overlay refuse sentinel-aud JWTs on its
#: OWN routes (defense in depth, PRD §5.3 comment).
SENTINEL_TOKEN_USE = "sentinel_mcp"
#: 30-day lifetime (PRD §13 Q2). Refreshed on sandbox restart for v1 (PRD §6.3).
SENTINEL_JWT_TTL_SECONDS = 30 * 24 * 3600
#: Asymmetric so Sentinel verifies with the public half only (see module doc).
SENTINEL_JWT_ALGORITHM = "RS256"
#: Env var holding the RS256 PRIVATE key PEM used to sign Sentinel-aud JWTs.
PRIVATE_KEY_ENV = "SENTINEL_JWT_PRIVATE_KEY"


class SentinelJwtKeyUnavailable(RuntimeError):
    """No RS256 private key could be resolved to sign the Sentinel JWT.

    Raised when none of the three key sources (explicit kwarg,
    ``SENTINEL_JWT_PRIVATE_KEY`` env, app-config fallback) yields a key. The
    sync service catches this and records ``ok=False`` on the user's
    ``sentinel_sync`` status (PRD §5.5) so the failure surfaces on the chip
    instead of producing a malformed token.
    """


def _resolve_private_key(explicit: Optional[str]) -> str:
    """Resolve the RS256 signing key via the three-tier fall-through.

    See the module docstring for the ordering rationale. The ``openhands``
    import is intentionally LAZY so importing this module never requires the
    OpenHands package to be installed (tests run on a bare host).
    """
    if explicit:
        return explicit

    env_key = os.environ.get(PRIVATE_KEY_ENV)
    if env_key:
        return env_key

    # PRD §5.3 fallback: reuse the OH auth signing key from app config.
    try:
        from openhands.core.config import load_app_config  # type: ignore
    except Exception as exc:  # pragma: no cover - bare-host / import-time only
        raise SentinelJwtKeyUnavailable(
            f"no Sentinel JWT signing key: set {PRIVATE_KEY_ENV} or pass "
            "private_key_pem (openhands.core.config unavailable)"
        ) from exc

    config = load_app_config()
    key = getattr(config, "jwt_private_key_pem", None)
    if not key:
        raise SentinelJwtKeyUnavailable(
            f"no Sentinel JWT signing key: set {PRIVATE_KEY_ENV} or pass "
            "private_key_pem (load_app_config() exposes no jwt_private_key_pem)"
        )
    return key


def mint_sentinel_jwt(
    user_id: str,
    login: str,
    *,
    private_key_pem: Optional[str] = None,
) -> str:
    """Mint an RS256 JWT for ``user_id`` scoped to Sentinel (PRD §5.3).

    The token carries exactly the claims acceptance U1 checks::

        sub        = user_id          # e.g. "github:1234567"
        login      = login
        aud        = "sentinel"
        token_use  = "sentinel_mcp"
        iat        = <now>
        exp        = <now> + 30 days

    Args:
        user_id: Stable user identity, becomes the ``sub`` claim.
        login: Human-readable login, becomes the ``login`` claim.
        private_key_pem: Optional explicit RS256 private key PEM. When omitted,
            the key is resolved from ``SENTINEL_JWT_PRIVATE_KEY`` or app config
            (see :func:`_resolve_private_key`).

    Returns:
        The encoded JWT as a ``str``.

    Raises:
        SentinelJwtKeyUnavailable: if no signing key can be resolved.
    """
    private_key = _resolve_private_key(private_key_pem)
    issued_at = int(time.time())
    payload = {
        "sub": user_id,
        "login": login,
        "aud": SENTINEL_AUDIENCE,
        "iat": issued_at,
        "exp": issued_at + SENTINEL_JWT_TTL_SECONDS,
        "token_use": SENTINEL_TOKEN_USE,
    }
    return pyjwt.encode(payload, private_key, algorithm=SENTINEL_JWT_ALGORITHM)


__all__ = [
    "SENTINEL_AUDIENCE",
    "SENTINEL_TOKEN_USE",
    "SENTINEL_JWT_TTL_SECONDS",
    "SENTINEL_JWT_ALGORITHM",
    "PRIVATE_KEY_ENV",
    "SentinelJwtKeyUnavailable",
    "mint_sentinel_jwt",
]
