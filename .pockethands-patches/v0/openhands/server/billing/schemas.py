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
