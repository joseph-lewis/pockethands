"""Tests for `GET /api/users/me/entitlements` — per-user isolation (PRD §9.5)."""
from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.billing import routes_user, storage
from openhands.server.billing.models import (
    ENTITLEMENT_COMMUNITY_SUBMIT,
    SOURCE_STRIPE,
)


def _seed(user_safe_id: str) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        storage.upsert_entitlement(
            s,
            user_safe_id=user_safe_id,
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=None,
        )


def _client_as(monkeypatch: pytest.MonkeyPatch, *, user: str | None) -> TestClient:
    """Build a FastAPI test client where `_require_user_safe_id` returns `user`."""
    class _Auth:
        async def get_user_id(self) -> str | None:
            return user

    async def _fake_get_user_auth(request):  # noqa: ANN001
        return _Auth()

    monkeypatch.setattr(routes_user, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(routes_user.user_router)
    return TestClient(app)


def test_list_only_returns_caller_rows(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _seed('alice')
    _seed('bob')

    client = _client_as(monkeypatch, user='alice')
    r = client.get('/api/users/me/entitlements')
    assert r.status_code == 200
    body = r.json()
    assert len(body['entitlements']) == 1
    assert body['entitlements'][0]['name'] == ENTITLEMENT_COMMUNITY_SUBMIT
    # Bob's row must NOT leak into alice's response.
    names_seen = {e.get('name') for e in body['entitlements']}
    assert 'bob' not in names_seen


def test_list_for_user_with_no_rows_is_empty(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _seed('alice')
    client = _client_as(monkeypatch, user='carol')
    r = client.get('/api/users/me/entitlements')
    assert r.status_code == 200
    assert r.json() == {'entitlements': []}


def test_anonymous_caller_gets_401(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _client_as(monkeypatch, user=None)
    r = client.get('/api/users/me/entitlements')
    assert r.status_code == 401


def test_path_unsafe_user_id_gets_400(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _client_as(monkeypatch, user='-leading-dash-bad')
    r = client.get('/api/users/me/entitlements')
    assert r.status_code == 400
