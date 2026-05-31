"""Endpoint tests for `openhands.server.routes.presence` (PRD §3.4).

`POST`/`GET /api/v1/presence/heartbeat` exercised through FastAPI's `TestClient`
with `get_user_auth` monkeypatched on the router module and a per-test
`PresenceStore` (fake clock) swapped in.

Covers:
1. POST heartbeat → 200 {ok, present:true}; a subsequent GET reads present:true.
2. GET with no prior heartbeat → 200 {open:false} (default-to-async).
3. GET after the TTL elapses → {open:false} (stale decays to unknown).
4. Missing JWT → 401 (both verbs).
5. No user identity → 401.
6. Body `user_id` rejected → 400 (AUTHZ: identity is the JWT sub only).
7. ISOLATION: user B's GET never sees user A's heartbeat presence.
8. Conversation scoping: a tagged beat is present for its conv, absent elsewhere.
9. GET response carries the `open`/`present` synonyms the oracle driver reads.
"""
from __future__ import annotations

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('pydantic')

from fastapi import FastAPI, HTTPException, status  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.presence.store import PresenceStore  # noqa: E402
from openhands.server.routes import presence as prouter  # noqa: E402
from openhands.server.routes.presence import presence_router  # noqa: E402


class _FakeClock:
    def __init__(self) -> None:
        self.t = 1000.0

    def __call__(self) -> float:
        return self.t

    def advance(self, dt: float) -> None:
        self.t += dt


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    *,
    store: PresenceStore,
    user_id: str | None = 'alice',
    raise_on_auth: bool = False,
) -> TestClient:
    async def _fake_get_user_auth(request):  # noqa: ARG001
        if raise_on_auth:
            raise HTTPException(status.HTTP_401_UNAUTHORIZED, 'bad token')
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(prouter, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.setattr(prouter, 'get_presence_store', lambda: store)

    app = FastAPI()
    app.include_router(presence_router)
    return TestClient(app)


def test_post_then_get_is_present(monkeypatch: pytest.MonkeyPatch) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    client = _make_client(monkeypatch, store=store)

    post = client.post('/api/v1/presence/heartbeat', json={'conversation_id': 'c1'})
    assert post.status_code == 200
    assert post.json() == {'ok': True, 'present': True, 'conversation_id': 'c1'}

    get = client.get('/api/v1/presence/heartbeat', params={'conversation_id': 'c1'})
    assert get.status_code == 200
    body = get.json()
    assert body['open'] is True and body['present'] is True


def test_get_without_heartbeat_is_async_default(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    client = _make_client(monkeypatch, store=store)
    get = client.get('/api/v1/presence/heartbeat', params={'conversation_id': 'c1'})
    assert get.status_code == 200
    assert get.json()['open'] is False


def test_get_after_ttl_decays(monkeypatch: pytest.MonkeyPatch) -> None:
    clock = _FakeClock()
    store = PresenceStore(ttl=60.0, clock=clock)
    client = _make_client(monkeypatch, store=store)
    client.post('/api/v1/presence/heartbeat', json={'conversation_id': 'c1'})
    clock.advance(61.0)
    get = client.get('/api/v1/presence/heartbeat', params={'conversation_id': 'c1'})
    assert get.json()['open'] is False


def test_post_missing_jwt_is_401(monkeypatch: pytest.MonkeyPatch) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    client = _make_client(monkeypatch, store=store, raise_on_auth=True)
    resp = client.post('/api/v1/presence/heartbeat', json={})
    assert resp.status_code == 401


def test_get_missing_jwt_is_401(monkeypatch: pytest.MonkeyPatch) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    client = _make_client(monkeypatch, store=store, raise_on_auth=True)
    resp = client.get('/api/v1/presence/heartbeat')
    assert resp.status_code == 401


def test_no_user_identity_is_401(monkeypatch: pytest.MonkeyPatch) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    client = _make_client(monkeypatch, store=store, user_id=None)
    resp = client.post('/api/v1/presence/heartbeat', json={})
    assert resp.status_code == 401


def test_body_user_id_is_rejected_400(monkeypatch: pytest.MonkeyPatch) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    client = _make_client(monkeypatch, store=store)
    resp = client.post(
        '/api/v1/presence/heartbeat',
        json={'conversation_id': 'c1', 'user_id': 'someone-else'},
    )
    assert resp.status_code == 400
    # And nothing was recorded for the spoofed identity.
    assert store.is_present('someone-else', 'c1') is False


def test_isolation_user_b_never_sees_user_a_presence(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    # Alice beats.
    alice = _make_client(monkeypatch, store=store, user_id='alice')
    alice.post('/api/v1/presence/heartbeat', json={'conversation_id': 'c1'})
    # Bob (different JWT sub) reads the SAME conversation id — must be absent.
    bob = _make_client(monkeypatch, store=store, user_id='bob')
    get = bob.get('/api/v1/presence/heartbeat', params={'conversation_id': 'c1'})
    assert get.json()['open'] is False


def test_conversation_scoping(monkeypatch: pytest.MonkeyPatch) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    client = _make_client(monkeypatch, store=store)
    client.post('/api/v1/presence/heartbeat', json={'conversation_id': 'c1'})
    present = client.get(
        '/api/v1/presence/heartbeat', params={'conversation_id': 'c1'}
    )
    absent = client.get(
        '/api/v1/presence/heartbeat', params={'conversation_id': 'c2'}
    )
    assert present.json()['open'] is True
    assert absent.json()['open'] is False


def test_get_carries_open_and_present_synonyms(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    store = PresenceStore(ttl=60.0, clock=_FakeClock())
    client = _make_client(monkeypatch, store=store)
    body = client.get('/api/v1/presence/heartbeat').json()
    # Driver reads `.open // .present // false` — both keys must exist.
    assert 'open' in body and 'present' in body
    assert body['open'] == body['present']
    assert 'ttl_seconds' in body
