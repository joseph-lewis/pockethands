"""Admin routes for the community MCP review queue (PRD §4.5–§4.7).

Mounted at `/api/v1/admin/mcp-community`. Every endpoint requires the
caller's `user_safe_id` to appear in `OH_ADMIN_USER_SAFE_IDS`
(default = `joseph-lewis`, same allowlist `mcp_opt_ins` uses). Anonymous
callers get 401, signed-in non-admins get 403.
"""
from __future__ import annotations

import asyncio
import logging
import re
from typing import Any

from fastapi import APIRouter, HTTPException, Query, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.mcp_community import storage
from openhands.server.mcp_community.catalog_writer import approve_submission
from openhands.server.mcp_community.config import admin_user_safe_ids
from openhands.server.mcp_community.models import (
    ALL_STATUSES,
    STATUS_APPROVED,
    STATUS_PENDING,
    STATUS_REJECTED,
)
from openhands.server.mcp_community.schemas import (
    ApproveResponse,
    RejectRequest,
    SubmissionDetail,
    SubmissionList,
    SubmissionSummary,
)

logger = logging.getLogger(__name__)

_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

admin_router = APIRouter(
    prefix='/api/v1/admin/mcp-community',
    tags=['mcp-community-admin'],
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


def _to_summary(row: dict[str, object]) -> SubmissionSummary:
    return SubmissionSummary(
        id=str(row['id']),
        name=str(row['name']),
        status=str(row['status']),  # type: ignore[arg-type]
        submitted_at=row['submitted_at'],  # type: ignore[arg-type]
        reviewed_at=row['reviewed_at'],  # type: ignore[arg-type]
        reviewer_safe_id=row['reviewer_safe_id'],  # type: ignore[arg-type]
        review_notes=row['review_notes'],  # type: ignore[arg-type]
        submitter_safe_id=str(row['submitter_safe_id']),
    )


def _to_detail(row: dict[str, object]) -> SubmissionDetail:
    summary = _to_summary(row)
    return SubmissionDetail(**summary.model_dump(), yaml_body=str(row['yaml_body']))


@admin_router.get('/submissions')
async def list_all_submissions(
    request: Request,
    status: str | None = Query(default=None),
) -> SubmissionList:
    await _require_admin_safe_id(request)
    if status is not None and status not in ALL_STATUSES:
        raise HTTPException(
            400,
            f'unknown status {status!r} — must be one of '
            f'{sorted(ALL_STATUSES)}',
        )

    def _do_list() -> SubmissionList:
        factory = storage.get_session_factory()
        with factory() as session:
            rows = storage.list_submissions(session, status=status)
        return SubmissionList(submissions=[_to_summary(r) for r in rows])

    return await asyncio.to_thread(_do_list)


@admin_router.get('/submissions/{submission_id}')
async def get_one_submission(
    submission_id: str,
    request: Request,
) -> SubmissionDetail:
    await _require_admin_safe_id(request)

    def _do_get() -> dict[str, object] | None:
        factory = storage.get_session_factory()
        with factory() as session:
            return storage.get_submission(session, submission_id)

    row = await asyncio.to_thread(_do_get)
    if row is None:
        raise HTTPException(404, 'submission not found')
    return _to_detail(row)


@admin_router.post('/submissions/{submission_id}/approve')
async def approve(submission_id: str, request: Request) -> ApproveResponse:
    admin_safe_id = await _require_admin_safe_id(request)

    def _do_approve() -> tuple[int, dict[str, Any]]:
        factory = storage.get_session_factory()
        with factory() as session:
            return approve_submission(
                session,
                submission_id,
                reviewer_safe_id=admin_safe_id,
            )

    status, body = await asyncio.to_thread(_do_approve)
    if status >= 400:
        raise HTTPException(status_code=status, detail=body)

    logger.info(
        'mcp_community: admin=%s approved submission=%s',
        admin_safe_id, submission_id,
    )
    return ApproveResponse(
        id=str(body['id']),
        name=str(body['name']),
        status=STATUS_APPROVED,
        catalog_yaml_path=str(body['catalog_yaml_path']),
        reconciler_started=bool(body['reconciler_started']),
    )


@admin_router.post('/submissions/{submission_id}/reject')
async def reject(
    submission_id: str,
    payload: RejectRequest,
    request: Request,
) -> SubmissionDetail:
    admin_safe_id = await _require_admin_safe_id(request)

    def _do_reject() -> dict[str, object] | None:
        factory = storage.get_session_factory()
        with factory() as session:
            existing = storage.get_submission(session, submission_id)
            if existing is None:
                return None
            if existing['status'] != STATUS_PENDING:
                return existing
            return storage.update_status(
                session,
                submission_id,
                new_status=STATUS_REJECTED,
                reviewer_safe_id=admin_safe_id,
                review_notes=payload.reason,
            )

    row = await asyncio.to_thread(_do_reject)
    if row is None:
        raise HTTPException(404, 'submission not found')
    if row['status'] != STATUS_REJECTED:
        raise HTTPException(
            409,
            f"cannot reject — submission is {row['status']}",
        )
    logger.info(
        'mcp_community: admin=%s rejected submission=%s',
        admin_safe_id, submission_id,
    )
    return _to_detail(row)
