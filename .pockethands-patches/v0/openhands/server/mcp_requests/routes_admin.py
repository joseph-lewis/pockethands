"""Admin-facing routes for the Request-an-MCP queue (PRD §6.2).

Mounted at `/api/admin/mcp_requests`. The caller must appear in the
`OH_ADMIN_USER_SAFE_IDS` allowlist (the SAME gate billing / `admin_mcp_state`
use — PRD §6.2 "reuse the OH_ADMIN_USER_SAFE_IDS allowlist already used by
admin_mcp_state"). Unlike the user router, the admin list is cross-user: it
returns every user's rows so the admin can triage the whole queue.

`raw_entry_json` may contain a Bearer token / api_key the user pasted from the
blocked entry they tried to add (§4.2). Before any row leaves the server it is
run through `redact_raw_entry`, which masks secret-looking values so the admin
queue never echoes live credentials back over the wire (PRD §8 — "raw_entry_json
may carry secrets; redact before display").

T12 ships the `GET` list endpoint; T13 adds the `PATCH /{id}` triage endpoint
(admin sets `status` + `admin_note`; setting `status` stamps `reviewed_at`).
"""
from __future__ import annotations

import asyncio
import json
import logging
import re

from fastapi import APIRouter, HTTPException, Path, Query, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.mcp_requests import storage
from openhands.server.mcp_requests.config import admin_user_safe_ids
from openhands.server.mcp_requests.schemas import (
    McpRequestList,
    McpRequestResponse,
    RequestStatus,
    UpdateMcpRequest,
)

logger = logging.getLogger(__name__)

_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

REDACTED = '<REDACTED>'

# Dict keys whose VALUE is sensitive and must be masked wholesale, regardless of
# the value's contents (covers `mcpServers.<x>.env.API_KEY`, `headers.Authorization`,
# top-level `token`/`secret`/`password`, etc.).
_SECRET_KEY_RE = re.compile(
    r'(?i)(authorization|api[_-]?key|apikey|access[_-]?key|secret|password|'
    r'passwd|token|bearer|client[_-]?secret|x[_-]?api[_-]?key)'
)

# Inline `Bearer <token>` occurrences inside any string value / non-JSON blob.
_BEARER_RE = re.compile(r'(?i)\bbearer\s+[A-Za-z0-9._\-]+')

admin_router = APIRouter(
    prefix='/api/admin/mcp_requests',
    tags=['mcp-requests-admin'],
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


def _redact_scalar(value: str) -> str:
    """Mask inline `Bearer <token>` runs inside an otherwise-shown string."""
    return _BEARER_RE.sub(REDACTED, value)


def _redact_json(node: object) -> object:
    """Recursively mask secret-keyed values within a parsed JSON structure."""
    if isinstance(node, dict):
        out: dict[str, object] = {}
        for key, val in node.items():
            if isinstance(key, str) and _SECRET_KEY_RE.search(key):
                out[key] = REDACTED
            else:
                out[key] = _redact_json(val)
        return out
    if isinstance(node, list):
        return [_redact_json(item) for item in node]
    if isinstance(node, str):
        return _redact_scalar(node)
    return node


def redact_raw_entry(raw: str | None) -> str | None:
    """Mask secret-looking values in a pasted MCP entry before it's returned.

    The entry is best-effort parsed as JSON so structural keys (env vars,
    `Authorization` headers, `token`/`secret`/`password` fields) get masked
    precisely. If it isn't valid JSON, fall back to a flat `Bearer <x>` scrub
    so a stray token in free text is still caught. Never raises — redaction
    failure must not break the admin queue.
    """
    if raw is None:
        return None
    try:
        parsed = json.loads(raw)
    except (ValueError, TypeError):
        return _redact_scalar(raw)
    redacted = _redact_json(parsed)
    return json.dumps(redacted)


def _to_response(row: dict[str, object]) -> McpRequestResponse:
    return McpRequestResponse(
        id=str(row['id']),
        user_safe_id=str(row['user_safe_id']),
        mcp_name=str(row['mcp_name']),
        source_info=str(row['source_info']),
        transport_hint=row['transport_hint'],  # type: ignore[arg-type]
        reason=row['reason'],  # type: ignore[arg-type]
        raw_entry_json=redact_raw_entry(row['raw_entry_json']),  # type: ignore[arg-type]
        status=str(row['status']),  # type: ignore[arg-type]
        created_at=row['created_at'],  # type: ignore[arg-type]
        reviewed_at=row['reviewed_at'],  # type: ignore[arg-type]
        admin_note=row['admin_note'],  # type: ignore[arg-type]
    )


def _do_list(*, status: str | None) -> list[dict[str, object]]:
    factory = storage.get_session_factory()
    with factory() as session:
        # user_safe_id omitted → cross-user list (admin view, PRD §6.2).
        return storage.list_requests(session, status=status)


def _do_update(
    *, request_id: str, status: str | None, admin_note: str | None,
) -> dict[str, object] | None:
    factory = storage.get_session_factory()
    with factory() as session:
        return storage.update_request(
            session,
            request_id=request_id,
            status=status,
            admin_note=admin_note,
        )


@admin_router.get('')
async def list_requests(
    request: Request,
    status: RequestStatus | None = Query(
        default=None,
        description='Filter by request status (new/reviewing/accepted/rejected).',
    ),
) -> McpRequestList:
    admin_safe_id = await _require_admin_safe_id(request)
    rows = await asyncio.to_thread(_do_list, status=status)
    logger.info(
        'mcp_requests.admin: admin=%s listed %d request(s) status=%s',
        admin_safe_id, len(rows), status or 'all',
    )
    return McpRequestList(requests=[_to_response(r) for r in rows])


@admin_router.patch('/{request_id}')
async def update_request(
    request: Request,
    body: UpdateMcpRequest,
    request_id: str = Path(description='The mcp_request id to triage.'),
) -> McpRequestResponse:
    """Admin triage: set `status` and/or `admin_note` on one request.

    Setting `status` stamps `reviewed_at` server-side (PRD §6.2). An empty
    patch (neither field provided) is rejected 400. 404 if the id is unknown.
    """
    admin_safe_id = await _require_admin_safe_id(request)
    if body.status is None and body.admin_note is None:
        raise HTTPException(400, 'patch must set status and/or admin_note')
    row = await asyncio.to_thread(
        _do_update,
        request_id=request_id,
        status=body.status,
        admin_note=body.admin_note,
    )
    if row is None:
        raise HTTPException(404, 'mcp_request not found')
    logger.info(
        'mcp_requests.admin: admin=%s patched request=%s status=%s note=%s',
        admin_safe_id,
        request_id,
        body.status or '(unchanged)',
        'set' if body.admin_note is not None else '(unchanged)',
    )
    return _to_response(row)
