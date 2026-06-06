"""OH-JWT mint bridge — the §7 #2 / T2 contract (Remote Autopilot Launch PRD).

PRD: `pockethands/.ralph/prd.md` (Remote Autopilot Launch) §3.1 Option A / D1
(mint a short-TTL `sub: github:<id>` loop credential for the BOUND user only,
capped ≤24h, `503 mint_unavailable` when the machinery is absent) and §7
security checklist #2 ("Minted OH JWT: bound user only, short TTL, never
returned/logged/persisted").

Two layers:

  Primitive (`loop_oh_jwt.mint_loop_oh_jwt`):
    1. The token carries the BOUND `sub` ONLY — no smuggled identity, and a
       different bound user mints a different `sub`.
    2. TTL is hard-capped at 24h (default = cap; over-cap clamped; a tight TTL
       is honoured; a non-positive TTL is clamped to a valid window).
    3. Mint-unavailable → `LoopJwtMintUnavailable` (no secret, or a non-canonical
       / forged user id never reaches `jwt.encode`).
    4. The token verifies through the SAME secret + HS256 + canonical-`sub` shape
       the loop's `GitHubOAuthUserAuth.get_instance` verifier requires — i.e. it
       is a usable OH credential, not a look-alike.

  Endpoint (`POST /api/v1/notify/launch` via the REAL `_launch_loop`):
    5. Signing machinery absent → `503 mint_unavailable` (never a 5xx, never a
       silent 501-as-if-fine).
    6. The minted token NEVER appears in the response body or the logs.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

import jwt  # noqa: E402
from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.push import loop_oh_jwt  # noqa: E402
from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.loop_oh_jwt import (  # noqa: E402
    LOOP_JWT_MAX_TTL_SECONDS,
    LoopJwtMintUnavailable,
    mint_loop_oh_jwt,
)
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)

_SECRET = 'd' * 64


# ==========================================================================
# 1. The token carries the BOUND `sub` ONLY (§7 #2 / §3.4 invariant 2)
# ==========================================================================


def test_token_carries_bound_sub_only(monkeypatch):
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    token = mint_loop_oh_jwt('github:42229769')
    payload = jwt.decode(token, _SECRET, algorithms=['HS256'])

    # The sub is EXACTLY the bound user — nothing else.
    assert payload['sub'] == 'github:42229769'
    # No identity field beyond `sub` is present — the token cannot carry a
    # second/foreign identity (claims are exactly sub/scope/iat/exp).
    assert set(payload) == {'sub', 'scope', 'iat', 'exp'}
    assert payload['scope'] == 'ralph-loop'


def test_different_users_get_different_subs(monkeypatch):
    """Per-user isolation AT THE MINT: each bound user mints its OWN sub — one
    launch can never produce a token for another user (PRD §3.4 invariant 2)."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    a = jwt.decode(mint_loop_oh_jwt('github:1'), _SECRET, algorithms=['HS256'])
    b = jwt.decode(mint_loop_oh_jwt('gitlab:2'), _SECRET, algorithms=['HS256'])
    assert a['sub'] == 'github:1'
    assert b['sub'] == 'gitlab:2'


# ==========================================================================
# 2. TTL is hard-capped at 24h (PRD §3.1 D1)
# ==========================================================================


def _ttl(token: str) -> int:
    p = jwt.decode(token, _SECRET, algorithms=['HS256'])
    return p['exp'] - p['iat']


def test_default_ttl_is_the_24h_cap(monkeypatch):
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    assert _ttl(mint_loop_oh_jwt('github:1')) == LOOP_JWT_MAX_TTL_SECONDS
    assert LOOP_JWT_MAX_TTL_SECONDS == 24 * 60 * 60


def test_over_cap_ttl_is_clamped_to_24h(monkeypatch):
    """A caller asking for more than 24h is CLAMPED, not honoured — a leaked
    launch can never mint a long-lived credential."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    token = mint_loop_oh_jwt('github:1', ttl_seconds=30 * 24 * 60 * 60)
    assert _ttl(token) == LOOP_JWT_MAX_TTL_SECONDS


def test_tight_ttl_is_honoured(monkeypatch):
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    assert _ttl(mint_loop_oh_jwt('github:1', ttl_seconds=60)) == 60


@pytest.mark.parametrize('bad_ttl', [0, -5])
def test_non_positive_ttl_clamped_to_valid_window(monkeypatch, bad_ttl):
    """A non-positive TTL never mints an already-expired token; it clamps up to
    a minimal valid window (≥1s, still ≤ cap)."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    ttl = _ttl(mint_loop_oh_jwt('github:1', ttl_seconds=bad_ttl))
    assert 1 <= ttl <= LOOP_JWT_MAX_TTL_SECONDS


# ==========================================================================
# 3. Mint-unavailable → LoopJwtMintUnavailable (PRD §3.1 D1)
# ==========================================================================


def test_no_secret_raises_mint_unavailable(monkeypatch):
    monkeypatch.delenv('OPENHANDS_JWT_SECRET', raising=False)
    with pytest.raises(LoopJwtMintUnavailable):
        mint_loop_oh_jwt('github:1')


def test_empty_secret_raises_mint_unavailable(monkeypatch):
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', '')
    with pytest.raises(LoopJwtMintUnavailable):
        mint_loop_oh_jwt('github:1')


