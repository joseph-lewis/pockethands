"""Unit tests for `billing.stripe_webhook` (PRD §9.3, §9.7).

Covers signature verification (good + bad), event dispatch into the
entitlement table, and idempotency (duplicate event id is a no-op).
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

from openhands.server.billing import storage, stripe_webhook
from openhands.server.billing.config import STRIPE_WEBHOOK_SECRET_ENV
from openhands.server.billing.models import (
    ENTITLEMENT_COMMUNITY_SUBMIT,
    SOURCE_STRIPE,
)
from openhands.server.billing.stripe_webhook import (
    SignatureVerificationError,
    dispatch_event,
    stripe_router,
    verify_signature,
)


TEST_SECRET = 'whsec_test_dummy_value'


def _sign(payload: bytes, *, secret: str = TEST_SECRET, t: int | None = None) -> str:
    """Build a valid `Stripe-Signature` header for `payload`."""
    if t is None:
        t = int(time.time())
    signed = f'{t}.'.encode('utf-8') + payload
    digest = hmac.new(secret.encode('utf-8'), signed, sha256).hexdigest()
    return f't={t},v1={digest}'


# ─── verify_signature unit tests ─────────────────────────────────────────────


def test_verify_signature_accepts_valid_v1() -> None:
    payload = b'{"id":"evt_1"}'
    header = _sign(payload)
    # Should not raise.
    verify_signature(payload=payload, signature_header=header, secret=TEST_SECRET)


def test_verify_signature_rejects_wrong_secret() -> None:
    payload = b'{"id":"evt_2"}'
    header = _sign(payload, secret='whsec_other_secret')
    with pytest.raises(SignatureVerificationError, match='no v1 signature matched'):
        verify_signature(
            payload=payload, signature_header=header, secret=TEST_SECRET,
        )


def test_verify_signature_rejects_modified_payload() -> None:
    payload = b'{"id":"evt_3"}'
    header = _sign(payload)
    tampered = b'{"id":"evt_4_HACKED"}'
    with pytest.raises(SignatureVerificationError):
        verify_signature(
            payload=tampered, signature_header=header, secret=TEST_SECRET,
        )


def test_verify_signature_rejects_empty_secret() -> None:
    payload = b'{"id":"evt_5"}'
    header = _sign(payload)
    with pytest.raises(SignatureVerificationError, match='not configured'):
        verify_signature(
            payload=payload, signature_header=header, secret='',
        )


def test_verify_signature_rejects_missing_header() -> None:
    with pytest.raises(SignatureVerificationError, match='missing.*header'):
        verify_signature(
            payload=b'x', signature_header='', secret=TEST_SECRET,
        )


def test_verify_signature_rejects_outside_tolerance_window() -> None:
    payload = b'{"id":"evt_old"}'
    old_t = int(time.time()) - 999_999
    header = _sign(payload, t=old_t)
    with pytest.raises(SignatureVerificationError, match='tolerance'):
        verify_signature(
            payload=payload, signature_header=header, secret=TEST_SECRET,
        )


def test_verify_signature_accepts_multi_v1_for_secret_rotation() -> None:
    """During a Stripe secret rotation BOTH old + new v1s appear; we
    accept the message if ANY of them matches our configured secret."""
    payload = b'{"id":"evt_rot"}'
    t = int(time.time())
    good = hmac.new(
        TEST_SECRET.encode('utf-8'),
        f'{t}.'.encode('utf-8') + payload,
        sha256,
    ).hexdigest()
    header = f't={t},v1=00abc_definitely_wrong,v1={good}'
    verify_signature(
        payload=payload, signature_header=header, secret=TEST_SECRET,
    )


def test_verify_signature_rejects_malformed_header() -> None:
    with pytest.raises(SignatureVerificationError, match='malformed'):
        verify_signature(
            payload=b'x',
            signature_header='nothing_useful_here',
            secret=TEST_SECRET,
        )


# ─── dispatch_event unit tests ───────────────────────────────────────────────


def _checkout_event(
    *,
    event_id: str = 'evt_checkout_1',
    user_safe_id: str = 'alice',
    subscription: str = 'sub_abc',
    customer: str = 'cus_xyz',
    period_end_offset_days: int = 30,
) -> dict:
    period_end = int(
        (datetime.now(timezone.utc) + timedelta(days=period_end_offset_days)).timestamp()
    )
    return {
        'id': event_id,
        'type': 'checkout.session.completed',
        'data': {
            'object': {
                'client_reference_id': user_safe_id,
                'subscription': subscription,
                'customer': customer,
                'current_period_end': period_end,
            },
        },
    }


def test_dispatch_checkout_session_grants_entitlement(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(user_safe_id='alice'))
    assert storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)


def test_dispatch_checkout_writes_stripe_ids(tmp_db_path: Path) -> None:
    dispatch_event(_checkout_event(
        user_safe_id='alice',
        subscription='sub_xxx',
        customer='cus_yyy',
    ))
    factory = storage.get_session_factory()
    with factory() as s:
        row = storage.get_entitlement(
            s, user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
        )
    assert row is not None
    assert row['stripe_subscription_id'] == 'sub_xxx'
    assert row['stripe_customer_id'] == 'cus_yyy'
    assert row['source'] == SOURCE_STRIPE


def test_dispatch_checkout_without_user_safe_id_is_noop(
    tmp_db_path: Path,
) -> None:
    event = _checkout_event()
    # Strip out both metadata + client_reference_id.
    event['data']['object'].pop('client_reference_id')
    dispatch_event(event)
    factory = storage.get_session_factory()
    with factory() as s:
        rows = storage.list_entitlements(s, user_safe_id='alice')
    assert rows == []


def test_dispatch_subscription_deleted_revokes_entitlement(
    tmp_db_path: Path,
) -> None:
    # Seed an entitlement.
    dispatch_event(_checkout_event(user_safe_id='alice'))
    assert storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)

    deleted_event = {
        'id': 'evt_deleted_1',
        'type': 'customer.subscription.deleted',
        'data': {
            'object': {
                'client_reference_id': 'alice',
                'id': 'sub_abc',
                'customer': 'cus_xyz',
            },
        },
    }
    dispatch_event(deleted_event)
    # Allow tiny clock jitter — the revoke set expires_at to "now".
    import time as _t
    _t.sleep(0.01)
    assert not storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)


def test_dispatch_subscription_updated_refreshes_period(
    tmp_db_path: Path,
) -> None:
    # Seed.
    dispatch_event(_checkout_event(user_safe_id='alice'))
    new_period_end = int(
        (datetime.now(timezone.utc) + timedelta(days=365)).timestamp()
    )
    update = {
        'id': 'evt_upd_1',
        'type': 'customer.subscription.updated',
        'data': {
            'object': {
                'id': 'sub_abc',
                'customer': 'cus_xyz',
                'current_period_end': new_period_end,
                'metadata': {'user_safe_id': 'alice'},
            },
        },
    }
    dispatch_event(update)
    factory = storage.get_session_factory()
    with factory() as s:
        row = storage.get_entitlement(
            s, user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
        )
    assert row is not None
    assert row['expires_at'] is not None
    assert row['expires_at'] == datetime.fromtimestamp(
        new_period_end, tz=timezone.utc,
    )


def test_dispatch_unknown_event_type_is_noop(tmp_db_path: Path) -> None:
    dispatch_event({
        'id': 'evt_unknown',
        'type': 'totally.fictional.event',
        'data': {'object': {'client_reference_id': 'alice'}},
    })
    factory = storage.get_session_factory()
    with factory() as s:
        rows = storage.list_entitlements(s, user_safe_id='alice')
    assert rows == []


def test_dispatch_invoice_payment_failed_is_logging_only(
    tmp_db_path: Path,
) -> None:
    # Seed a valid entitlement.
    dispatch_event(_checkout_event(user_safe_id='alice'))
    # Payment failure → no DB mutation per PRD §9.3.
    dispatch_event({
        'id': 'evt_fail_1',
        'type': 'invoice.payment_failed',
        'data': {'object': {'client_reference_id': 'alice'}},
    })
    assert storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)


# ─── Idempotency LRU ─────────────────────────────────────────────────────────


def test_idempotency_lru_dedupes_same_event_id() -> None:
    stripe_webhook._reset_idempotency_for_tests()
    lru = stripe_webhook._idempotency
    assert lru.check_and_mark('evt_1') is True
    assert lru.check_and_mark('evt_1') is False
    assert lru.check_and_mark('evt_2') is True


def test_idempotency_lru_expires_after_ttl() -> None:
    from openhands.server.billing.stripe_webhook import _IdempotencyLRU
    lru = _IdempotencyLRU(max_entries=8, ttl_seconds=10)
    # t=0, add evt_a.
    assert lru.check_and_mark('evt_a', now=0.0) is True
    # t=5, still seen.
    assert lru.check_and_mark('evt_a', now=5.0) is False
    # t=100, expired → seen-as-new again.
    assert lru.check_and_mark('evt_a', now=100.0) is True


def test_idempotency_lru_evicts_oldest_when_full() -> None:
    from openhands.server.billing.stripe_webhook import _IdempotencyLRU
    lru = _IdempotencyLRU(max_entries=3, ttl_seconds=3600)
    for i in range(5):
        assert lru.check_and_mark(f'evt_{i}', now=float(i)) is True
    # evt_0 + evt_1 evicted (oldest), evt_2..4 retained.
    assert lru.check_and_mark('evt_0', now=10.0) is True  # gone → new
    assert lru.check_and_mark('evt_4', now=10.0) is False  # still seen


# ─── End-to-end through the FastAPI route ────────────────────────────────────


def _make_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    monkeypatch.setenv(STRIPE_WEBHOOK_SECRET_ENV, TEST_SECRET)
    stripe_webhook._reset_idempotency_for_tests()
    app = FastAPI()
    app.include_router(stripe_router)
    return TestClient(app)


def test_route_accepts_valid_signed_event(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _make_client(monkeypatch)
    event = _checkout_event(event_id='evt_route_1', user_safe_id='alice')
    body = json.dumps(event).encode('utf-8')
    sig = _sign(body)
    r = client.post(
        '/api/v1/billing/stripe-webhook',
        content=body,
        headers={'stripe-signature': sig, 'content-type': 'application/json'},
    )
    assert r.status_code == 200, r.text
    assert r.json()['status'] == 'ok'
    assert r.json()['event_id'] == 'evt_route_1'
    assert storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)


def test_route_rejects_bad_signature(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _make_client(monkeypatch)
    event = _checkout_event(event_id='evt_route_bad', user_safe_id='alice')
    body = json.dumps(event).encode('utf-8')
    bad_sig = _sign(body, secret='whsec_wrong')
    r = client.post(
        '/api/v1/billing/stripe-webhook',
        content=body,
        headers={'stripe-signature': bad_sig, 'content-type': 'application/json'},
    )
    assert r.status_code == 400
    assert not storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)


def test_route_dedupes_duplicate_event_id(
    tmp_db_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    client = _make_client(monkeypatch)
    event = _checkout_event(event_id='evt_dup_1', user_safe_id='alice')
    body = json.dumps(event).encode('utf-8')
    sig = _sign(body)
    r1 = client.post(
        '/api/v1/billing/stripe-webhook',
        content=body,
        headers={'stripe-signature': sig, 'content-type': 'application/json'},
    )
    r2 = client.post(
        '/api/v1/billing/stripe-webhook',
        content=body,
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
    stripe_webhook._reset_idempotency_for_tests()
    app = FastAPI()
    app.include_router(stripe_router)
    client = TestClient(app)
    event = _checkout_event(event_id='evt_no_sec', user_safe_id='alice')
    body = json.dumps(event).encode('utf-8')
    sig = _sign(body)
    r = client.post(
        '/api/v1/billing/stripe-webhook',
        content=body,
        headers={'stripe-signature': sig, 'content-type': 'application/json'},
    )
    assert r.status_code == 400
    assert 'not configured' in r.text
