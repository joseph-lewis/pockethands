"""Tests for sentinel_sync.jwt.mint_sentinel_jwt (PRD §5.3, §8.1 U1; task P1.3).

Acceptance U1 (verbatim from the tracker line):
    token decodes with the matching public key and contains aud="sentinel",
    sub=user_id, login, token_use="sentinel_mcp", exp == iat + 30d.

The mint path signs with RS256, so verifying needs the MATCHING PUBLIC key.
Each test generates a throwaway RSA keypair and injects the private half via
the ``private_key_pem=`` kwarg — no OpenHands install and no real signing key
required (PF2 is a deploy-env concern, not a unit-test precondition).

Both ``jwt`` (PyJWT) and ``cryptography`` (RS256 backend + keypair generation)
must be present; on a bare host without them this module SKIPS cleanly instead
of erroring at collection.

    python3 -m pytest tests/sentinel_sync/test_jwt.py
"""

from __future__ import annotations

import time

import pytest

jwt = pytest.importorskip("jwt")  # PyJWT
pytest.importorskip("cryptography")

from cryptography.hazmat.primitives import serialization  # noqa: E402
from cryptography.hazmat.primitives.asymmetric import rsa  # noqa: E402

from openhands.server.sentinel_sync.jwt import (  # noqa: E402
    SENTINEL_AUDIENCE,
    SENTINEL_JWT_TTL_SECONDS,
    PRIVATE_KEY_ENV,
    SentinelJwtKeyUnavailable,
    mint_sentinel_jwt,
)


@pytest.fixture
def rsa_keypair():
    """A fresh RS256 keypair as (private_pem, public_pem) strings."""
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    private_pem = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ).decode()
    public_pem = (
        key.public_key()
        .public_bytes(
            serialization.Encoding.PEM,
            serialization.PublicFormat.SubjectPublicKeyInfo,
        )
        .decode()
    )
    return private_pem, public_pem


# ─── U1 — the acceptance criterion ───────────────────────────────────────────


def test_mint_decodes_with_matching_public_key_and_claims(rsa_keypair):
    """U1: decodes with the matching public key; carries all required claims."""
    private_pem, public_pem = rsa_keypair
    before = int(time.time())
    token = mint_sentinel_jwt(
        "github:1234567", "octocat", private_key_pem=private_pem
    )
    after = int(time.time())

    assert isinstance(token, str)

    # Verifies the RS256 signature with the PUBLIC half + the aud claim.
    decoded = jwt.decode(
        token, public_pem, algorithms=["RS256"], audience=SENTINEL_AUDIENCE
    )

    assert decoded["aud"] == "sentinel"
    assert decoded["sub"] == "github:1234567"
    assert decoded["login"] == "octocat"
    assert decoded["token_use"] == "sentinel_mcp"
    # exp == iat + 30 days exactly.
    assert decoded["exp"] - decoded["iat"] == SENTINEL_JWT_TTL_SECONDS
    assert SENTINEL_JWT_TTL_SECONDS == 30 * 24 * 3600
    # iat is "now" (within the wall-clock window of the call).
    assert before <= decoded["iat"] <= after


def test_wrong_public_key_fails_verification(rsa_keypair):
    """A token signed by one key does NOT verify under a different public key.

    Guards the asymmetric trust property: Sentinel can only verify tokens
    minted with the matching private key, never forge or accept others.
    """
    private_pem, _ = rsa_keypair
    other_public = rsa.generate_private_key(
        public_exponent=65537, key_size=2048
    ).public_key().public_bytes(
        serialization.Encoding.PEM,
        serialization.PublicFormat.SubjectPublicKeyInfo,
    ).decode()

    token = mint_sentinel_jwt("github:1", "u", private_key_pem=private_pem)
    with pytest.raises(jwt.InvalidSignatureError):
        jwt.decode(
            token, other_public, algorithms=["RS256"], audience=SENTINEL_AUDIENCE
        )


def test_env_var_private_key_is_used(rsa_keypair, monkeypatch):
    """With no explicit key, SENTINEL_JWT_PRIVATE_KEY is the signing source."""
    private_pem, public_pem = rsa_keypair
    monkeypatch.setenv(PRIVATE_KEY_ENV, private_pem)

    token = mint_sentinel_jwt("github:42", "deploybot")  # no kwarg
    decoded = jwt.decode(
        token, public_pem, algorithms=["RS256"], audience=SENTINEL_AUDIENCE
    )
    assert decoded["sub"] == "github:42"
    assert decoded["login"] == "deploybot"


def test_missing_key_raises(monkeypatch):
    """No explicit kwarg, no env var, no importable app config → clear error.

    Ensures the caller can record a sync failure rather than mint a bad token.
    The openhands package is not installed on the test host, so the app-config
    fallback also misses and the resolver raises.
    """
    monkeypatch.delenv(PRIVATE_KEY_ENV, raising=False)
    with pytest.raises(SentinelJwtKeyUnavailable):
        mint_sentinel_jwt("github:1", "u")
