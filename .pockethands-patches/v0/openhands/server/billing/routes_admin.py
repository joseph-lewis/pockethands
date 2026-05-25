"""Admin entitlement route (PRD §9.6).

Mounted at `/api/v1/admin/entitlements/{user_safe_id}`. Caller must
appear in `OH_ADMIN_USER_SAFE_IDS` (default `joseph-lewis`). Grants and
revokes are logged so the audit trail is in journal + DB.

Used for support cases ("I paid but my account didn't unlock"), comping
early users, and revoking abuse.
"""
from __future__ import annotations

import asyncio
import logging
import re

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.billing import storage
from openhands.server.billing.config import admin_user_safe_ids
from openhands.server.billing.models import SOURCE_ADMIN
from openhands.server.billing.schemas import (
    AdminEntitlementRequest,
    EntitlementOut,
)

logger = logging.getLogger(__name__)

_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

admin_router = APIRouter(
    prefix='/api/v1/admin/entitlements',
    tags=['billing-admin'],
)


def _sanitize_user_safe_id(user_id: str) -> str | None:
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r'[^A-Za-z0-9-]', '-', user_id)[:32]
    if not _USER_SAFE_ID_RE.fullmatch(safe):
        return None
    return safe


async def _require_admin_safe_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    safe = _sanitize_user_safe_id(user_id)
    if safe is None:
        raise HTTPException(400, 'caller identity cannot be made path-safe')
    if safe not in admin_user_safe_ids():
        raise HTTPException(403, 'admin access required')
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


@admin_router.post('/{target_user_safe_id}')
async def grant_or_revoke(
    target_user_safe_id: str,
    payload: AdminEntitlementRequest,
    request: Request,
) -> EntitlementOut:
    admin_safe_id = await _require_admin_safe_id(request)
    target = _sanitize_user_safe_id(target_user_safe_id)
    if target is None:
        raise HTTPException(400, 'target user_safe_id is not path-safe')

    def _do_action() -> tuple[int, dict[str, object] | None]:
        factory = storage.get_session_factory()
        with factory() as session:
            if payload.action == 'grant':
                granted = storage.upsert_entitlement(
                    session,
                    user_safe_id=target,
                    entitlement=payload.entitlement,
                    source=SOURCE_ADMIN,
                    expires_at=payload.expires_at,
                )
                return 200, granted
            # revoke
            revoked = storage.revoke_entitlement(
                session,
                user_safe_id=target,
                entitlement=payload.entitlement,
            )
            if revoked is None:
                return 404, None
            return 200, revoked

    status, row = await asyncio.to_thread(_do_action)
    if status == 404 or row is None:
        raise HTTPException(404, 'entitlement not found')
    logger.info(
        'billing.admin: admin=%s %s entitlement=%s for user=%s reason=%r',
        admin_safe_id, payload.action, payload.entitlement,
        target, payload.reason,
    )
    return _to_out(row)
