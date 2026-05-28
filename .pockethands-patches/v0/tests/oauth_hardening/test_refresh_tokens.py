"""Fix C part 1 — refresh-token issuance + storage (T-OH-S6).

PRD POCKETHANDS_OAUTH_HARDENING §1.3 + §2.1 + §3 T-OH-S6. Ten tests covering
the ``refresh_tokens`` module (``mint`` / ``verify`` / ``rotate`` /
``revoke_all``) plus the callback wiring that appends ``&refresh=<rt>`` to the
OAuth redirect:

 1. ``test_mint_and_verify_roundtrip``       — mint then verify returns the user.
 2. ``test_verify_rejects_tampered_hmac``     — a flipped HMAC fails verify.
 3. ``test_verify_rejects_expired``           — past-expiry entry fails verify.
 4. ``test_verify_rejects_unknown_jti``       — valid HMAC, jti not in file → None.
 5. ``test_rotate_invalidates_old_token``     — old token dead after rotate.
 6. ``test_rotate_atomic_on_failure``         — write crash leaves old valid.
 7. ``test_revoke_all_empties_file``          — logout-style mass revoke.
 8. ``test_per_user_isolation``               — A's token can't verify as B.
 9. ``test_callback_returns_refresh_in_redirect`` — login redirect has refresh=.
10. ``test_user_agent_and_ip_recorded``       — UA/IP persisted on the entry.

Tests 1-8 + 10 use only the stdlib ``refresh_tokens`` module, so they run on a
bare dev box AND in the container. Test 9 drives the full FastAPI callback and
is guarded by ``importorskip('fastapi'/'jwt')`` so it skips cleanly off-box
(the container always has them).

The ``home_dir`` fixture relocates ``$HOME`` to a tmp dir so the per-user
``~/.openhands/users/<id>/refresh_tokens.json`` writes never touch the real
home — ``refresh_tokens`` resolves the path via ``Path.home()`` on every call.
"""
from __future__ import annotations

import json
import uuid
from pathlib import Path

import pytest

from openhands.server.auth import refresh_tokens

# Canonical test user ids in the ``^[a-z]+:[0-9]+$`` shape the store accepts.
# (Defined here rather than imported from conftest so this suite is legible
# standalone; they match conftest.USER_ID_A / USER_ID_B by convention.)
USER_A = 'github:111'
USER_B = 'github:222'


@pytest.fixture
def home_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """Point ``$HOME`` at a tmp dir so per-user token files stay isolated.

    ``refresh_tokens`` builds every path from ``Path.home()`` (which reads
    ``$HOME`` on POSIX), so setting it here redirects all writes under the
    test's ``tmp_path`` without an env var in the module itself.
    """
    home = tmp_path / 'home'
    home.mkdir()
    monkeypatch.setenv('HOME', str(home))
    return home


def _read_doc(user_id: str) -> dict:
    """Read the raw on-disk refresh-token document for assertions."""
    return json.loads(refresh_tokens._token_path(user_id).read_bytes())


# ─── 1: mint + verify happy path ─────────────────────────────────────────────


def test_mint_and_verify_roundtrip(home_dir, monkeypatch_env) -> None:
    """A freshly minted token verifies back to its user + stored entry."""
    monkeypatch_env()
    wire, entry = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')

    result = refresh_tokens.verify(wire)

    assert result is not None
    user_id, stored = result
    assert user_id == USER_A
    assert stored['jti'] == entry['jti']
    # Wire format is <user_id_b64>.<jti>.<hmac> — three dot-separated parts.
    assert wire.count('.') == 2


# ─── 2: tampered HMAC ────────────────────────────────────────────────────────


def test_verify_rejects_tampered_hmac(home_dir, monkeypatch_env) -> None:
    """Flipping the HMAC segment makes the token fail constant-time compare."""
    monkeypatch_env()
    wire, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')
    uid_b64, jti, mac = wire.split('.')
    tampered = f'{uid_b64}.{jti}.{"0" * len(mac)}'

    assert refresh_tokens.verify(tampered) is None


# ─── 3: expired entry ────────────────────────────────────────────────────────


def test_verify_rejects_expired(home_dir, monkeypatch_env, frozen_time) -> None:
    """A token past its ``expires_at`` no longer verifies."""
    monkeypatch_env()
    frozen_time.set(1_700_000_000)
    wire, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')
    assert refresh_tokens.verify(wire) is not None  # valid before expiry.

    frozen_time.advance(refresh_tokens.DEFAULT_TTL_SECONDS + 1)
    assert refresh_tokens.verify(wire) is None  # crossed the 90-day window.


# ─── 4: unknown jti ──────────────────────────────────────────────────────────


def test_verify_rejects_unknown_jti(home_dir, monkeypatch_env) -> None:
    """A correctly-HMAC'd token whose jti isn't on file fails verify.

    Models a revoked / rotated-away / never-issued jti for a known user.
    The HMAC is valid (computed over the jti with the real secret) so this
    isolates the file-membership check from the signature check.
    """
    monkeypatch_env()
    orphan_jti = uuid.uuid4().hex
    wire = refresh_tokens._wire_token(USER_A, orphan_jti)  # valid HMAC, no file.

    assert refresh_tokens.verify(wire) is None


# ─── 5: rotation invalidates the old token ───────────────────────────────────


def test_rotate_invalidates_old_token(home_dir, monkeypatch_env) -> None:
    """After rotate, the old token is dead and a fresh one verifies."""
    monkeypatch_env()
    old_wire, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')

    rotated = refresh_tokens.rotate(old_wire, 'ua2', '5.6.7.8')

    assert rotated is not None
    new_wire, new_entry = rotated
    assert new_wire != old_wire
    assert refresh_tokens.verify(old_wire) is None  # old invalidated.
    new_result = refresh_tokens.verify(new_wire)
    assert new_result is not None and new_result[1]['jti'] == new_entry['jti']
    # Exactly one live token remains on disk (old removed, new appended).
    assert len(_read_doc(USER_A)['tokens']) == 1


