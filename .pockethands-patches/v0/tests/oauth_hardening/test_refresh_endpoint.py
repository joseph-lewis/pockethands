"""Fix C part 2 — refresh + logout endpoints (T-OH-S7).

PRD POCKETHANDS_OAUTH_HARDENING §1.3 + §2.4 + §3 T-OH-S7. Eight tests covering
the two new routes on ``github_oauth_user_auth.auth_router``:

 1. ``test_refresh_happy_path``               — valid RT → 200 with the §1.3 body.
 2. ``test_refresh_invalid_token_returns_401`` — garbage RT → 401 invalid_refresh_token.
 3. ``test_refresh_rotates_token``             — old RT dead (401) after one refresh.
 4. ``test_refresh_returns_new_jwt_with_correct_sub`` — minted JWT carries the user's sub.
 5. ``test_refresh_anonymous_no_jwt_required`` — no Bearer header needed for /refresh.
 6. ``test_logout_requires_jwt``               — /logout with no Bearer → 401.
 7. ``test_logout_revokes_all_user_tokens``    — 3 RTs minted, logout, all 3 → 401.
 8. ``test_logout_other_users_unaffected``     — logout A leaves B's RTs working.

Routing-level tests mount ``github_oauth_user_auth.auth_router`` into a bare
``FastAPI`` app and drive it with ``TestClient`` (the friendly-retry / S6
idiom). The GitHub module reads ``JWT_SECRET`` into a module constant AT
IMPORT, so :func:`_client` stamps the env via ``monkeypatch_env`` and
``importlib.reload``\\s the module BEFORE mounting the router. The
``home_dir`` fixture relocates ``$HOME`` so the per-user
``~/.openhands/users/<id>/refresh_tokens.json`` writes stay in a tmp dir —
``refresh_tokens`` resolves every path via ``Path.home()`` per call.

Requires ``fastapi`` / ``jwt`` / ``httpx`` (always present in the container);
skipped cleanly on a bare box via ``importorskip``.
"""
from __future__ import annotations

import importlib
from pathlib import Path

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('jwt')
pytest.importorskip('httpx')

import jwt as _jwt  # noqa: E402
from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.auth import refresh_tokens  # noqa: E402

# Canonical test user ids in the ``^[a-z]+:[0-9]+$`` shape (match conftest's
# USER_ID_A / USER_ID_B by convention; defined here so this suite reads
# standalone).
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


def _client(monkeypatch_env):
    """Reload the GitHub module with stamped env and mount its router.

    Returns ``(gh_module, TestClient)``. The env (incl. the JWT secret the
    refresh-token HMAC + JWT signing share) is stamped BEFORE the reload so
    the module's import-time ``JWT_SECRET`` constant picks it up.
    """
    monkeypatch_env()
    from openhands.server.auth import github_oauth_user_auth as gh

    importlib.reload(gh)
    app = FastAPI()
    app.include_router(gh.auth_router)
    return gh, TestClient(app)


# ─── 1: refresh happy path ───────────────────────────────────────────────────


def test_refresh_happy_path(monkeypatch_env, home_dir) -> None:
    """A valid refresh token → 200 with the PRD §1.3 response body.

    Mint a refresh token straight through ``refresh_tokens.mint`` (same store
    the callback uses), POST it, and confirm the three documented fields plus
    the 30-day ``expires_in`` come back and the new RT differs from the old.
    """
    gh, client = _client(monkeypatch_env)
    old_rt, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')

    resp = client.post('/auth/github/refresh', json={'refresh_token': old_rt})

    assert resp.status_code == 200
    body = resp.json()
    assert set(body) == {'access_token', 'refresh_token', 'expires_in'}
    assert body['expires_in'] == gh.JWT_TTL_SECONDS == 2592000
    assert body['refresh_token'] and body['refresh_token'] != old_rt
    assert body['access_token']


# ─── 2: invalid token ────────────────────────────────────────────────────────


def test_refresh_invalid_token_returns_401(monkeypatch_env, home_dir) -> None:
    """A garbage refresh token → 401 ``{"error": "invalid_refresh_token"}``."""
    _, client = _client(monkeypatch_env)

    resp = client.post(
        '/auth/github/refresh', json={'refresh_token': 'not-a-real-token'}
    )

    assert resp.status_code == 401
    assert resp.json() == {'error': 'invalid_refresh_token'}


# ─── 3: rotation invalidates the presented token ─────────────────────────────


