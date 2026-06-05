"""Tests for the Stripe Checkout + Customer Portal session routes
(Commercial Launch PRD §4 T-C3).

Covers the acceptance line "unit tests with a mocked Stripe client (correct
Price id per tier/cycle; success/cancel URLs set; no secret leakage)":
  * the right env-configured Price id is chosen per (tier, cycle),
  * success/cancel/return URLs are the configured deep links,
  * the caller's identity rides on `client_reference_id` + metadata,
  * non-purchasable tiers (free/team) and unknown cycles are rejected (422),
  * auth is required (401),
  * an unconfigured Price / secret 503s (test-mode-safe, PRD §5 rule 1),
  * portal needs an existing Stripe customer (409 otherwise) and is bound to
    the caller's own customer (PRD §5 rule 4 isolation),
  * the Stripe secret key never appears in any response (PRD §5 rule 2).

The Stripe client is faked by monkeypatching `checkout_routes.get_stripe_client`
so no real network call ever runs (PRD §7).
"""
from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.billing import checkout_routes, tier_store
from openhands.server.billing.stripe_client import (
    CheckoutSession,
    PortalSession,
    StripeClientError,
)


class _FakeStripeClient:
    """Records the kwargs each call received and returns canned sessions."""

    def __init__(self) -> None:
        self.checkout_calls: list[dict[str, object]] = []
        self.portal_calls: list[dict[str, object]] = []

    async def create_checkout_session(self, **kwargs: object) -> CheckoutSession:
        self.checkout_calls.append(kwargs)
        return CheckoutSession(id='cs_test_123', url='https://checkout.stripe.test/cs_test_123')

    async def create_portal_session(self, **kwargs: object) -> PortalSession:
        self.portal_calls.append(kwargs)
        return PortalSession(id='bps_test_1', url='https://portal.stripe.test/bps_test_1')


def _seed(user_safe_id: str, **kwargs: object) -> None:
    factory = tier_store.get_session_factory()
    with factory() as s:
        tier_store.set_tier(s, user_safe_id=user_safe_id, **kwargs)  # type: ignore[arg-type]


def _client_as(
    monkeypatch: pytest.MonkeyPatch,
    *,
    user: str | None,
    fake: _FakeStripeClient | None = None,
) -> TestClient:
    class _Auth:
        async def get_user_id(self) -> str | None:
            return user

    async def _fake_get_user_auth(request):  # noqa: ANN001
        return _Auth()

    monkeypatch.setattr(checkout_routes, 'get_user_auth', _fake_get_user_auth)
    if fake is not None:
        monkeypatch.setattr(checkout_routes, 'get_stripe_client', lambda: fake)
    app = FastAPI()
    app.include_router(checkout_routes.checkout_router)
    return TestClient(app)


def _set_prices(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv('STRIPE_SECRET_KEY', 'sk_test_SECRET_DO_NOT_LEAK')
    monkeypatch.setenv('STRIPE_PRICE_PRO_MONTHLY', 'price_pro_m')
    monkeypatch.setenv('STRIPE_PRICE_PRO_YEARLY', 'price_pro_y')
    monkeypatch.setenv('STRIPE_PRICE_POWER_MONTHLY', 'price_power_m')
    monkeypatch.setenv('STRIPE_PRICE_POWER_YEARLY', 'price_power_y')


# ─── checkout ────────────────────────────────────────────────────────────────


def test_checkout_pro_monthly_uses_right_price_and_urls(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _set_prices(monkeypatch)
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='alice', fake=fake)

    r = client.post('/api/billing/checkout', json={'tier': 'pro', 'cycle': 'monthly'})

    assert r.status_code == 200
    assert r.json() == {'url': 'https://checkout.stripe.test/cs_test_123'}
    assert len(fake.checkout_calls) == 1
    call = fake.checkout_calls[0]
    assert call['price_id'] == 'price_pro_m'
    # Deep-link return targets (PRD §4 T-C3) — the `oh://` defaults.
    assert call['success_url'] == 'oh://billing/checkout-complete'
    assert call['cancel_url'] == 'oh://billing/checkout-cancelled'
    # Caller identity rides along so the webhook (T-C4) can map customer→user.
    assert call['client_reference_id'] == 'alice'
    assert call['metadata'] == {'user_safe_id': 'alice', 'tier': 'pro', 'cycle': 'monthly'}
    # Default Free user has no stored customer → none passed (new customer).
    assert call['customer_id'] is None


@pytest.mark.parametrize(
    ('tier', 'cycle', 'expected_price'),
    [
        ('pro', 'monthly', 'price_pro_m'),
        ('pro', 'yearly', 'price_pro_y'),
        ('power', 'monthly', 'price_power_m'),
        ('power', 'yearly', 'price_power_y'),
    ],
)
def test_checkout_price_per_tier_and_cycle(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    tier: str,
    cycle: str,
    expected_price: str,
) -> None:
    _set_prices(monkeypatch)
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='alice', fake=fake)

    r = client.post('/api/billing/checkout', json={'tier': tier, 'cycle': cycle})

    assert r.status_code == 200
    assert fake.checkout_calls[0]['price_id'] == expected_price