# ─── 6: rotation is crash-safe ───────────────────────────────────────────────


def test_rotate_atomic_on_failure(
    home_dir, monkeypatch_env, monkeypatch
) -> None:
    """A write failure mid-rotate leaves the OLD token valid (no half-revoke).

    We mint a token, then make ``os.replace`` (the final atomic swap in
    ``_atomic_write``) raise. ``rotate`` should propagate the error WITHOUT
    having mutated the on-disk file, so the old token still verifies — the
    PRD §1.3 rotation invariant ("if the file write fails ... the OLD refresh
    token MUST still be valid").
    """
    monkeypatch_env()
    old_wire, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')

    def _boom(*_a, **_k):
        raise OSError('simulated disk-full during rotate')

    monkeypatch.setattr(refresh_tokens.os, 'replace', _boom)

    with pytest.raises(OSError):
        refresh_tokens.rotate(old_wire, 'ua', '1.2.3.4')

    # verify() only reads the file (no os.replace), so it still works and the
    # original entry survived the failed swap.
    assert refresh_tokens.verify(old_wire) is not None


# ─── 7: revoke_all (logout) ──────────────────────────────────────────────────


def test_revoke_all_empties_file(home_dir, monkeypatch_env) -> None:
    """``revoke_all`` clears every token and reports the count revoked."""
    monkeypatch_env()
    wires = [refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')[0] for _ in range(3)]

    revoked = refresh_tokens.revoke_all(USER_A)

    assert revoked == 3
    assert _read_doc(USER_A)['tokens'] == []
    for wire in wires:
        assert refresh_tokens.verify(wire) is None
    # Idempotent: a second revoke on the now-empty file revokes nothing.
    assert refresh_tokens.revoke_all(USER_A) == 0


# ─── 8: per-user isolation ───────────────────────────────────────────────────


def test_per_user_isolation(home_dir, monkeypatch_env) -> None:
    """User A's token must not verify under user B's namespace.

    Both the legitimate case (A's token verifies as A, not B) and the
    forged-prefix attack (A's valid jti+HMAC re-wrapped with B's user-id
    prefix) are checked. The forged token has a VALID HMAC — the spec hashes
    the jti only — so isolation rests entirely on the membership check: A's
    jti isn't in B's file, so it can't verify as B.
    """
    monkeypatch_env()
    wire_a, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')
    refresh_tokens.mint(USER_B, 'ua', '1.2.3.4')

    # Legit token resolves to A, never B.
    result = refresh_tokens.verify(wire_a)
    assert result is not None and result[0] == USER_A

    # Forge B-prefixed wire token carrying A's jti (HMAC stays valid).
    _, jti_a, _ = refresh_tokens._split_wire(wire_a)
    forged_for_b = refresh_tokens._wire_token(USER_B, jti_a)
    assert refresh_tokens.verify(forged_for_b) is None  # A's jti absent in B.


# ─── 9: callback wires the refresh token into the redirect ───────────────────


def test_callback_returns_refresh_in_redirect(
    monkeypatch,
    monkeypatch_env,
    state_store_dir,
    home_dir,
    mock_github_token_endpoint,
) -> None:
    """A happy-path GitHub login redirect carries BOTH ``token`` and ``refresh``.

    Mirrors the friendly-retry suite's router-mount idiom: stamp env, reload
    the module so its import-time constants pick the env up, mount the router,
    seed a valid CSRF state, mock GitHub's HTTP, then drive the callback. The
    mocked ``/user`` returns ``octocat`` (id 583231); the default empty
    allow-list is open, so the happy path mints a JWT + refresh token.
    """
    pytest.importorskip('fastapi')
    pytest.importorskip('jwt')

    import importlib
    import time as _time
    from urllib.parse import parse_qs, urlparse

    from fastapi import FastAPI
    from fastapi.testclient import TestClient

    from openhands.server.auth import oauth_state_store

    monkeypatch_env()
    from openhands.server.auth import github_oauth_user_auth as gh

    importlib.reload(gh)
    app = FastAPI()
    app.include_router(gh.auth_router)
    client = TestClient(app)

    oauth_state_store.put('cbstate', 'oh://auth/callback', _time.time() + 600)
    mock_github_token_endpoint.install_into_httpx(monkeypatch)

    resp = client.get(
        '/auth/github/callback',
        params={'code': 'x', 'state': 'cbstate'},
        follow_redirects=False,
    )

    assert resp.status_code == 302
    location = resp.headers['location']
    query = parse_qs(urlparse(location).query)
    assert 'token' in query, location
    assert 'refresh' in query, location
    # The refresh wire token verifies for the logged-in user (octocat → id 583231).
    verified = refresh_tokens.verify(query['refresh'][0])
    assert verified is not None and verified[0] == 'github:583231'


# ─── 10: UA + IP are recorded ────────────────────────────────────────────────


def test_user_agent_and_ip_recorded(home_dir, monkeypatch_env) -> None:
    """The stored entry captures the caller's user-agent and IP (PRD §1.3)."""
    monkeypatch_env()
    ua = 'PocketHands/1.0 (Android 14; Pixel 8)'
    ip = '203.0.113.7'
    wire, entry = refresh_tokens.mint(USER_A, ua, ip)

    assert entry['user_agent'] == ua
    assert entry['ip'] == ip
    # Persisted, not just returned.
    result = refresh_tokens.verify(wire)
    assert result is not None
    _, stored = result
    assert stored['user_agent'] == ua
    assert stored['ip'] == ip
