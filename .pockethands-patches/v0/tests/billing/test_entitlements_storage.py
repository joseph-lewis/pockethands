"""Unit tests for `billing.storage` CRUD + expiry semantics (PRD §9.7)."""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from openhands.server.billing import storage
from openhands.server.billing.models import (
    ENTITLEMENT_COMMUNITY_SUBMIT,
    SOURCE_ADMIN,
    SOURCE_STRIPE,
)


def test_upsert_then_get_round_trip(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        row = storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=None,
            stripe_subscription_id='sub_123',
            stripe_customer_id='cus_456',
        )
    assert row['user_safe_id'] == 'alice'
    assert row['entitlement'] == ENTITLEMENT_COMMUNITY_SUBMIT
    assert row['source'] == SOURCE_STRIPE
    assert row['stripe_subscription_id'] == 'sub_123'
    assert row['stripe_customer_id'] == 'cus_456'

    with factory() as s:
        fetched = storage.get_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
        )
    assert fetched is not None
    assert fetched['stripe_subscription_id'] == 'sub_123'


def test_upsert_is_idempotent_on_same_key(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    # First insert grants the entitlement.
    with factory() as s:
        first = storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=None,
        )
    granted_at = first['granted_at']

    # Second upsert refreshes expires_at but keeps original granted_at.
    new_expiry = datetime.now(timezone.utc) + timedelta(days=30)
    with factory() as s:
        second = storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=new_expiry,
        )
    assert second['granted_at'] == granted_at
    assert second['expires_at'] == new_expiry

    # Only one row exists for the (user, entitlement) pair.
    with factory() as s:
        listed = storage.list_entitlements(s, user_safe_id='alice')
    assert len(listed) == 1


def test_has_entitlement_no_expiry_is_perpetual(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_ADMIN,
            expires_at=None,
        )
    assert storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)
    assert not storage.has_entitlement('bob', ENTITLEMENT_COMMUNITY_SUBMIT)


def test_has_entitlement_respects_expires_at(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    now = datetime.now(timezone.utc)
    with factory() as s:
        storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=now + timedelta(days=1),
        )
    # Now is BEFORE expiry → has_entitlement True.
    assert storage.has_entitlement(
        'alice', ENTITLEMENT_COMMUNITY_SUBMIT,
        now=now,
    )
    # Two days later is AFTER expiry → has_entitlement False.
    assert not storage.has_entitlement(
        'alice', ENTITLEMENT_COMMUNITY_SUBMIT,
        now=now + timedelta(days=2),
    )


def test_revoke_sets_expires_at_to_now(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    far_future = datetime.now(timezone.utc) + timedelta(days=365)
    with factory() as s:
        storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=far_future,
        )
    assert storage.has_entitlement('alice', ENTITLEMENT_COMMUNITY_SUBMIT)

    with factory() as s:
        revoked = storage.revoke_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
        )
    assert revoked is not None
    # expires_at is now ≤ wall-clock now → has_entitlement False.
    assert not storage.has_entitlement(
        'alice', ENTITLEMENT_COMMUNITY_SUBMIT,
        now=datetime.now(timezone.utc) + timedelta(seconds=1),
    )


def test_revoke_missing_row_returns_none(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        result = storage.revoke_entitlement(
            s,
            user_safe_id='ghost',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
        )
    assert result is None


def test_list_filters_by_user(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        storage.upsert_entitlement(
            s,
            user_safe_id='alice',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=None,
        )
        storage.upsert_entitlement(
            s,
            user_safe_id='bob',
            entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
            source=SOURCE_STRIPE,
            expires_at=None,
        )
    with factory() as s:
        alice_rows = storage.list_entitlements(s, user_safe_id='alice')
        bob_rows = storage.list_entitlements(s, user_safe_id='bob')
    assert len(alice_rows) == 1
    assert len(bob_rows) == 1
    assert alice_rows[0]['user_safe_id'] == 'alice'
    assert bob_rows[0]['user_safe_id'] == 'bob'


def test_upsert_rejects_unknown_source(tmp_db_path: Path) -> None:
    factory = storage.get_session_factory()
    with factory() as s:
        with pytest.raises(ValueError, match='unknown source'):
            storage.upsert_entitlement(
                s,
                user_safe_id='alice',
                entitlement=ENTITLEMENT_COMMUNITY_SUBMIT,
                source='telepathy',
                expires_at=None,
            )