def test_checkout_reuses_existing_stripe_customer(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _set_prices(monkeypatch)
    _seed('bob', tier='pro', status='active', stripe_customer_id='cus_existing')
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='bob', fake=fake)

    r = client.post('/api/billing/checkout', json={'tier': 'power', 'cycle': 'yearly'})

    assert r.status_code == 200
    assert fake.checkout_calls[0]['customer_id'] == 'cus_existing'


def test_checkout_rejects_free_tier(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _set_prices(monkeypatch)
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='alice', fake=fake)

    r = client.post('/api/billing/checkout', json={'tier': 'free', 'cycle': 'monthly'})

    assert r.status_code == 422  # Literal rejects non-purchasable tier
    assert not fake.checkout_calls


def test_checkout_rejects_unknown_cycle(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _set_prices(monkeypatch)
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='alice', fake=fake)

    r = client.post('/api/billing/checkout', json={'tier': 'pro', 'cycle': 'weekly'})

    assert r.status_code == 422


def test_checkout_503_when_price_unconfigured(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Secret set but the Price env vars are NOT → operator hasn't wired Stripe.
    monkeypatch.setenv('STRIPE_SECRET_KEY', 'sk_test_x')
    monkeypatch.delenv('STRIPE_PRICE_PRO_MONTHLY', raising=False)
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='alice', fake=fake)

    r = client.post('/api/billing/checkout', json={'tier': 'pro', 'cycle': 'monthly'})

    assert r.status_code == 503
    assert not fake.checkout_calls


def test_checkout_503_when_secret_unconfigured(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Price configured but no secret key → real get_stripe_client raises →
    # mapped to 503 (no fake injected so the real factory runs).
    monkeypatch.setenv('STRIPE_PRICE_PRO_MONTHLY', 'price_pro_m')
    monkeypatch.delenv('STRIPE_SECRET_KEY', raising=False)
    client = _client_as(monkeypatch, user='alice')

    r = client.post('/api/billing/checkout', json={'tier': 'pro', 'cycle': 'monthly'})

    assert r.status_code == 503


def test_checkout_502_when_stripe_call_fails(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _set_prices(monkeypatch)

    class _Boom:
        async def create_checkout_session(self, **kwargs: object) -> CheckoutSession:
            raise StripeClientError('Stripe /v1/checkout/sessions returned 400')

    monkeypatch.setattr(checkout_routes, 'get_stripe_client', lambda: _Boom())
    client = _client_as(monkeypatch, user='alice')

    r = client.post('/api/billing/checkout', json={'tier': 'pro', 'cycle': 'monthly'})

    assert r.status_code == 502


def test_checkout_anonymous_gets_401(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _set_prices(monkeypatch)
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user=None, fake=fake)

    r = client.post('/api/billing/checkout', json={'tier': 'pro', 'cycle': 'monthly'})

    assert r.status_code == 401
    assert not fake.checkout_calls


def test_checkout_response_never_leaks_secret(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _set_prices(monkeypatch)  # secret = 'sk_test_SECRET_DO_NOT_LEAK'
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='alice', fake=fake)

    r = client.post('/api/billing/checkout', json={'tier': 'pro', 'cycle': 'monthly'})

    assert 'sk_test_SECRET_DO_NOT_LEAK' not in r.text
    assert 'SECRET' not in r.text


# ─── portal ──────────────────────────────────────────────────────────────────


def test_portal_for_existing_customer_returns_url(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv('STRIPE_SECRET_KEY', 'sk_test_x')
    _seed('bob', tier='pro', status='active', stripe_customer_id='cus_bob')
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='bob', fake=fake)

    r = client.post('/api/billing/portal')

    assert r.status_code == 200
    assert r.json() == {'url': 'https://portal.stripe.test/bps_test_1'}
    call = fake.portal_calls[0]
    assert call['customer_id'] == 'cus_bob'
    assert call['return_url'] == 'oh://billing/portal-return'


def test_portal_409_without_billing_account(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv('STRIPE_SECRET_KEY', 'sk_test_x')
    # Default Free user — no stored Stripe customer.
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='carol', fake=fake)

    r = client.post('/api/billing/portal')

    assert r.status_code == 409
    assert not fake.portal_calls


def test_portal_uses_callers_own_customer_only(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv('STRIPE_SECRET_KEY', 'sk_test_x')
    _seed('payer', tier='power', status='active', stripe_customer_id='cus_payer')
    # dan has no row → must 409, never reach payer's customer (isolation).
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user='dan', fake=fake)

    r = client.post('/api/billing/portal')

    assert r.status_code == 409
    assert not fake.portal_calls


def test_portal_anonymous_gets_401(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv('STRIPE_SECRET_KEY', 'sk_test_x')
    fake = _FakeStripeClient()
    client = _client_as(monkeypatch, user=None, fake=fake)

    r = client.post('/api/billing/portal')

    assert r.status_code == 401
    assert not fake.portal_calls
