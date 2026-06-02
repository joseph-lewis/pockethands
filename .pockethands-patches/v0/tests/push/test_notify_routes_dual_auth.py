"""Tests for the dual-auth dependency `notify_routes._require_notify_user`.

PRD: `.ralph/prd.md` §3.3 (the Notify-settings endpoints "accept EITHER a
`gck_` Bearer key OR a JWT (add a small dual-auth dependency
`_require_notify_user` that tries the `gck_` key first, then falls back to
`get_user_auth`; both resolve to a `user_id`)") + §0.4 (per-user isolation —
a client never supplies a `user_id`; `extra="forbid"` blocks a smuggled id).

T-S2 delivers ONLY the dependency, so these tests mount it on a minimal,
test-local FastAPI route with an `extra="forbid"` body and exercise the four
invariants the tracker calls for:

1. **gck path** — a valid `gck_` Bearer key resolves to its bound `user_id`.
2. **JWT path** — no key, a valid JWT identity resolves to that `user_id`.
3. **neither → 401** — no key and no JWT identity is rejected with 401.
4. **forged user_id → 422** — a body smuggling a `user_id` is rejected by the
   route's `extra="forbid"` schema (422) before the handler runs, proving the
   dependency composes correctly with the isolation contract every real Notify
   endpoint (T-S4) will use.

Plus two edge cases that pin the "try gck FIRST, do not fall through on a bad
key" semantics documented on the dependency:
- a revoked `gck_` key → 401 (not a silent fall-through to the JWT path), and
- a precedence check: when BOTH a valid `gck_` key and a JWT identity are
  present, the key wins (the CLI path is taken).

Mirrors the fixtures in `test_notify_routes_isolation.py`: a real SQLite-backed
session factory (so minted keys round-trip across the sessions the dependency
opens via `asyncio.to_thread`) and a swappable fake `get_user_auth`.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import Depends, FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from pydantic import BaseModel, ConfigDict  # noqa: E402

from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)


# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


class _EchoBody(BaseModel):
    """A minimal `extra="forbid"` body — the same isolation contract every
    real Notify-settings endpoint (T-S4) will carry, so a smuggled `user_id`
    is a 422 before the handler runs."""

    model_config = ConfigDict(extra="forbid")

    note: str = ""


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-dual-auth.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, plaintext: str,
              revoked: bool = False) -> None:
    """Insert an AgentApiKey bound to `user_id` (optionally pre-revoked)."""
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=f'key-{user_id}',
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label='MacBook',
                created_at=now,
                revoked_at=now if revoked else None,
            )
        )


def _make_client(monkeypatch, session_factory, current_user: dict) -> TestClient:
    """Mount a test-local route guarded by `_require_notify_user`.

    `current_user['id']` is read at request time by the fake `get_user_auth`,
    so flipping it swaps the JWT identity between calls; setting it to None
    models "no JWT identity present".
    """
    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(current_user['id'])

    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()

    @app.post('/probe')
    async def _probe(  # noqa: ANN202 — test-local route
        body: _EchoBody,
        user_id: str = Depends(notify_routes._require_notify_user),
    ) -> dict:
        return {'user_id': user_id, 'note': body.note}

    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


# --------------------------------------------------------------------------
# 1. gck path — a valid key resolves to its bound user_id
# --------------------------------------------------------------------------


def test_gck_key_resolves_to_bound_user(tmp_path, monkeypatch):
    """A valid `gck_` Bearer key → its bound user_id, even with NO JWT identity
    available (the CLI path)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:111', 'gck_validkeyaaa')
    # No JWT identity present — proves the key alone is sufficient.
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.post(
        '/probe',
        headers={'Authorization': 'Bearer gck_validkeyaaa'},
        json={'note': 'hi'},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json() == {'user_id': 'github:111', 'note': 'hi'}


# --------------------------------------------------------------------------
# 2. JWT path — no key, a JWT identity resolves to that user_id
# --------------------------------------------------------------------------


def test_jwt_identity_resolves_when_no_key(tmp_path, monkeypatch):
    """No Authorization key → fall back to the JWT, resolving to that id."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:222'})

    resp = client.post('/probe', json={'note': 'app'})
    assert resp.status_code == 200, resp.text
    assert resp.json() == {'user_id': 'github:222', 'note': 'app'}


def test_non_gck_bearer_falls_through_to_jwt(tmp_path, monkeypatch):
    """A Bearer token that is NOT a `gck_` key is treated as the JWT path —
    `get_user_auth` (which reads the real JWT) decides, not the key store."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:333'})

    resp = client.post(
        '/probe',
        headers={'Authorization': 'Bearer some.jwt.token'},
        json={'note': 'jwt-bearer'},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()['user_id'] == 'github:333'


# --------------------------------------------------------------------------
# 3. neither → 401
# --------------------------------------------------------------------------


def test_no_key_and_no_jwt_is_401(tmp_path, monkeypatch):
    """No `gck_` key AND no JWT identity → 401."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.post('/probe', json={'note': 'x'})
    assert resp.status_code == 401


# --------------------------------------------------------------------------
# 4. forged user_id → 422 (extra="forbid" composes with the dependency)
# --------------------------------------------------------------------------


def test_body_cannot_smuggle_user_id_is_422(tmp_path, monkeypatch):
    """A `user_id` body field is rejected (422) before the handler runs — the
    dependency never reads a body-supplied id (PRD §0.4)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:111', 'gck_validkeyaaa')
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.post(
        '/probe',
        headers={'Authorization': 'Bearer gck_validkeyaaa'},
        json={'note': 'hi', 'user_id': 'victim'},
    )
    assert resp.status_code == 422


# --------------------------------------------------------------------------
# Edge cases — "try gck FIRST, do not fall through on a bad key" + precedence
# --------------------------------------------------------------------------


def test_revoked_gck_key_is_401_not_jwt_fallthrough(tmp_path, monkeypatch):
    """A presented-but-revoked `gck_` key is a failed CLI auth → 401; it does
    NOT silently fall through to a (here valid) JWT identity."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:111', 'gck_revokedkey', revoked=True)
    # A JWT identity IS available — but the bad key must still 401.
    client = _make_client(monkeypatch, session_factory, {'id': 'github:999'})

    resp = client.post(
        '/probe',
        headers={'Authorization': 'Bearer gck_revokedkey'},
        json={'note': 'x'},
    )
    assert resp.status_code == 401


def test_unknown_gck_key_is_401(tmp_path, monkeypatch):
    """An unknown `gck_` key → 401 (no fall-through, no leak of why)."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:999'})

    resp = client.post(
        '/probe',
        headers={'Authorization': 'Bearer gck_does_not_exist'},
        json={'note': 'x'},
    )
    assert resp.status_code == 401


def test_gck_key_wins_over_jwt_when_both_present(tmp_path, monkeypatch):
    """When a valid `gck_` key AND a JWT identity are both present, the key
    path wins (CLI precedence) — the resolved id is the key's bound user."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:key-user', 'gck_validkeyaaa')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:jwt-user'})

    resp = client.post(
        '/probe',
        headers={'Authorization': 'Bearer gck_validkeyaaa'},
        json={'note': 'x'},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()['user_id'] == 'github:key-user'


def test_two_keys_two_users_resolve_independently(tmp_path, monkeypatch):
    """Two different `gck_` keys resolve to their OWN bound users — no
    cross-user bleed through the dependency (PRD §0.4 isolation)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'user-a', 'gck_keyaaaaaa')
    _seed_key(session_factory, 'user-b', 'gck_keybbbbbb')
    client = _make_client(monkeypatch, session_factory, {'id': None})

    a = client.post(
        '/probe', headers={'Authorization': 'Bearer gck_keyaaaaaa'},
        json={'note': 'a'},
    )
    b = client.post(
        '/probe', headers={'Authorization': 'Bearer gck_keybbbbbb'},
        json={'note': 'b'},
    )
    assert a.json()['user_id'] == 'user-a'
    assert b.json()['user_id'] == 'user-b'