def test_refresh_rotates_token(monkeypatch_env, home_dir) -> None:
    """After one successful refresh, re-presenting the OLD token → 401.

    The endpoint rotates on every success (PRD §1.3), so a replayed refresh
    token is dead — only the freshly returned token is live.
    """
    _, client = _client(monkeypatch_env)
    old_rt, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')

    first = client.post('/auth/github/refresh', json={'refresh_token': old_rt})
    assert first.status_code == 200
    new_rt = first.json()['refresh_token']

    # Replaying the old token now fails; the new token still works.
    replay = client.post('/auth/github/refresh', json={'refresh_token': old_rt})
    assert replay.status_code == 401
    assert replay.json() == {'error': 'invalid_refresh_token'}

    again = client.post('/auth/github/refresh', json={'refresh_token': new_rt})
    assert again.status_code == 200


# ─── 4: minted JWT carries the right sub ──────────────────────────────────────


def test_refresh_returns_new_jwt_with_correct_sub(
    monkeypatch_env, home_dir
) -> None:
    """The access token returned by /refresh is a JWT whose ``sub`` is the user.

    Decode with the same HS256 secret the module signed it with and confirm
    ``sub == 'github:111'`` — the refreshed JWT represents the same identity
    the refresh token was minted for.
    """
    gh, client = _client(monkeypatch_env)
    rt, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')

    resp = client.post('/auth/github/refresh', json={'refresh_token': rt})

    assert resp.status_code == 200
    payload = _jwt.decode(
        resp.json()['access_token'], gh.JWT_SECRET, algorithms=[gh.JWT_ALG]
    )
    assert payload['sub'] == USER_A


# ─── 5: refresh is anonymous (no Bearer header) ───────────────────────────────


def test_refresh_anonymous_no_jwt_required(monkeypatch_env, home_dir) -> None:
    """/refresh succeeds with NO ``Authorization`` header (PRD §1.3).

    The refresh token in the body is the only credential — the access JWT is
    expired/absent by the time the app calls /refresh, so requiring a Bearer
    header would defeat the whole purpose.
    """
    _, client = _client(monkeypatch_env)
    rt, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')

    # No Authorization header set on this request.
    resp = client.post('/auth/github/refresh', json={'refresh_token': rt})

    assert resp.status_code == 200
    assert 'access_token' in resp.json()


# ─── 6: logout requires a JWT ─────────────────────────────────────────────────


def test_logout_requires_jwt(monkeypatch_env, home_dir) -> None:
    """POST /api/v1/auth/logout with no Bearer token → 401."""
    _, client = _client(monkeypatch_env)

    resp = client.post('/api/v1/auth/logout')

    assert resp.status_code == 401


# ─── 7: logout revokes every refresh token for the user ───────────────────────


def test_logout_revokes_all_user_tokens(monkeypatch_env, home_dir) -> None:
    """Three RTs minted, logout, then ALL three fail to refresh (401).

    Models the PRD §1.3 logout contract: signing out on one device kills the
    silent-refresh capability on every device the user was signed in on.
    """
    gh, client = _client(monkeypatch_env)
    rts = [refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')[0] for _ in range(3)]
    bearer = gh._mint_jwt('github:111', 'octocat', 'github', 'github:111')

    logout = client.post(
        '/api/v1/auth/logout', headers={'Authorization': f'Bearer {bearer}'}
    )
    assert logout.status_code == 204

    for rt in rts:
        resp = client.post('/auth/github/refresh', json={'refresh_token': rt})
        assert resp.status_code == 401, rt


# ─── 8: logout is per-user ────────────────────────────────────────────────────


def test_logout_other_users_unaffected(monkeypatch_env, home_dir) -> None:
    """Logging out user A leaves user B's refresh tokens fully working.

    Per-user isolation (PRD §2.1): ``revoke_all`` is scoped to the JWT-derived
    user_id, so A's logout must not touch B's ``refresh_tokens.json``.
    """
    gh, client = _client(monkeypatch_env)
    rt_a, _ = refresh_tokens.mint(USER_A, 'ua', '1.2.3.4')
    rt_b, _ = refresh_tokens.mint(USER_B, 'ua', '1.2.3.4')
    bearer_a = gh._mint_jwt('github:111', 'usera', 'github', 'github:111')

    logout = client.post(
        '/api/v1/auth/logout', headers={'Authorization': f'Bearer {bearer_a}'}
    )
    assert logout.status_code == 204

    # A's token is revoked …
    resp_a = client.post('/auth/github/refresh', json={'refresh_token': rt_a})
    assert resp_a.status_code == 401
    # … B's token is untouched.
    resp_b = client.post('/auth/github/refresh', json={'refresh_token': rt_b})
    assert resp_b.status_code == 200
