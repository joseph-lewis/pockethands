"""Unit tests for ``openhands.server.auth.state_cookie`` (T-GL-S10).

PRD §2.4 mandates four things of the state cookie:

1. **Round-trip integrity** — ``verify(mint(user_id))`` must return the
   exact ``user_id`` that was minted (no truncation, no Unicode
   normalisation surprises).
2. **Tamper-evidence** — ANY mutation of the payload or HMAC segment
   must be rejected. The HMAC's job is to make this true even if the
   attacker knows the format and the user_id.
3. **Expiry** — a cookie past its ``exp`` must be rejected even if the
   HMAC is intact (replay-window bound = 10 minutes per the PRD).
4. **Secret-binding** — a cookie minted under secret S1 must NOT verify
   under secret S2. This is the cross-deploy / secret-rotation
   guarantee — if Joseph rotates ``OPENHANDS_JWT_SECRET``, all
   in-flight link flows die cleanly (HTTP 400 at callback) rather than
   silently landing tokens on the wrong user.

The tests deliberately use the module's PUBLIC api only (``mint``,
``verify``, ``StateCookieInvalid``, ``StateCookieMisconfigured``,
``PREFIX``, ``ENV_SECRET``, ``DEFAULT_TTL_SECONDS``). Internal helpers
(``_secret``, ``_hmac``, ``_b64encode``) are touched ONLY by the tamper
tests that need to forge a payload+HMAC pair under a wrong secret — the
forging itself is a legitimate part of "test the negative case".

No fixtures from ``conftest.py`` are required here: this module is
self-contained and uses ``monkeypatch.setenv`` for the secret directly,
mirroring the push-suite convention of opting in to fixtures explicitly.
"""
from __future__ import annotations

import base64
import hashlib
import hmac as _hmac_mod
import json
import time

import pytest

from openhands.server.auth import state_cookie
from openhands.server.auth.state_cookie import (
    DEFAULT_TTL_SECONDS,
    ENV_SECRET,
    PREFIX,
    StateCookieInvalid,
    StateCookieMisconfigured,
    mint,
    verify,
)

#: A non-secret test value — long enough that ``hmac.new`` won't pad it
#: in a confusing way, and obviously synthetic so a grep for real
#: deploy secrets never matches this file.
TEST_SECRET = 'ralph-test-state-cookie-secret-not-real'

#: Canonical user_id used across the round-trip tests. Matches PRD §2.3
#: shape ``^[a-z]+:[0-9]+$`` so the cookie's user_id field would also
#: pass downstream provider_token_store validation.
TEST_USER_ID = 'github:111'


@pytest.fixture
def secret(monkeypatch: pytest.MonkeyPatch) -> str:
    """Install ``OPENHANDS_JWT_SECRET`` for the test and return its value."""
    monkeypatch.setenv(ENV_SECRET, TEST_SECRET)
    return TEST_SECRET


# ─── Round-trip cases ────────────────────────────────────────────────────


def test_mint_verify_roundtrip_returns_user_id(secret: str) -> None:
    token = mint(TEST_USER_ID)
    assert verify(token) == TEST_USER_ID


def test_mint_verify_roundtrip_with_custom_ttl(secret: str) -> None:
    """A shorter TTL still round-trips inside its lifetime."""
    token = mint(TEST_USER_ID, ttl_seconds=30)
    assert verify(token) == TEST_USER_ID


def test_mint_verify_roundtrip_preserves_non_ascii_safe_user_id(
    secret: str,
) -> None:
    """User ids may legitimately contain characters that need escaping.

    PRD §2.3 restricts the persistence shape to ``^[a-z]+:[0-9]+$``, but
    the state cookie itself doesn't validate the shape — that's the
    callback's job. Confirm the cookie at least survives an embedded
    colon, which is the only non-alnum char inside a legal user_id.
    """
    token = mint('github:9223372036854775807')
    assert verify(token) == 'github:9223372036854775807'


def test_mint_produces_different_token_per_call(secret: str) -> None:
    """Random nonce ⇒ same user_id ⇒ two distinct cookies.

    Without a per-mint nonce, two link-start calls inside the same wall
    second would produce identical state values and a CSRF attacker who
    observed one cookie could replay it. The nonce defeats that.
    """
    token_one = mint(TEST_USER_ID)
    token_two = mint(TEST_USER_ID)
    assert token_one != token_two
    assert verify(token_one) == TEST_USER_ID
    assert verify(token_two) == TEST_USER_ID


