"""Unit tests for `billing.tier_webhook` (Commercial PRD §4 T-C4).

Covers the four entitlement transitions (checkout activate, subscription
update, subscription delete → Free, invoice payment_failed → past_due),
signature verification (reused from `stripe_webhook`), and idempotency
(duplicate event id is a no-op). All offline — no live Stripe.
"""
from __future__ import annotations

import hmac
import json
import time
from datetime import datetime, timedelta, timezone
from hashlib import sha256
from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.billing import tier_store, tier_webhook
from openhands.server.billing.config import (
    STRIPE_PRICE_ENV,
    STRIPE_WEBHOOK_SECRET_ENV,
)
from openhands.server.billing.tier_webhook import (
    dispatch_event,
    tier_webhook_router,
)


TEST_SECRET = 'whsec_tier_dummy_value'


def _sign(payload: bytes, *, secret: str = TEST_SECRET, t: int | None = None) -> str:
    """Build a valid `Stripe-Signature` header for `payload`."""
    if t is None:
        t = int(time.time())
    signed = f'{t}.'.encode('utf-8') + payload
    digest = hmac.new(secret.encode('utf-8'), signed, sha256).hexdigest()
    return f't={t},v1={digest}'


def _future_unix(days: int) -> int:
    return int((datetime.now(timezone.utc) + timedelta(days=days)).timestamp())


# ─── checkout.session.completed → activate ───────────────────────────────────


def _checkout_event(
    *,
    event_id: str = 'evt_co_1',
    user_safe_id: str = 'alice',
    tier: str = 'pro',
    subscription: str = 'sub_abc',
    customer: str = 'cus_xyz',
    period_end_days: int = 30,
) -> dict:
    return {
        'id': event_id,
        'type': 'checkout.session.completed',
        'data': {
            'object': {
                'client_reference_id': user_safe_id,
                'subscription': subscription,
                'customer': customer,
                'current_period_end': _future_unix(period_end_days),
                'metadata': {'user_safe_id': user_safe_id, 'tier': tier},
            },
        },
    }


def test_checkout_activates_tier(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='alice', tier='pro'))
    row = tier_store.current_tier('alice')
    assert row['tier'] == 'pro'
    assert row['status'] == 'active'
    assert row['stripe_subscription_id'] == 'sub_abc'
    assert row['stripe_customer_id'] == 'cus_xyz'
    assert row['current_period_end'] is not None


def test_checkout_power_tier(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='bob', tier='power'))
    assert tier_store.current_tier('bob')['tier'] == 'power'


def test_checkout_without_user_safe_id_is_noop(tmp_db_path: Path) -> None:
    event = _checkout_event(user_safe_id='alice')
    event['data']['object'].pop('client_reference_id')
    event['data']['object']['metadata'].pop('user_safe_id')
    dispatch_event(event)
    # No row written → reads as default Free with no Stripe identity.
    row = tier_store.current_tier('alice')
    assert row['tier'] == 'free'
    assert row['stripe_customer_id'] is None


def test_checkout_without_tier_is_noop(tmp_db_path: Path) -> None:
    event = _checkout_event(user_safe_id='alice')
    event['data']['object']['metadata'].pop('tier')
    # No metadata.tier AND no price-id line items → can't resolve a tier.
    dispatch_event(event)
    assert tier_store.current_tier('alice')['tier'] == 'free'


