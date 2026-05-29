"""Tests for the user-facing Request-an-MCP route (PRD §6.1–§6.2 / tracker T11).

Mounts only `user_router` on a throwaway FastAPI app and monkeypatches
`get_user_auth` on the router module so the tests bypass JWT validation. The
storage layer hits a real (tmp_path) SQLite file.

Headline coverage (T11 acceptance): a `new` row is inserted on submit, and the
per-user rate limit returns 429 once the daily cap is reached.
"""
from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_requests import routes_user, storage
from openhands.server.mcp_requests.config import RATE_LIMIT_ENV


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(routes_user, 'get_user_auth', _fake_get_user_auth)


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(routes_user.user_router)
    return app


_PAYLOAD = {
    'mcp_name': 'Linear',
    'source_info': 'https://linear.app — official remote MCP',
    'transport_hint': 'remote',
    'reason': 'track issues from the agent',
}


@pytest.fixture
def client_alice(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
) -> TestClient:
    _patch_auth(monkeypatch, 'alice')
    return TestClient(_make_app())


@pytest.fixture
def anon_client(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
) -> TestClient:
    _patch_auth(monkeypatch, None)
    return TestClient(_make_app())


# ─── Insert (happy path) ─────────────────────────────────────────────────────


def test_submit_inserts_new_row(client_alice: TestClient) -> None:
    resp = client_alice.post('/api/users/me/mcp_requests', json=_PAYLOAD)
    assert resp.status_code == 201
    body = resp.json()
    assert body['mcp_name'] == 'Linear'
    assert body['source_info'].startswith('https://linear.app')
    assert body['transport_hint'] == 'remote'
    assert body['reason'] == 'track issues from the agent'
    # PRD §6.2 — insert always lands as `new`; admin-only fields are unset.
    assert body['status'] == 'new'
    assert body['user_safe_id'] == 'alice'
    assert body['reviewed_at'] is None
    assert body['admin_note'] is None
    assert isinstance(body['id'], str) and body['id']


def test_submit_persists_to_store(client_alice: TestClient) -> None:
    resp = client_alice.post('/api/users/me/mcp_requests', json=_PAYLOAD)
    rid = resp.json()['id']
    factory = storage.get_session_factory()
    with factory() as session:
        row = storage.get_request(session, request_id=rid)
    assert row is not None
    assert row['user_safe_id'] == 'alice'
    assert row['status'] == 'new'


def test_submit_minimal_required_fields_only(client_alice: TestClient) -> None:
    resp = client_alice.post(
        '/api/users/me/mcp_requests',
        json={'mcp_name': 'Figma', 'source_info': 'npm: figma-mcp'},
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body['transport_hint'] is None
    assert body['reason'] is None
    assert body['raw_entry_json'] is None


# ─── Validation ──────────────────────────────────────────────────────────────


def test_submit_requires_auth(anon_client: TestClient) -> None:
    resp = anon_client.post('/api/users/me/mcp_requests', json=_PAYLOAD)
    assert resp.status_code == 401


def test_submit_missing_required_field_is_422(client_alice: TestClient) -> None:
    resp = client_alice.post(
        '/api/users/me/mcp_requests',
        json={'mcp_name': 'NoSource'},  # source_info missing
    )
    assert resp.status_code == 422


def test_submit_empty_name_is_422(client_alice: TestClient) -> None:
    resp = client_alice.post(
        '/api/users/me/mcp_requests',
        json={'mcp_name': '', 'source_info': 'somewhere'},
    )
    assert resp.status_code == 422


def test_submit_bad_transport_hint_is_422(client_alice: TestClient) -> None:
    resp = client_alice.post(
        '/api/users/me/mcp_requests',
        json={'mcp_name': 'X', 'source_info': 'y', 'transport_hint': 'carrier-pigeon'},
    )
    assert resp.status_code == 422


# ─── Rate limit ──────────────────────────────────────────────────────────────


def test_rate_limit_rejects_after_cap(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(RATE_LIMIT_ENV, '3')
    _patch_auth(monkeypatch, 'alice')
    client = TestClient(_make_app())

    for _ in range(3):
        ok = client.post('/api/users/me/mcp_requests', json=_PAYLOAD)
        assert ok.status_code == 201

    blocked = client.post('/api/users/me/mcp_requests', json=_PAYLOAD)
    assert blocked.status_code == 429
    assert 'rate limit' in blocked.json()['detail'].lower()


def test_rate_limit_is_per_user(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(RATE_LIMIT_ENV, '1')

    _patch_auth(monkeypatch, 'alice')
    alice = TestClient(_make_app())
    assert alice.post('/api/users/me/mcp_requests', json=_PAYLOAD).status_code == 201
    assert alice.post('/api/users/me/mcp_requests', json=_PAYLOAD).status_code == 429

    # Bob has his own quota — alice's rows must not count against him.
    _patch_auth(monkeypatch, 'bob')
    bob = TestClient(_make_app())
    assert bob.post('/api/users/me/mcp_requests', json=_PAYLOAD).status_code == 201
