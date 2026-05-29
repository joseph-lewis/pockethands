"""User-facing routes for the Request-an-MCP flow (PRD §6.1–§6.2).

Mounted at `/api/users/me/mcp_requests`. Every endpoint is scoped to the
authenticated caller's `user_safe_id` — a user may only create + see their
OWN requests (PRD §6.2 isolation). The admin cross-user list / triage lives
in a separate admin router (T12/T13).

`POST` is rate-limited to `config.rate_limit_per_day()` rows per rolling 24h
window per user (PRD §6.2 "≤10/day/user"). The count + insert run inside one
session in a worker thread so the asyncio loop stays responsive (same pattern
as `mcp_community/routes_user.py`).
"""
from __future__ import annotations

import asyncio
import logging
import re
from datetime import timedelta

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.mcp_requests import storage
from openhands.server.mcp_requests.config import (
    RATE_LIMIT_WINDOW_SECONDS,
    rate_limit_per_day,
)
from openhands.server.mcp_requests.models import utc_now
from openhands.server.mcp_requests.schemas import (
    CreateMcpRequest,
    McpRequestResponse,
)

logger = logging.getLogger(__name__)

_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

user_router = APIRouter(
    prefix='/api/users/me/mcp_requests',
    tags=['mcp-requests-user'],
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


def _to_response(row: dict[str, object]) -> McpRequestResponse:
    return McpRequestResponse(
        id=str(row['id']),
        user_safe_id=str(row['user_safe_id']),
        mcp_name=str(row['mcp_name']),
        source_info=str(row['source_info']),
        transport_hint=row['transport_hint'],  # type: ignore[arg-type]
        reason=row['reason'],  # type: ignore[arg-type]
        raw_entry_json=row['raw_entry_json'],  # type: ignore[arg-type]
        status=str(row['status']),  # type: ignore[arg-type]
        created_at=row['created_at'],  # type: ignore[arg-type]
        reviewed_at=row['reviewed_at'],  # type: ignore[arg-type]
        admin_note=row['admin_note'],  # type: ignore[arg-type]
    )


def _do_create(
    *,
    user_safe_id: str,
    payload: CreateMcpRequest,
) -> tuple[int, dict[str, object] | None]:
    """Body of POST, designed to run off the event loop.

    Enforces the per-user rate limit and inserts a `new` row in one session.
    Returns `(http_status, row_or_none)` — `None` row means the rate limit
    tripped (429).
    """
    limit = rate_limit_per_day()
    since = utc_now() - timedelta(seconds=RATE_LIMIT_WINDOW_SECONDS)
    factory = storage.get_session_factory()
    with factory() as session:
        recent = storage.count_requests_since(
            session, user_safe_id=user_safe_id, since=since,
        )
        if recent >= limit:
            return 429, None
        row = storage.insert_request(
            session,
            user_safe_id=user_safe_id,
            mcp_name=payload.mcp_name,
            source_info=payload.source_info,
            transport_hint=payload.transport_hint,
            reason=payload.reason,
            raw_entry_json=payload.raw_entry_json,
        )
    return 201, row


@user_router.post('', status_code=201)
async def create_request(
    payload: CreateMcpRequest,
    request: Request,
) -> McpRequestResponse:
    user_safe_id = await _require_user_safe_id(request)

    status, row = await asyncio.to_thread(
        _do_create,
        user_safe_id=user_safe_id,
        payload=payload,
    )
    if status == 429 or row is None:
        raise HTTPException(
            429,
            f'rate limit exceeded — at most {rate_limit_per_day()} MCP '
            'requests per day',
        )
    logger.info(
        'mcp_requests: user=%s submitted request=%s name=%s',
        user_safe_id, row['id'], row['mcp_name'],
    )
    return _to_response(row)
