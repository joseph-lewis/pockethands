"""Tests for `POST /api/v1/admin/entitlements/{user_safe_id}` (PRD §9.6)."""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.billing import routes_admin, storage
from openhands.server.billing.config import ADMIN_IDS_ENV
from openhands.server.billing.models import (
    ENTITLEMENT_COMMUNITY_SUBMIT,
    SOURCE_STRIPE,
)


def _client_as(monkeypatch: pytest.MonkeyPatch, *, user: str | None) -> TestClient:
    class _Auth:
        async def get_user_id(self) -> str | None:
            return user

    async def _fake_get_user_auth(request):  # noqa: ANN001
        return _Auth()

    monkeypatch.setattr(routes_admin, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(routes_admin.admin_router)
    return TestClient(app)


def test_anonymous_caller_blocked_401(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    client = _client_as(monkeypatch, user=None)
    r = client.post(
        '/api/v1/admin/entitlements/alice',
        json={
            'entitlement': ENTITLEMENT_COMMUNITY_SUBMIT,
            'action': 'grant',
            'reason': 'support-case',
        },
    )
    assert r.status_code == 401


def test_non_admin_caller_blocked_403(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    client = _client_as(monkeypatch, user='alice')
    r = client.post(
        '/api/v1/admin/entitlements/bob',
        json={
            'entitlement': ENTITLEMENT_COMMUNITY_SUBMIT,
            'action': 'grant',
            'reason': 'rogue-grant',
        },
    )
    assert r.status_code == 403


def test_admin_can_grant_entitlement(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    client = _client_as(monkeypatch, user='joseph-lewis')
    r = client.post(
        '/api/v1/admin/entitlements/alice',
        json={
            'entitlement': ENTITLEMENT_COMMUNITY_SUBMIT,
            'action': 'grant',
            'reason': 'comp-early-tester',
        },
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert body['name'] == ENTITLEMENT_COMMUNITY_SUBMIT
    assert body['source'] == 'admin'
    assert storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)


def test_admin_can_grant_with_expiry(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    client = _client_as(monkeypatch, user='joseph-lewis')
    expiry = (datetime.now(timezone.utc) + timedelta(days=14)).isoformat()
    r = client.post(
        '/api/v1/admin/entitlements/alice',
        json={
            'entitlement': ENTITLEMENT_COMMUNITY_SUBMIT,
            'action': 'grant',
            'expires_at': expiry,
            'reason': '14-day trial',
        },
    )
    assert r.status_code == 200
    assert r.json()['expires_at'] is not None


def test_admin_can_revoke_entitlement(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Seed via Stripe path.
    factory = storage.get_session_factory()
    with factory() as s:
        storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=None,
        )
    assert storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)

    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    client = _client_as(monkeypatch, user='joseph-lewis')
    r = client.post(
        '/api/v1/admin/entitlements/alice',
        json={
            'entitlement': ENTITLEMENT_COMMUNITY_SUBMIT,
            'action': 'revoke',
            'reason': 'fraud detected',
        },
    )
    assert r.status_code == 200, r.text
    import time as _t
    _t.sleep(0.01)
    assert not storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)


def test_admin_revoke_unknown_returns_404(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    client = _client_as(monkeypatch, user='joseph-lewis')
    r = client.post(
        '/api/v1/admin/entitlements/nobody',
        json={
            'entitlement': ENTITLEMENT_COMMUNITY_SUBMIT,
            'action': 'revoke',
            'reason': 'cleanup',
        },
    )
    assert r.status_code == 404


def test_admin_path_unsafe_target_rejected_400(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    client = _client_as(monkeypatch, user='joseph-lewis')
    # Slashes prevent the path matching at all in FastAPI, but a leading dash
    # makes it past the path matcher and into the sanitiser.
    r = client.post(
        '/api/v1/admin/entitlements/-bad',
        json={
            'entitlement': ENTITLEMENT_COMMUNITY_SUBMIT,
            'action': 'grant',
            'reason': 'test',
        },
    )
    assert r.status_code == 400
