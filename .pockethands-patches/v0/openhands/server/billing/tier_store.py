"""CRUD for the per-user subscription tier (Commercial PRD §4 T-C1 / G2).

Reuses `storage`'s per-path engine cache (same SQLite file as the entitlements
table) so tests share the one `tmp_db_path` fixture and production opens one
connection pool. The `user_tier` table is created lazily alongside the engine.

Design rules pulled straight from the PRD:
  * **Default Free** (§5 rule 6): a user with no row reads as Free/active with
    no Stripe identity. No row is written just to represent the default — only
    a real plan change persists a row.
  * **Server-side truth** (§5 rule 3): the app reflects what this store says; it
    never asserts a tier. The webhook (T-C4) is the production writer.
  * **Per-user isolation** (§5 rule 4): every query is scoped to one
    `user_safe_id`; one user's row is never reachable from another's lookup.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path

from sqlalchemy import Engine, delete, select
from sqlalchemy.orm import Session, sessionmaker

from openhands.server.billing import storage
from openhands.server.billing.tier_models import Base as TierBase
from openhands.server.billing.tier_models import UserTier, utc_now
from openhands.server.billing.tiers import (
    DEFAULT_STATUS,
    DEFAULT_TIER,
    normalize_status,
    normalize_tier,
)


def _ensure_table(engine: Engine) -> None:
    """Idempotent — creates `user_tier` if the shared engine lacks it."""
    TierBase.metadata.create_all(engine)


def get_session_factory(path: Path | None = None) -> sessionmaker[Session]:
    """Shared with `storage`; guarantees the `user_tier` table exists."""
    engine = storage.get_engine(path)
    _ensure_table(engine)
    return storage.get_session_factory(path)


# ─── Row marshalling ─────────────────────────────────────────────────────────


def _as_utc(dt: datetime | None) -> datetime | None:
    """SQLite drops tzinfo on round-trip; reattach UTC for safe comparison."""
    if dt is None:
        return None
    return dt if dt.tzinfo is not None else dt.replace(tzinfo=timezone.utc)


def _to_row(row: UserTier) -> dict[str, object]:
    return {
        'user_safe_id': row.user_safe_id,
        'tier': row.tier,
        'status': row.status,
        'current_period_end': _as_utc(row.current_period_end),
        'stripe_customer_id': row.stripe_customer_id,
        'stripe_subscription_id': row.stripe_subscription_id,
        'created_at': _as_utc(row.created_at),
        'updated_at': _as_utc(row.updated_at),
    }


def _default_row(user_safe_id: str) -> dict[str, object]:
    """The synthesized Free plan returned when a user has no stored row."""
    return {
        'user_safe_id': user_safe_id,
        'tier': DEFAULT_TIER.value,
        'status': DEFAULT_STATUS.value,
        'current_period_end': None,
        'stripe_customer_id': None,
        'stripe_subscription_id': None,
        'created_at': None,
        'updated_at': None,
    }


# ─── CRUD ────────────────────────────────────────────────────────────────────


def get_tier_row(
    session: Session,
    *,
    user_safe_id: str,
) -> dict[str, object] | None:
    """Raw lookup — None when the user has never had a plan change."""
    row = session.execute(
        select(UserTier).where(UserTier.user_safe_id == user_safe_id)
    ).scalar_one_or_none()
    return _to_row(row) if row is not None else None


def set_tier(
    session: Session,
    *,
    user_safe_id: str,
    tier: str,
    status: str = DEFAULT_STATUS.value,
    current_period_end: datetime | None = None,
    stripe_customer_id: str | None = None,
    stripe_subscription_id: str | None = None,
) -> dict[str, object]:
    """Insert or update the single row for ``user_safe_id``.

    `tier` / `status` are validated against `tiers` (ValueError on junk so a
    typo can never silently persist an unknown plan). On UPDATE `created_at`
    is preserved; known Stripe IDs are not clobbered by a `None` partial
    update (e.g. an admin tier bump on a Stripe-sourced row).
    """
    tier_value = normalize_tier(tier).value
    status_value = normalize_status(status).value

    now = utc_now()
    try:
        row = session.execute(
            select(UserTier).where(UserTier.user_safe_id == user_safe_id)
        ).scalar_one_or_none()
        if row is None:
            row = UserTier(
                user_safe_id=user_safe_id,
                tier=tier_value,
                status=status_value,
                current_period_end=current_period_end,
                stripe_customer_id=stripe_customer_id,
                stripe_subscription_id=stripe_subscription_id,
                created_at=now,
                updated_at=now,
            )
            session.add(row)
        else:
            row.tier = tier_value
            row.status = status_value
            row.current_period_end = current_period_end
            if stripe_customer_id is not None:
                row.stripe_customer_id = stripe_customer_id
            if stripe_subscription_id is not None:
                row.stripe_subscription_id = stripe_subscription_id
            row.updated_at = now
        session.commit()
    except Exception:
        session.rollback()
        raise
    return _to_row(row)


def delete_for_user(session: Session, *, user_safe_id: str) -> int:
    """Hard-delete the user's row (reverts them to default Free). Returns the
    number of rows removed (0 or 1). Test/admin helper — not an HTTP route."""
    try:
        result = session.execute(
            delete(UserTier).where(UserTier.user_safe_id == user_safe_id)
        )
        session.commit()
        return int(getattr(result, 'rowcount', 0) or 0)
    except Exception:
        session.rollback()
        raise


def current_tier(
    user_safe_id: str,
    *,
    path: Path | None = None,
) -> dict[str, object]:
    """High-level read: the user's plan, defaulting to Free when no row exists
    (PRD §5 rule 6). Opens its own short-lived session via the shared factory.
    """
    factory = get_session_factory(path)
    with factory() as session:
        row = get_tier_row(session, user_safe_id=user_safe_id)
    return row if row is not None else _default_row(user_safe_id)


__all__ = [
    'current_tier',
    'delete_for_user',
    'get_session_factory',
    'get_tier_row',
    'set_tier',
]
