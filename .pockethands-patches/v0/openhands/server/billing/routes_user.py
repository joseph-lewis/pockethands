"""User-facing entitlement route (PRD §9.5).

Mounted at `/api/users/me/entitlements`. Returns the caller's own rows
only — never leaks another user's entitlements (PRD §9.5 / §9.7 isolation
test).
"""
from __future__ import annotations

import asyncio
import re

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.billing import storage
from openhands.server.billing.schemas import EntitlementList, EntitlementOut

_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

user_router = APIRouter(
    prefix='/api/users/me',
    tags=['billing-user'],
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


def _to_out(row: dict[str, object]) -> EntitlementOut:
    return EntitlementOut(
        name=str(row['entitlement']),
        granted_at=row['granted_at'],  # type: ignore[arg-type]
        expires_at=row['expires_at'],  # type: ignore[arg-type]
        source=str(row['source']),  # type: ignore[arg-type]
        stripe_subscription_id=row['stripe_subscription_id'],  # type: ignore[arg-type]
        stripe_customer_id=row['stripe_customer_id'],  # type: ignore[arg-type]
        last_updated_at=row['last_updated_at'],  # type: ignore[arg-type]
    )


@user_router.get('/entitlements')
async def list_my_entitlements(request: Request) -> EntitlementList:
    user_safe_id = await _require_user_safe_id(request)

    def _do_list() -> EntitlementList:
        factory = storage.get_session_factory()
        with factory() as session:
            rows = storage.list_entitlements(
                session, user_safe_id=user_safe_id,
            )
        return EntitlementList(entitlements=[_to_out(r) for r in rows])

    return await asyncio.to_thread(_do_list)
