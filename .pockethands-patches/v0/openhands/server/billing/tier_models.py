"""SQLAlchemy model for the per-user subscription tier (Commercial PRD §4 T-C1).

A single table — ``user_tier`` — keyed by ``user_safe_id`` (the safe form of
the billing identity ``github:<id>``; PRD §3 "Identity mapping"). Exactly ONE
row per user holds their current plan:

  * ``tier``   — one of `tiers.Tier` (free/pro/power/team)
  * ``status`` — one of `tiers.Status` (active/past_due/canceled)
  * ``current_period_end`` — Stripe subscription period end (NULL on Free)
  * ``stripe_customer_id`` / ``stripe_subscription_id`` — identity mapping

Distinct from `models.UserEntitlement` (the per-FEATURE grant table used by the
community-MCP gate): that answers "does user X hold capability Y?"; THIS answers
"what plan is user X on?". Kept on its own `Base` (mirrors the isolation note in
`models.py`) so the table is additive — the webhook (T-C4) is the only writer
in production; absence of a row means **Free** (PRD §5 rule 6), so no row is
ever created just to represent the default plan.
"""
from __future__ import annotations

from datetime import datetime, timezone

from sqlalchemy import DateTime, String
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column

from openhands.server.billing.tiers import DEFAULT_STATUS, DEFAULT_TIER


class Base(DeclarativeBase):
    """Declarative base scoped to the tier subsystem (kept separate from
    `models.Base` so the two tables can be reasoned about independently —
    they happen to share one SQLite file via `storage`'s engine cache)."""


class UserTier(Base):
    __tablename__ = 'user_tier'

    user_safe_id: Mapped[str] = mapped_column(
        String, primary_key=True, nullable=False,
    )
    tier: Mapped[str] = mapped_column(
        String, nullable=False, default=DEFAULT_TIER.value,
    )
    status: Mapped[str] = mapped_column(
        String, nullable=False, default=DEFAULT_STATUS.value,
    )
    current_period_end: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True,
    )
    stripe_customer_id: Mapped[str | None] = mapped_column(
        String, nullable=True,
    )
    stripe_subscription_id: Mapped[str | None] = mapped_column(
        String, nullable=True,
    )
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False,
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False,
    )


def utc_now() -> datetime:
    """Single source of truth for `created_at` / `updated_at`."""
    return datetime.now(timezone.utc)