def test_mint_token_uses_documented_prefix(secret: str) -> None:
    """The wire prefix is part of the contract; tests should pin it."""
    token = mint(TEST_USER_ID)
    assert token.startswith(PREFIX)
    body = token[len(PREFIX):]
    assert body.count('.') == 1


def test_default_ttl_is_ten_minutes(secret: str) -> None:
    """PRD §2.4 part 3 mandates a 10-minute window."""
    assert DEFAULT_TTL_SECONDS == 600


# ─── Mint-side argument validation ───────────────────────────────────────


def test_mint_rejects_empty_user_id(secret: str) -> None:
    with pytest.raises(ValueError):
        mint('')


def test_mint_rejects_non_string_user_id(secret: str) -> None:
    with pytest.raises(ValueError):
        mint(None)  # type: ignore[arg-type]


def test_mint_rejects_zero_ttl(secret: str) -> None:
    with pytest.raises(ValueError):
        mint(TEST_USER_ID, ttl_seconds=0)


def test_mint_rejects_negative_ttl(secret: str) -> None:
    with pytest.raises(ValueError):
        mint(TEST_USER_ID, ttl_seconds=-1)


# ─── Misconfiguration ────────────────────────────────────────────────────


def test_mint_without_secret_raises_misconfigured(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Unset secret ⇒ mint blows up loudly (server-side problem)."""
    monkeypatch.delenv(ENV_SECRET, raising=False)
    with pytest.raises(StateCookieMisconfigured):
        mint(TEST_USER_ID)


def test_mint_with_empty_secret_raises_misconfigured(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Empty string for the secret env var is treated as unset."""
    monkeypatch.setenv(ENV_SECRET, '')
    with pytest.raises(StateCookieMisconfigured):
        mint(TEST_USER_ID)


def test_verify_without_secret_raises_misconfigured(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Verify must distinguish "bad cookie" from "broken server"."""
    # Mint while the secret is configured...
    monkeypatch.setenv(ENV_SECRET, TEST_SECRET)
    token = mint(TEST_USER_ID)
    # ...then unset and verify.
    monkeypatch.delenv(ENV_SECRET, raising=False)
    with pytest.raises(StateCookieMisconfigured):
        verify(token)


# ─── Tampering: HMAC integrity ───────────────────────────────────────────


def test_verify_rejects_tampered_hmac(secret: str) -> None:
    """Mutating one byte of the HMAC must fail verification."""
    token = mint(TEST_USER_ID)
    payload_b64, mac_b64 = token[len(PREFIX):].split('.')
    # Flip the last char — pick a different ASCII char so the mutation
    # is guaranteed (not just "happen to be the same after rotation").
    mutated_last = 'A' if mac_b64[-1] != 'A' else 'B'
    tampered = f'{PREFIX}{payload_b64}.{mac_b64[:-1]}{mutated_last}'
    with pytest.raises(StateCookieInvalid):
        verify(tampered)


def test_verify_rejects_tampered_payload(secret: str) -> None:
    """Mutating the payload while keeping the HMAC fails verification.

    This is the load-bearing case for the state cookie's security
    contract: an attacker who can see the cookie should not be able to
    rewrite the user_id inside it to land tokens on a different account.
    """
    token = mint(TEST_USER_ID)
    payload_b64, mac_b64 = token[len(PREFIX):].split('.')
    # Decode, mutate user_id, re-encode the payload — keep the OLD mac.
    payload = json.loads(_b64decode(payload_b64))
    payload['user_id'] = 'github:999'
    new_payload_b64 = _b64encode(
        json.dumps(payload, sort_keys=True, separators=(',', ':')).encode(
            'utf-8'
        )
    )
    tampered = f'{PREFIX}{new_payload_b64}.{mac_b64}'
    with pytest.raises(StateCookieInvalid):
        verify(tampered)


def test_verify_rejects_payload_with_extended_exp(secret: str) -> None:
    """An attacker can't extend the expiry while keeping the HMAC."""
    token = mint(TEST_USER_ID, ttl_seconds=1)
    payload_b64, mac_b64 = token[len(PREFIX):].split('.')
    payload = json.loads(_b64decode(payload_b64))
    payload['exp'] = int(time.time()) + 86400  # +1 day
    new_payload_b64 = _b64encode(
        json.dumps(payload, sort_keys=True, separators=(',', ':')).encode(
            'utf-8'
        )
    )
    tampered = f'{PREFIX}{new_payload_b64}.{mac_b64}'
    with pytest.raises(StateCookieInvalid):
        verify(tampered)


# ─── Expiry ──────────────────────────────────────────────────────────────


def test_verify_rejects_expired_cookie(
    secret: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A cookie past its ``exp`` must be rejected even if HMAC is intact.

    Travels forward in time via ``monkeypatch`` on ``time.time`` rather
    than ``time.sleep`` — the suite must run in well under a second.
    """
    fixed_now = 1_700_000_000
    monkeypatch.setattr(state_cookie.time, 'time', lambda: fixed_now)
    token = mint(TEST_USER_ID, ttl_seconds=60)
    # Jump forward past the expiry.
    monkeypatch.setattr(
        state_cookie.time, 'time', lambda: fixed_now + 120
    )
    with pytest.raises(StateCookieInvalid):
        verify(token)


def test_verify_accepts_cookie_at_exp_boundary(
    secret: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    """``exp == now`` is still valid (strict-less-than comparison).

    Pins the boundary: ``state_cookie.verify`` uses ``exp < int(now)``
    so a cookie minted with ``exp = now`` survives at ``now`` and dies
    at ``now + 1``. Locking this prevents an accidental flip to ``<=``
    that would make the cookie's effective TTL 0 seconds when the host
    clock and the wall second align.
    """
    fixed_now = 1_700_000_000
    monkeypatch.setattr(state_cookie.time, 'time', lambda: fixed_now)
    token = mint(TEST_USER_ID, ttl_seconds=1)
    monkeypatch.setattr(
        state_cookie.time, 'time', lambda: fixed_now + 1
    )
    # exp == now → still valid (boundary inclusive on the verify side).
    assert verify(token) == TEST_USER_ID
    # One second later: rejected.
    monkeypatch.setattr(
        state_cookie.time, 'time', lambda: fixed_now + 2
    )
    with pytest.raises(StateCookieInvalid):
        verify(token)


# ─── Wrong-secret verification ───────────────────────────────────────────


def test_verify_rejects_cookie_minted_under_different_secret(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Secret-rotation safety: old cookies die under the new secret."""
    monkeypatch.setenv(ENV_SECRET, TEST_SECRET)
    token = mint(TEST_USER_ID)
    # Rotate the secret — same env var, different value.
    monkeypatch.setenv(ENV_SECRET, 'a-completely-different-secret')
    with pytest.raises(StateCookieInvalid):
        verify(token)


def test_verify_rejects_forged_cookie_signed_with_wrong_secret(
    secret: str,
) -> None:
    """An attacker who knows the format but not the secret can't forge."""
    payload = {
        'user_id': 'github:attacker',
        'nonce': 'abcdefghij',
        'exp': int(time.time()) + 600,
    }
    payload_b64 = _b64encode(
        json.dumps(payload, sort_keys=True, separators=(',', ':')).encode(
            'utf-8'
        )
    )
    bad_mac = _hmac_mod.new(
        b'wrong-secret',
        (PREFIX + payload_b64).encode('ascii'),
        hashlib.sha256,
    ).digest()
    bad_mac_b64 = _b64encode(bad_mac)
    forged = f'{PREFIX}{payload_b64}.{bad_mac_b64}'
    with pytest.raises(StateCookieInvalid):
        verify(forged)


# ─── Shape / parse-level rejections ──────────────────────────────────────


def test_verify_rejects_wrong_prefix(secret: str) -> None:
    """A v2-or-other-version cookie can't replay as v1."""
    with pytest.raises(StateCookieInvalid):
        verify('state.v2.foo.bar')


def test_verify_rejects_missing_prefix(secret: str) -> None:
    """Bare ``<payload>.<hmac>`` without the ``state.v1.`` prefix fails."""
    with pytest.raises(StateCookieInvalid):
        verify('foo.bar')


def test_verify_rejects_empty_string(secret: str) -> None:
    with pytest.raises(StateCookieInvalid):
        verify('')


def test_verify_rejects_non_string_token(secret: str) -> None:
    with pytest.raises(StateCookieInvalid):
        verify(None)  # type: ignore[arg-type]


def test_verify_rejects_single_segment_body(secret: str) -> None:
    """``state.v1.<one-segment>`` (no ``.<hmac>``) is malformed."""
    with pytest.raises(StateCookieInvalid):
        verify(f'{PREFIX}onlyonesegment')


def test_verify_rejects_three_segment_body(secret: str) -> None:
    """Extra ``.`` after the payload is malformed."""
    with pytest.raises(StateCookieInvalid):
        verify(f'{PREFIX}a.b.c')


def test_verify_rejects_empty_payload_segment(secret: str) -> None:
    with pytest.raises(StateCookieInvalid):
        verify(f'{PREFIX}.maconly')


def test_verify_rejects_empty_mac_segment(secret: str) -> None:
    with pytest.raises(StateCookieInvalid):
        verify(f'{PREFIX}payloadonly.')


def test_verify_rejects_payload_that_decodes_to_non_object(
    secret: str,
) -> None:
    """A JSON array (or string/int) in the payload slot must be rejected."""
    payload_b64 = _b64encode(b'["not", "a", "dict"]')
    mac_b64 = _hmac_mod.new(
        TEST_SECRET.encode('utf-8'),
        (PREFIX + payload_b64).encode('ascii'),
        hashlib.sha256,
    ).digest()
    token = f'{PREFIX}{payload_b64}.{_b64encode(mac_b64)}'
    with pytest.raises(StateCookieInvalid):
        verify(token)


def test_verify_rejects_payload_missing_exp(secret: str) -> None:
    payload_b64 = _b64encode(
        json.dumps({'user_id': 'github:111', 'nonce': 'x'}).encode('utf-8')
    )
    mac_b64 = _hmac_mod.new(
        TEST_SECRET.encode('utf-8'),
        (PREFIX + payload_b64).encode('ascii'),
        hashlib.sha256,
    ).digest()
    token = f'{PREFIX}{payload_b64}.{_b64encode(mac_b64)}'
    with pytest.raises(StateCookieInvalid):
        verify(token)


def test_verify_rejects_payload_missing_user_id(secret: str) -> None:
    payload_b64 = _b64encode(
        json.dumps(
            {'exp': int(time.time()) + 60, 'nonce': 'x'}
        ).encode('utf-8')
    )
    mac_b64 = _hmac_mod.new(
        TEST_SECRET.encode('utf-8'),
        (PREFIX + payload_b64).encode('ascii'),
        hashlib.sha256,
    ).digest()
    token = f'{PREFIX}{payload_b64}.{_b64encode(mac_b64)}'
    with pytest.raises(StateCookieInvalid):
        verify(token)


def test_verify_rejects_payload_with_bool_exp(secret: str) -> None:
    """``True`` is an ``int`` subclass in Python; verify must reject it."""
    payload_b64 = _b64encode(
        json.dumps(
            {'user_id': 'github:111', 'exp': True, 'nonce': 'x'}
        ).encode('utf-8')
    )
    mac_b64 = _hmac_mod.new(
        TEST_SECRET.encode('utf-8'),
        (PREFIX + payload_b64).encode('ascii'),
        hashlib.sha256,
    ).digest()
    token = f'{PREFIX}{payload_b64}.{_b64encode(mac_b64)}'
    with pytest.raises(StateCookieInvalid):
        verify(token)


def test_verify_rejects_undecodable_payload(secret: str) -> None:
    """Valid HMAC over garbage bytes still fails the JSON-decode step."""
    payload_b64 = _b64encode(b'not-valid-json{')
    mac_b64 = _hmac_mod.new(
        TEST_SECRET.encode('utf-8'),
        (PREFIX + payload_b64).encode('ascii'),
        hashlib.sha256,
    ).digest()
    token = f'{PREFIX}{payload_b64}.{_b64encode(mac_b64)}'
    with pytest.raises(StateCookieInvalid):
        verify(token)


# ─── Local b64 helpers (mirror state_cookie's internal helpers) ──────────
#
# Duplicated here rather than imported as private symbols so the tests
# treat ``state_cookie`` as a black box. If the wire encoding ever
# changes, these helpers will diverge and the tamper tests will fail
# loudly — which is exactly the alarm we want.


def _b64encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def _b64decode(text: str) -> bytes:
    pad = '=' * (-len(text) % 4)
    return base64.urlsafe_b64decode(text + pad)
