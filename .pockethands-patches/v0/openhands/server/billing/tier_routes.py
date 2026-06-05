"""User-facing current-plan route (Commercial Launch PRD §4 T-C2 / G2).

Mounted at ``GET /api/billing/me/entitlements``. Returns the *caller's own*
tier + status + limits (read from the §0 config) and nothing else — never
another user's plan (PRD §5 rule 4 isolation), never the Stripe identity
(PRD §5 rule 3 — the app reflects, the server is the source of truth).

Distinct from `routes_user.py`'s ``/api/users/me/entitlements`` (the per-
*feature* grant list used by the community-MCP gate, a separate PRD §9
subsystem): THIS answers "what plan is the caller on?", THAT answers "does
the caller hold capability Y?". The billing-namespaced prefix keeps the two
from colliding.

Mirrors `routes_user.py`: the same auth + path-safe sanitisation, and the
blocking SQLite read is pushed onto a thread so the event loop never stalls.
A user with no stored row reads as Free/active (PRD §5 rule 6) because
`tier_store.current_tier` synthesises the default.
"""
from __future__ import annotations

import asyncio
import re

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.billing import tier_store
from openhands.server.billing.schemas import PlanOut, TierLimitsOut
from openhands.server.billing.tiers import get_tier_spec

_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

tier_router = APIRouter(
    prefix='/api/billing/me',
    tags=['billing-plan'],
)


def _sanitize_user_safe_id(user_id: str) -> str | None:
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r'[^A-Za-z0-9-]', '-', user_id)[:32]
    if not _USER_SAFE_ID_RE.fullmatch(safe):
        return None
    return safe


async def _require_user_safe_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    safe = _sanitize_user_safe_id(user_id)
    if safe is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')
    return safe


def _to_plan_out(row: dict[str, object]) -> PlanOut:
    """Marshal a `tier_store` row + its `tiers` spec into the wire shape.

    The stored row owns ``tier`` / ``status`` / ``current_period_end``; the
    static §0 config owns the prices + limits. Stripe ids on the row are
    deliberately dropped here (not in `PlanOut`).
    """
    spec = get_tier_spec(str(row['tier']))
    return PlanOut(
        tier=spec.tier.value,
        label=spec.label,
        status=str(row['status']),
        price_monthly_usd=spec.price_monthly_usd,
        price_yearly_usd=spec.price_yearly_usd,
        current_period_end=row['current_period_end'],  # type: ignore[arg-type]
        limits=TierLimitsOut(
            storage_gb=spec.storage_gb,
            idle_hibernate_minutes=spec.idle_hibernate_minutes,
            history_days=spec.history_days,
            concurrent_loops=spec.concurrent_loops,
            private_mcps=spec.private_mcps,
            always_warm=spec.always_warm,
            unlimited_history=spec.unlimited_history,
        ),
    )


@tier_router.get('/entitlements')
async def get_my_plan(request: Request) -> PlanOut:
    user_safe_id = await _require_user_safe_id(request)

    def _do_read() -> PlanOut:
        row = tier_store.current_tier(user_safe_id)
        return _to_plan_out(row)

    return await asyncio.to_thread(_do_read)