def test_checkout_tier_resolved_from_price_id(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(STRIPE_PRICE_ENV[('power', 'monthly')], 'price_pow_m')
    event = _checkout_event(user_safe_id='carol')
    obj = event['data']['object']
    obj['metadata'].pop('tier')  # force the price-id fallback
    obj['items'] = {'data': [{'price': {'id': 'price_pow_m'}}]}
    dispatch_event(event)
    assert tier_store.current_tier('carol')['tier'] == 'power'


# ─── customer.subscription.updated → tier/status ─────────────────────────────


def _subscription_event(
    *,
    event_id: str,
    etype: str,
    user_safe_id: str,
    tier: str = 'pro',
    status: str = 'active',
    subscription: str = 'sub_abc',
    customer: str = 'cus_xyz',
    period_end_days: int = 365,
) -> dict:
    return {
        'id': event_id,
        'type': etype,
        'data': {
            'object': {
                'id': subscription,
                'customer': customer,
                'status': status,
                'current_period_end': _future_unix(period_end_days),
                'metadata': {'user_safe_id': user_safe_id, 'tier': tier},
            },
        },
    }


def test_subscription_updated_refreshes_tier_and_status(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='alice', tier='pro'))
    dispatch_event(_subscription_event(
        event_id='evt_upd_1',
        etype='customer.subscription.updated',
        user_safe_id='alice',
        tier='power',
        status='active',
    ))
    row = tier_store.current_tier('alice')
    assert row['tier'] == 'power'
    assert row['status'] == 'active'


def test_subscription_updated_past_due_keeps_tier(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='alice', tier='pro'))
    dispatch_event(_subscription_event(
        event_id='evt_upd_pd',
        etype='customer.subscription.updated',
        user_safe_id='alice',
        tier='pro',
        status='past_due',
    ))
    row = tier_store.current_tier('alice')
    assert row['tier'] == 'pro'
    assert row['status'] == 'past_due'


def test_subscription_updated_canceled_downgrades_to_free(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='alice', tier='power'))
    dispatch_event(_subscription_event(
        event_id='evt_upd_cx',
        etype='customer.subscription.updated',
        user_safe_id='alice',
        tier='power',
        status='canceled',
    ))
    row = tier_store.current_tier('alice')
    assert row['tier'] == 'free'
    assert row['status'] == 'canceled'
    assert row['current_period_end'] is None


# ─── customer.subscription.deleted → Free ────────────────────────────────────


def test_subscription_deleted_downgrades_to_free(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='alice', tier='pro'))
    assert tier_store.current_tier('alice')['tier'] == 'pro'

    dispatch_event({
        'id': 'evt_del_1',
        'type': 'customer.subscription.deleted',
        'data': {
            'object': {
                'id': 'sub_abc',
                'customer': 'cus_xyz',
                'metadata': {'user_safe_id': 'alice'},
            },
        },
    })
    row = tier_store.current_tier('alice')
    assert row['tier'] == 'free'
    assert row['status'] == 'canceled'
    # Customer mapping retained for a future repurchase.
    assert row['stripe_customer_id'] == 'cus_xyz'


# ─── invoice.payment_failed → past_due ───────────────────────────────────────


def test_invoice_payment_failed_marks_past_due(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='alice', tier='pro'))
    dispatch_event({
        'id': 'evt_fail_1',
        'type': 'invoice.payment_failed',
        'data': {
            'object': {
                'customer': 'cus_xyz',
                'subscription': 'sub_abc',
                'subscription_details': {'metadata': {'user_safe_id': 'alice'}},
            },
        },
    })
    row = tier_store.current_tier('alice')
    assert row['tier'] == 'pro'  # tier preserved
    assert row['status'] == 'past_due'


def test_invoice_payment_failed_no_row_is_noop(tmp_db_path: Path) -> None:
    dispatch_event({
        'id': 'evt_fail_norow',
        'type': 'invoice.payment_failed',
        'data': {
            'object': {
                'subscription_details': {'metadata': {'user_safe_id': 'ghost'}},
            },
        },
    })
    # No paid plan on record → still default Free/active.
    row = tier_store.current_tier('ghost')
    assert row['tier'] == 'free'
    assert row['status'] == 'active'


# ─── isolation ───────────────────────────────────────────────────────────────


