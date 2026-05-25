"""SQLAlchemy model for per-user entitlements (PRD §9.1).

A single table — `user_entitlements` — keyed by `(user_safe_id, entitlement)`.
Rows are upserted by the Stripe webhook on subscription events and by
admin grant/revoke calls.

`expires_at = NULL` means "perpetual"; otherwise the entitlement is live
only while `now() < expires_at`. The webhook sets `expires_at` to the
subscription's `current_period_end` so a missed renewal cleanly lapses
the gate without needing a periodic sweep.
"""
from __future__ import annotations

from datetime import datetime, timezone

from sqlalchemy import DateTime, PrimaryKeyConstraint, String
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column

# Entitlement names (PRD §9.3 — `community_submit` is the only one shipped
# in v1; `pro_tier` is reserved for future use).
ENTITLEMENT_COMMUNITY_SUBMIT = 'community_submit'
ENTITLEMENT_PRO_TIER = 'pro_tier'

# Source values for `source` column.
SOURCE_STRIPE = 'stripe'
SOURCE_ADMIN = 'admin'
SOURCE_BETA = 'beta'

ALL_SOURCES = frozenset({SOURCE_STRIPE, SOURCE_ADMIN, SOURCE_BETA})


class Base(DeclarativeBase):
    """Declarative base scoped to the billing subsystem.

    Kept isolated from `mcp_community.models.Base` so the two subsystems
    can be deployed independently (different SQLite files).
    """


class UserEntitlement(Base):
    __tablename__ = 'user_entitlements'

    user_safe_id: Mapped[str] = mapped_column(
        String, nullable=False, index=True,
    )
    entitlement: Mapped[str] = mapped_column(String, nullable=False)
    granted_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False,
    )
    expires_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True,
    )
    source: Mapped[str] = mapped_column(String, nullable=False)
    stripe_subscription_id: Mapped[str | None] = mapped_column(
        String, nullable=True,
    )
    stripe_customer_id: Mapped[str | None] = mapped_column(
        String, nullable=True,
    )
    last_updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False,
    )

    __table_args__ = (
        PrimaryKeyConstraint(
            'user_safe_id', 'entitlement', name='pk_user_entitlements',
        ),
    )


def utc_now() -> datetime:
    """Single source of truth for `granted_at` / `last_updated_at`."""
    return datetime.now(timezone.utc)
