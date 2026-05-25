"""User-facing routes for the community MCP submission flow (PRD §4.1–§4.4).

Mounted at `/api/users/me/mcp-community`. Every endpoint is scoped to
the authenticated caller's `user_safe_id` — never returns or mutates
another user's row (PRD §6 isolation requirements).

The route handlers themselves stay thin: parse → validate → delegate to
`storage`. The filesystem-heavy validator pass and SQLite I/O run in a
worker thread so the asyncio loop stays responsive (same pattern as
`mcp_opt_ins/router.py`).
"""
from __future__ import annotations

import asyncio
import logging
import re

from fastapi import APIRouter, HTTPException, Request

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.mcp_community import storage
from openhands.server.mcp_community.community_validator import (
    validate_community_yaml,
)
from openhands.server.mcp_community.config import (
    MAX_PENDING_PER_USER,
    MAX_YAML_BYTES,
    can_submit,
)
from openhands.server.mcp_community.schemas import (
    SubmissionDetail,
    SubmissionList,
    SubmissionSummary,
    SubmitRequest,
    SubmitResponse,
)

logger = logging.getLogger(__name__)

_USER_SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

user_router = APIRouter(
    prefix='/api/users/me/mcp-community',
    tags=['mcp-community-user'],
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


def _to_summary(row: dict[str, object]) -> SubmissionSummary:
    return SubmissionSummary(
        id=str(row['id']),
        name=str(row['name']),
        status=str(row['status']),  # type: ignore[arg-type]
        submitted_at=row['submitted_at'],  # type: ignore[arg-type]
        reviewed_at=row['reviewed_at'],  # type: ignore[arg-type]
        reviewer_safe_id=row['reviewer_safe_id'],  # type: ignore[arg-type]
        review_notes=row['review_notes'],  # type: ignore[arg-type]
    )


def _to_detail(row: dict[str, object]) -> SubmissionDetail:
    summary = _to_summary(row)
    return SubmissionDetail(**summary.model_dump(), yaml_body=str(row['yaml_body']))


def _do_submit(
    *,
    user_safe_id: str,
    yaml_body: str,
) -> tuple[int, dict[str, object]]:
    """Body of POST /submissions, designed to run off the event loop.

    Returns `(http_status, body)` — the route adapter turns this into the
    final Response.
    """
    factory = storage.get_session_factory()
    with factory() as session:
        # Pre-pull names already in flight so the community validator can
        # flag a collision before we touch the row table.
        names = storage.pending_names(session)
        parsed, errors = validate_community_yaml(
            yaml_body, pending_names=names,
        )
        if errors or parsed is None:
            return 422, {'errors': errors}

        name = parsed['name']
        try:
            row = storage.create_submission(
                session,
                submitter_safe_id=user_safe_id,
                name=name,
                yaml_body=yaml_body,
                max_pending=MAX_PENDING_PER_USER,
            )
        except storage.PendingLimitExceeded as exc:
            return 429, {'detail': str(exc)}

    body = SubmitResponse(
        id=str(row['id']),
        name=str(row['name']),
        status=str(row['status']),  # type: ignore[arg-type]
        submitted_at=row['submitted_at'],  # type: ignore[arg-type]
    )
    return 201, body.model_dump(mode='json')


@user_router.post('/submissions')
async def submit(
    payload: SubmitRequest,
    request: Request,
) -> dict[str, object]:
    user_safe_id = await _require_user_safe_id(request)
    if not can_submit(user_safe_id):
        raise HTTPException(
            403,
            'community submissions are closed beta — set '
            'OH_MCP_COMMUNITY_SUBMITTERS to include your user_safe_id',
        )
    if len(payload.yaml_body.encode('utf-8')) > MAX_YAML_BYTES:
        raise HTTPException(413, f'yaml_body exceeds {MAX_YAML_BYTES} bytes')

    status, body = await asyncio.to_thread(
        _do_submit,
        user_safe_id=user_safe_id,
        yaml_body=payload.yaml_body,
    )
    if status >= 400:
        raise HTTPException(status_code=status, detail=body)
    return body


@user_router.get('/submissions')
async def list_my_submissions(request: Request) -> SubmissionList:
    user_safe_id = await _require_user_safe_id(request)

    def _do_list() -> SubmissionList:
        factory = storage.get_session_factory()
        with factory() as session:
            rows = storage.list_submissions(
                session, submitter_safe_id=user_safe_id,
            )
        return SubmissionList(submissions=[_to_summary(r) for r in rows])

    return await asyncio.to_thread(_do_list)


@user_router.get('/submissions/{submission_id}')
async def get_my_submission(
    submission_id: str,
    request: Request,
) -> SubmissionDetail:
    user_safe_id = await _require_user_safe_id(request)

    def _do_get() -> dict[str, object] | None:
        factory = storage.get_session_factory()
        with factory() as session:
            return storage.get_submission(
                session,
                submission_id,
                submitter_safe_id=user_safe_id,
            )

    row = await asyncio.to_thread(_do_get)
    if row is None:
        raise HTTPException(404, 'submission not found')
    return _to_detail(row)


@user_router.delete('/submissions/{submission_id}')
async def withdraw_my_submission(
    submission_id: str,
    request: Request,
) -> dict[str, str]:
    user_safe_id = await _require_user_safe_id(request)

    def _do_withdraw() -> tuple[dict[str, object] | None, str | None]:
        factory = storage.get_session_factory()
        with factory() as session:
            return storage.withdraw_submission(
                session,
                submission_id,
                submitter_safe_id=user_safe_id,
            )

    row, err = await asyncio.to_thread(_do_withdraw)
    if err == 'not_found' or row is None:
        raise HTTPException(404, 'submission not found')
    if err == 'not_pending':
        raise HTTPException(
            409, f"cannot withdraw — submission is {row['status']}"
        )
    logger.info(
        'mcp_community: user=%s withdrew submission=%s',
        user_safe_id, submission_id,
    )
    return {'status': 'withdrawn'}