def test_transition_isolated_per_user(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='alice', tier='pro'))
    dispatch_event(_checkout_event(
        event_id='evt_co_bob', user_safe_id='bob', tier='power',
        subscription='sub_bob', customer='cus_bob',
    ))
    assert tier_store.current_tier('alice')['tier'] == 'pro'
    assert tier_store.current_tier('bob')['tier'] == 'power'
    # Deleting bob's subscription leaves alice untouched.
    dispatch_event({
        'id': 'evt_del_bob',
        'type': 'customer.subscription.deleted',
        'data': {'object': {'id': 'sub_bob', 'customer': 'cus_bob',
                            'metadata': {'user_safe_id': 'bob'}}},
    })
    assert tier_store.current_tier('alice')['tier'] == 'pro'
    assert tier_store.current_tier('bob')['tier'] == 'free'


def test_unknown_event_type_is_noop(tmp_db_path: Path) -> None:
    dispatch_event({
        'id': 'evt_unknown',
        'type': 'totally.fictional.event',
        'data': {'object': {'metadata': {'user_safe_id': 'alice', 'tier': 'pro'}}},
    })
    assert tier_store.current_tier('alice')['tier'] == 'free'


# ─── idempotency ─────────────────────────────────────────────────────────────


def test_idempotency_lru_dedupes_same_event_id() -> None:
    tier_webhook._reset_idempotency_for_tests()
    lru = tier_webhook._idempotency
    assert lru.check_and_mark('evt_1') is True
    assert lru.check_and_mark('evt_1') is False
    assert lru.check_and_mark('evt_2') is True


# ─── End-to-end through the FastAPI route ────────────────────────────────────


def _make_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    monkeypatch.setenv(STRIPE_WEBHOOK_SECRET_ENV, TEST_SECRET)
    tier_webhook._reset_idempotency_for_tests()
    app = FastAPI()
    app.include_router(tier_webhook_router)
    return TestClient(app)


def test_route_accepts_valid_signed_event(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _make_client(monkeypatch)
    event = _checkout_event(event_id='evt_route_1', user_safe_id='alice', tier='pro')
    body = json.dumps(event).encode('utf-8')
    r = client.post(
        '/api/billing/webhook',
        content=body,
        headers={'stripe-signature': _sign(body), 'content-type': 'application/json'},
    )
    assert r.status_code == 200, r.text
    assert r.json()['status'] == 'ok'
    assert r.json()['event_id'] == 'evt_route_1'
    assert tier_store.current_tier('alice')['tier'] == 'pro'


def test_route_rejects_bad_signature(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _make_client(monkeypatch)
    event = _checkout_event(event_id='evt_route_bad', user_safe_id='alice')
    body = json.dumps(event).encode('utf-8')
    bad_sig = _sign(body, secret='whsec_wrong')
    r = client.post(
        '/api/billing/webhook',
        content=body,
        headers={'stripe-signature': bad_sig, 'content-type': 'application/json'},
    )
    assert r.status_code == 400
    # No mutation on a rejected signature.
    assert tier_store.current_tier('alice')['tier'] == 'free'


def test_route_dedupes_duplicate_event_id(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _make_client(monkeypatch)
    event = _checkout_event(event_id='evt_dup_1', user_safe_id='alice')
    body = json.dumps(event).encode('utf-8')
    sig = _sign(body)
    r1 = client.post(
        '/api/billing/webhook', content=body,
        headers={'stripe-signature': sig, 'content-type': 'application/json'},
    )
    r2 = client.post(
        '/api/billing/webhook', content=body,
        headers={'stripe-signature': sig, 'content-type': 'application/json'},
    )
    assert r1.status_code == 200
    assert r1.json()['status'] == 'ok'
    assert r2.status_code == 200
    assert r2.json()['status'] == 'duplicate'


def test_route_rejects_missing_secret(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.delenv(STRIPE_WEBHOOK_SECRET_ENV, raising=False)
    tier_webhook._reset_idempotency_for_tests()
    app = FastAPI()
    app.include_router(tier_webhook_router)
    client = TestClient(app)
    event = _checkout_event(event_id='evt_no_sec', user_safe_id='alice')
    body = json.dumps(event).encode('utf-8')
    r = client.post(
        '/api/billing/webhook', content=body,
        headers={'stripe-signature': _sign(body), 'content-type': 'application/json'},
    )
    assert r.status_code == 400
    assert 'not configured' in r.text
