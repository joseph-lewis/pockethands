"""Mint the short-TTL OpenHands loop credential for an IDE-launched Autopilot
loop (Remote Autopilot Launch PRD §3.1 Option A / D1).

This is the ``gck_``-key → loop-credential bridge — the crux of the Remote
Autopilot Launch feature. A headless desktop machine paired via notify holds a
scoped ``gck_`` key, NOT a 30-day OAuth JWT, and a ``gck_`` key cannot drive the
user's per-user OpenHands conversation/sandbox. The notify ``/launch`` endpoint
resolves the caller's ``user_id`` from the TRUSTED key→user binding (never the
body — PRD §3.4 invariant 1), then calls :func:`mint_loop_oh_jwt` here to mint a
scoped, short-lived OH JWT for THAT user only. The token is passed in-process to
the spawned loop as ``RALPH_OH_JWT`` — **never returned to the desktop, never
logged, never persisted** (matching the existing ``RALPH_OH_JWT`` discipline in
``ralph.py``).

**Why a separate module from** ``github_oauth_user_auth._mint_jwt``: that helper
mints the 30-DAY login JWT and lives in a module that pulls the heavy
``openhands.app_server.user_auth`` dependency tree (not importable in the overlay
unit-test venv). The mint itself needs nothing but PyJWT + the signing secret, so
it lives here in the ``push`` package (importable in tests) and produces a token
the SAME ``GitHubOAuthUserAuth.get_instance`` verifier accepts: identical secret
(``OPENHANDS_JWT_SECRET``), identical algorithm (HS256), and a ``sub`` matching
the canonical ``<provider>:<id>`` shape that verifier requires. The ONLY
differences from the login JWT are (a) a short TTL **hard-capped at 24h** (vs the
30-day login JWT) and (b) a ``scope: ralph-loop`` audit marker.
"""
from __future__ import annotations

import os
import re
import time

import jwt

#: Signing algorithm — MUST match ``github_oauth_user_auth.JWT_ALG`` so the
#: minted token verifies through the SAME ``GitHubOAuthUserAuth.get_instance``
#: path the loop's other requests use.
_JWT_ALG = "HS256"

#: Hard cap on the loop credential's lifetime (PRD §3.1 D1: "capped at 24h"). A
#: leaked launch can never mint a token that outlives this window.
LOOP_JWT_MAX_TTL_SECONDS = 24 * 60 * 60  # 24h

#: Default TTL when the caller passes none — the cap itself (the loop's expected
#: wall-clock is bounded by the cap; T3 may pass a tighter value).
LOOP_JWT_DEFAULT_TTL_SECONDS = LOOP_JWT_MAX_TTL_SECONDS

#: Canonical ``sub`` shape the loop JWT may carry. MIRRORS
#: ``github_oauth_user_auth._CANONICAL_SUB_RE`` (kept in sync deliberately rather
#: than imported, to avoid the heavy auth-module import in the overlay unit-test
#: venv): exactly ``github:<digits>`` OR ``gitlab:<digits>``, anchored and
#: digits-only so a forged or path-traversal id (``github:../x``, ``gitlab:``)
#: can NEVER be minted into a token (the malformed-id isolation guard).
_CANONICAL_SUB_RE = re.compile(r"\A(?:github|gitlab):[0-9]+\Z")

#: Env var holding the HS256 signing secret — the SAME one the login JWT signs
#: with. Read lazily (per call), never cached at import, so a deployment that
#: sets it after import and tests that ``monkeypatch.setenv`` it both work.
_ENV_SECRET = "OPENHANDS_JWT_SECRET"


class LoopJwtMintUnavailable(RuntimeError):
    """The server cannot mint a loop OH JWT right now.

    Raised when the signing machinery is absent (``OPENHANDS_JWT_SECRET`` unset
    or empty) or the bound user id is not canonical. The launch endpoint maps
    this to ``503 mint_unavailable`` (PRD §3.1 D1: never degrade silently). The
    message is deliberately secret-free, so it is safe to surface and log.
    """


def mint_loop_oh_jwt(
    user_id: str,
    *,
    ttl_seconds: int = LOOP_JWT_DEFAULT_TTL_SECONDS,
) -> str:
    """Mint a short-TTL OH loop credential for the BOUND user (PRD §3.1 A / D1).

    ``user_id`` is the key→user binding the launch endpoint resolved and is the
    ONLY value written as the token's ``sub`` — a launch can never mint a token
    for a different user (PRD §3.4 invariant 2). The TTL is clamped into
    ``(0, LOOP_JWT_MAX_TTL_SECONDS]``: a non-positive or over-cap request is
    clamped rather than rejected (the cap is a security property, not a 4xx), so
    the returned token's ``exp - iat`` is ALWAYS ``<= 24h``.

    Returns the encoded JWT string. The caller MUST keep it in-process (pass it
    to the loop env as ``RALPH_OH_JWT``) and MUST NOT return it to the desktop,
    log it, or persist it (matching the existing ``RALPH_OH_JWT`` discipline).

    Raises :class:`LoopJwtMintUnavailable` when ``OPENHANDS_JWT_SECRET`` is
    unset/empty or ``user_id`` is not a canonical ``<provider>:<id>`` — the
    launch endpoint surfaces that as ``503 mint_unavailable``.
    """
    # Validate the bound id BEFORE touching the secret: a forged / traversal id
    # must never reach jwt.encode (mirrors the get_instance sub-guard). The
    # binding is already canonical in practice, so this is defensive.
    if not isinstance(user_id, str) or not _CANONICAL_SUB_RE.match(user_id):
        raise LoopJwtMintUnavailable("non-canonical bound user id")
    secret = os.environ.get(_ENV_SECRET, "")
    if not secret:
        raise LoopJwtMintUnavailable(f"{_ENV_SECRET} is unset")
    capped = max(1, min(int(ttl_seconds), LOOP_JWT_MAX_TTL_SECONDS))
    now = int(time.time())
    payload = {
        "sub": user_id,
        "scope": "ralph-loop",
        "iat": now,
        "exp": now + capped,
    }
    return jwt.encode(payload, secret, algorithm=_JWT_ALG)