@pytest.mark.parametrize(
    'bad_id',
    ['', 'github:', 'github:../etc', 'gitlab:abc', 'nope:1', 'github:1\n', None],
)
def test_non_canonical_user_id_never_minted(monkeypatch, bad_id):
    """A forged / traversal / non-canonical bound id is rejected BEFORE
    `jwt.encode` — it can never become a token (mirrors the get_instance
    sub-guard). Surfaced as mint-unavailable, never a silent token."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    with pytest.raises(LoopJwtMintUnavailable):
        mint_loop_oh_jwt(bad_id)  # type: ignore[arg-type]


# ==========================================================================
# 4. The token is a usable OH credential (same verifier shape as the loop)
# ==========================================================================


def test_token_verifies_with_loop_verifier_shape(monkeypatch):
    """The minted token decodes with the SAME secret + HS256 the loop's
    `GitHubOAuthUserAuth.get_instance` uses, and its `sub` matches the canonical
    shape that verifier enforces — so the spawned loop authenticates exactly
    like an app-launched loop. (We assert the verifier's essential checks here
    rather than import the heavy auth module, which isn't importable in the
    overlay unit-test venv.)"""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    token = mint_loop_oh_jwt('github:42229769')

    # Wrong secret / wrong alg must NOT verify (it's really signed, not a stub).
    with pytest.raises(jwt.InvalidTokenError):
        jwt.decode(token, 'e' * 64, algorithms=['HS256'])

    payload = jwt.decode(token, _SECRET, algorithms=['HS256'])
    assert loop_oh_jwt._CANONICAL_SUB_RE.match(payload['sub'])


# ==========================================================================
# Endpoint layer — REAL `_launch_loop` through POST /api/v1/notify/launch
# ==========================================================================


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'loop-oh-jwt.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str) -> None:
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=f'key-{user_id}',
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='MacBook',
                created_at=now,
                revoked_at=None,
            )
        )


def _make_client(monkeypatch, session_factory, user_id: str) -> TestClient:
    notify_routes._reset_rate_limit_state()

    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(notify_routes.notify_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


def _launch(client: TestClient, secret: str, **body) -> Any:
    return client.post(
        '/api/v1/notify/launch',
        json=body,
        headers={'Authorization': f'Bearer {secret}'},
    )


def test_launch_mint_unavailable_is_503(tmp_path, monkeypatch):
    """No signing secret → a valid authed launch gets a clean
    `503 mint_unavailable` (PRD §3.1 D1: never degrade silently, never a 5xx)."""
    monkeypatch.delenv('OPENHANDS_JWT_SECRET', raising=False)
    # Allow-list the bound identity so the `ralph:start` gate (§7 #4) passes and
    # the request reaches the mint — where the absent secret is the 503 cause.
    # (`github:42229769` sanitises to `github-42229769` for allow-list matching.)
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'github-42229769')
    session_factory = _make_session_factory(tmp_path)
    # Canonical numeric id so the ONLY reason for 503 is the absent secret (a
    # non-canonical id would 503 for a different reason — see the primitive test).
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, 'github:42229769')

    resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    assert resp.status_code == 503
    assert resp.json()['detail'] == 'mint_unavailable'


def test_minted_token_never_in_response_body_or_logs(
    tmp_path, monkeypatch, caplog
):
    """The minted OH JWT is held in-process only — it NEVER appears in the
    response body or the logs (PRD §7 #2 / D1). We spy on the mint to learn the
    exact token, then assert it leaks nowhere."""
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', _SECRET)
    # Allow-list the bound identity so the `ralph:start` gate (§7 #4) passes and
    # the request reaches the (spied) mint.
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'github-42229769')
    minted: list[str] = []

    def _spy(user_id, **kw):
        tok = mint_loop_oh_jwt(user_id, **kw)
        minted.append(tok)
        return tok

    monkeypatch.setattr(notify_routes, 'mint_loop_oh_jwt', _spy)

    # T3: the spawn is wired. Stub it with a recording fake so the request reaches
    # a real 202 WITHOUT a supervisor — and assert the minted token it RECEIVES is
    # never echoed back into the response or logged. The supervisor's status dict
    # (modelled here) never carries the JWT.
    received: list[str] = []

    async def _fake_spawn(*, oh_jwt, **kwargs):  # noqa: ARG001
        received.append(oh_jwt)
        return {'loop_id': 'loop-rec', 'status': 'running'}

    monkeypatch.setattr(notify_routes, '_spawn_launch_loop', _fake_spawn)

    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:42229769', 'gck_launchaaaa')
    client = _make_client(monkeypatch, session_factory, 'github:42229769')

    with caplog.at_level(0):  # capture everything, all loggers
        resp = _launch(client, 'gck_launchaaaa', message='build me a thing')

    # Mint happened (so this assertion is meaningful) and the minted token was
    # threaded into the spawn — then a clean 202 surfaced.
    assert len(minted) == 1 and minted[0]
    assert received == [minted[0]]  # the spawn got exactly the minted token
    assert resp.status_code == 202

    token = minted[0]
    assert token not in resp.text  # never returned to the caller
    for record in caplog.records:
        assert token not in record.getMessage()  # never logged
