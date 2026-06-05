"""Tests for ``GET /api/billing/me/entitlements`` — the current-plan reflection
endpoint (Commercial Launch PRD §4 T-C2).

Covers the acceptance line "server test (auth required; returns caller's tier
only)": auth is required (401 anon / 400 path-unsafe), a user with no row reads
as Free (PRD §5 rule 6), a stored Pro row is reflected with §0 limits, and one
user's plan never leaks into another's response (PRD §5 rule 4 isolation). The
Stripe identity is asserted absent from the wire shape (PRD §5 rule 3).
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.billing import tier_routes, tier_store


def _seed(user_safe_id: str, **kwargs: object) -> None:
    factory = tier_store.get_session_factory()
    with factory() as s:
        tier_store.set_tier(s, user_safe_id=user_safe_id, **kwargs)  # type: ignore[arg-type]


def _client_as(monkeypatch: pytest.MonkeyPatch, *, user: str | None) -> TestClient:
    """FastAPI test client where `_require_user_safe_id` resolves to `user`."""
    class _Auth:
        async def get_user_id(self) -> str | None:
            return user

    async def _fake_get_user_auth(request):  # noqa: ANN001
        return _Auth()

    monkeypatch.setattr(tier_routes, 'get_user_auth', _fake_get_user_auth)
    app = FastAPI()
    app.include_router(tier_routes.tier_router)
    return TestClient(app)


def test_default_user_reflects_free(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # No row seeded → synthesized Free/active (PRD §5 rule 6).
    client = _client_as(monkeypatch, user='alice')
    r = client.get('/api/billing/me/entitlements')
    assert r.status_code == 200
    body = r.json()
    assert body['tier'] == 'free'
    assert body['label'] == 'Free'
    assert body['status'] == 'active'
    assert body['price_monthly_usd'] == 0
    assert body['current_period_end'] is None
    # §0 Free limits, sourced from config.
    limits = body['limits']
    assert limits['storage_gb'] == 1
    assert limits['idle_hibernate_minutes'] == 10
    assert limits['history_days'] == 30
    assert limits['concurrent_loops'] == 1
    assert limits['private_mcps'] is False
    assert limits['always_warm'] is False
    assert limits['unlimited_history'] is False


def test_stored_pro_row_is_reflected(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    period_end = datetime(2026, 12, 31, tzinfo=timezone.utc)
    _seed(
        'bob',
        tier='pro',
        status='active',
        current_period_end=period_end,
        stripe_customer_id='cus_123',
        stripe_subscription_id='sub_456',
    )
    client = _client_as(monkeypatch, user='bob')
    r = client.get('/api/billing/me/entitlements')
    assert r.status_code == 200
    body = r.json()
    assert body['tier'] == 'pro'
    assert body['label'] == 'Pro'
    assert body['status'] == 'active'
    assert body['price_monthly_usd'] == 9
    assert body['price_yearly_usd'] == 90
    assert body['current_period_end'].startswith('2026-12-31')
    limits = body['limits']
    assert limits['storage_gb'] == 10
    assert limits['idle_hibernate_minutes'] == 30
    assert limits['history_days'] is None
    assert limits['concurrent_loops'] == 3
    assert limits['private_mcps'] is True
    assert limits['unlimited_history'] is True
    # PRD §5 rule 3 — the Stripe identity must never reach the app.
    assert 'stripe_customer_id' not in body
    assert 'stripe_subscription_id' not in body


def test_power_tier_is_always_warm(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _seed('pat', tier='power', status='active')
    client = _client_as(monkeypatch, user='pat')
    body = client.get('/api/billing/me/entitlements').json()
    assert body['tier'] == 'power'
    limits = body['limits']
    assert limits['idle_hibernate_minutes'] is None
    assert limits['always_warm'] is True
    assert limits['concurrent_loops'] == 10


def test_caller_never_sees_another_users_plan(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _seed('payer', tier='power', status='active')
    # carol has no row of her own — must read Free, never payer's Power.
    client = _client_as(monkeypatch, user='carol')
    body = client.get('/api/billing/me/entitlements').json()
    assert body['tier'] == 'free'
    assert body['limits']['concurrent_loops'] == 1


def test_past_due_status_is_reflected(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _seed('dan', tier='pro', status='past_due')
    client = _client_as(monkeypatch, user='dan')
    body = client.get('/api/billing/me/entitlements').json()
    assert body['tier'] == 'pro'
    assert body['status'] == 'past_due'


def test_anonymous_caller_gets_401(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _client_as(monkeypatch, user=None)
    r = client.get('/api/billing/me/entitlements')
    assert r.status_code == 401


def test_path_unsafe_user_id_gets_400(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _client_as(monkeypatch, user='-leading-dash-bad')
    r = client.get('/api/billing/me/entitlements')
    assert r.status_code == 400
