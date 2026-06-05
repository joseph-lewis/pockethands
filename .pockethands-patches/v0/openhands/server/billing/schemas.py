"""Pydantic request/response shapes for the billing endpoints (PRD §9.5–§9.6)."""
from __future__ import annotations

from datetime import datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

EntitlementSource = Literal['stripe', 'admin', 'beta']
AdminAction = Literal['grant', 'revoke']


class EntitlementOut(BaseModel):
    """One row from `user_entitlements`, as returned by GET /me/entitlements
    and the admin grant/revoke endpoints (PRD §9.5)."""

    model_config = ConfigDict(extra='forbid')

    name: str
    granted_at: datetime
    expires_at: datetime | None = None
    source: EntitlementSource
    stripe_subscription_id: str | None = None
    stripe_customer_id: str | None = None
    last_updated_at: datetime


class EntitlementList(BaseModel):
    """Wrapper for GET /api/users/me/entitlements (PRD §9.5)."""

    model_config = ConfigDict(extra='forbid')

    entitlements: list[EntitlementOut]


class AdminEntitlementRequest(BaseModel):
    """POST /api/v1/admin/entitlements/{user_safe_id} body (PRD §9.6)."""

    model_config = ConfigDict(extra='forbid')

    entitlement: str = Field(min_length=1, max_length=64)
    action: AdminAction
    # ISO-8601; pydantic accepts datetime strings natively.
    expires_at: datetime | None = None
    reason: str = Field(min_length=1, max_length=2000)


# ─── Tier / plan reflection (Commercial PRD §4 T-C2) ─────────────────────────


class TierLimitsOut(BaseModel):
    """The §0 limit bundle for a tier, as the app reflects it (Commercial
    PRD §4 T-C2). All numbers are sourced from `billing.tiers` config —
    never hard-coded — so a limit change is a config edit (PRD §5 rule 5).

    ``None`` sentinels mirror `tiers.TierSpec`:
      * ``storage_gb`` / ``concurrent_loops`` None → custom (Team).
      * ``idle_hibernate_minutes`` None → always-warm (also `always_warm`).
      * ``history_days`` None → unlimited (also `unlimited_history`).
    """

    model_config = ConfigDict(extra='forbid')

    storage_gb: int | None = None
    idle_hibernate_minutes: int | None = None
    history_days: int | None = None
    concurrent_loops: int | None = None
    private_mcps: bool
    always_warm: bool
    unlimited_history: bool


class PlanOut(BaseModel):
    """GET /api/billing/me/entitlements response — the caller's current plan
    + limits (Commercial PRD §4 T-C2 / G2).

    Deliberately does NOT expose `stripe_customer_id` / `stripe_subscription_id`:
    the app only needs to *reflect* the plan + limits, never the billing
    identity (PRD §5 rule 3 — entitlements are server-side truth, the app
    reflects). A user with no stored row reads as Free/active (PRD §5 rule 6).
    """

    model_config = ConfigDict(extra='forbid')

    tier: str
    label: str
    status: str
    price_monthly_usd: int | None = None
    price_yearly_usd: int | None = None
    current_period_end: datetime | None = None
    limits: TierLimitsOut
