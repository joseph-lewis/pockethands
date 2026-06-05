"""Per-user tier store CRUD + default-Free + isolation (Commercial PRD §4 T-C1).

Reuses the shared `tmp_db_path` fixture (conftest) — `tier_store` writes to the
same SQLite file as the entitlements table via `storage`'s engine cache, so the
fixture's `reset_engine_cache()` covers both subsystems.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from openhands.server.billing import tier_store
from openhands.server.billing.tiers import Status, Tier


def test_unknown_user_defaults_to_free_active_no_row(
    tmp_db_path: Path,
) -> None:
    plan = tier_store.current_tier('github-12345')
    assert plan['tier'] == Tier.FREE.value
    assert plan['status'] == Status.ACTIVE.value
    assert plan['current_period_end'] is None
    assert plan['stripe_customer_id'] is None
    assert plan['stripe_subscription_id'] is None
    # Default must NOT materialise a row (PRD §5 rule 6).
    factory = tier_store.get_session_factory()
    with factory() as s:
        assert tier_store.get_tier_row(s, user_safe_id='github-12345') is None


def test_set_then_current_round_trip(tmp_db_path: Path) -> None:
    period_end = datetime.now(timezone.utc) + timedelta(days=30)
    factory = tier_store.get_session_factory()
    with factory() as s:
        written = tier_store.set_tier(
            s,
            user_safe_id='github-1',
            tier='pro',
            status='active',
            current_period_end=period_end,
            stripe_customer_id='cus_abc',
            stripe_subscription_id='sub_xyz',
        )
    assert written['tier'] == Tier.PRO.value
    assert written['stripe_customer_id'] == 'cus_abc'

    plan = tier_store.current_tier('github-1')
    assert plan['tier'] == Tier.PRO.value
    assert plan['status'] == Status.ACTIVE.value
    assert plan['stripe_subscription_id'] == 'sub_xyz'
    assert plan['current_period_end'] == period_end


def test_update_preserves_created_at_and_keeps_stripe_ids(
    tmp_db_path: Path,
) -> None:
    factory = tier_store.get_session_factory()
    with factory() as s:
        first = tier_store.set_tier(
            s,
            user_safe_id='github-2',
            tier='pro',
            status='active',
            stripe_customer_id='cus_keep',
            stripe_subscription_id='sub_keep',
        )
    created_at = first['created_at']

    # Transition Pro→past_due via a partial update that omits the Stripe IDs.
    with factory() as s:
        updated = tier_store.set_tier(
            s,
            user_safe_id='github-2',
            tier='pro',
            status='past_due',
        )
    assert updated['status'] == Status.PAST_DUE.value
    assert updated['created_at'] == created_at  # original grant moment frozen
    # Known Stripe IDs must survive a None partial update.
    assert updated['stripe_customer_id'] == 'cus_keep'
    assert updated['stripe_subscription_id'] == 'sub_keep'
    assert updated['updated_at'] >= created_at  # type: ignore[operator]


def test_per_user_isolation(tmp_db_path: Path) -> None:
    factory = tier_store.get_session_factory()
    with factory() as s:
        tier_store.set_tier(s, user_safe_id='alice', tier='power')

    # Alice is Power; Bob is untouched → default Free, no row.
    assert tier_store.current_tier('alice')['tier'] == Tier.POWER.value
    bob = tier_store.current_tier('bob')
    assert bob['tier'] == Tier.FREE.value
    with factory() as s:
        assert tier_store.get_tier_row(s, user_safe_id='bob') is None
        # Alice's lookup never leaks into Bob's and vice-versa.
        assert tier_store.get_tier_row(s, user_safe_id='alice') is not None


def test_delete_for_user_reverts_to_default(tmp_db_path: Path) -> None:
    factory = tier_store.get_session_factory()
    with factory() as s:
        tier_store.set_tier(s, user_safe_id='github-3', tier='power')
    with factory() as s:
        removed = tier_store.delete_for_user(s, user_safe_id='github-3')
    assert removed == 1
    assert tier_store.current_tier('github-3')['tier'] == Tier.FREE.value
    # Deleting a non-existent user is a no-op (0 rows).
    with factory() as s:
        assert tier_store.delete_for_user(s, user_safe_id='nobody') == 0


@pytest.mark.parametrize('bad_tier', ['gold', 'enterprise', ''])
def test_set_tier_rejects_unknown_tier(
    tmp_db_path: Path, bad_tier: str,
) -> None:
    factory = tier_store.get_session_factory()
    with factory() as s:
        with pytest.raises(ValueError):
            tier_store.set_tier(s, user_safe_id='x', tier=bad_tier)


@pytest.mark.parametrize('bad_status', ['paused', 'cancelled', ''])
def test_set_tier_rejects_unknown_status(
    tmp_db_path: Path, bad_status: str,
) -> None:
    factory = tier_store.get_session_factory()
    with factory() as s:
        with pytest.raises(ValueError):
            tier_store.set_tier(
                s, user_safe_id='x', tier='pro', status=bad_status,
            )
