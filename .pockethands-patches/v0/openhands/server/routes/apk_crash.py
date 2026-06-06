"""FastAPI router for the OPTIONAL server-side crash persist (PRD §3.6, T-RC5).

The Post-Install Runtime-Crash Self-Heal feature is **client-only for v1** — the
phone inlines the crash signature into the Send-to-AI seed and needs no server.
This thin overlay adds the OPTIONAL stretch endpoints so a seeded chat can
reference a STABLE ``crashId`` instead of inlining the whole log tail:

    POST /api/v1/apk/crash            — persist a crash report → {crashId}
    GET  /api/v1/apk/crash/:id        — fetch the caller's OWN crash report

Both are NEW (none exist upstream) — additive overlay code that only takes effect
inside the OpenHands server image once a HUMAN rebuilds the WSL image per runbook
§2.5 (Dockerfile.v53). All the testable logic (id minting, the per-user path
layout, persist/load with owner-scoped isolation, the log-tail cap, the
symbolication seam) lives in ``apk_crash_flow.py`` so it imports + unit-tests
without FastAPI (mirrors how ``apk_build_flow.py`` backs ``routes/apk_build.py``).
This module is the thin web adapter: it derives identity from the JWT, validates
the body (``extra="forbid"`` — a client can NOT smuggle a ``user_id``, PRD §5),
and maps a not-owned/unknown id to a 404 (never cross-user).
"""
from __future__ import annotations

import logging
from typing import Any, Optional

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict

from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth
from openhands.server.routes.apk_crash_flow import (
    CrashError,
    is_valid_crash_id,
    load_crash,
    persist_crash,
    validate_crash_input,
)

logger = logging.getLogger(__name__)

apk_crash_router = APIRouter(prefix='/api/v1/apk', tags=['apk'])


# --------------------------------------------------------------------------
# Auth (mirrors apk_build._require_user_id)
# --------------------------------------------------------------------------


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, 'Missing user identity')
    return user_id


# --------------------------------------------------------------------------
# Request model
# --------------------------------------------------------------------------


class CrashBody(BaseModel):
    """`POST /crash` body — the phone's captured ``ApkCrashReport`` (camelCase).

    ``extra="forbid"`` so a client can NOT smuggle a ``user_id`` (PRD §5): the
    identity is taken from the JWT only. Only ``packageId`` is required; the rest
    of the signature is optional (a SOFT ``unavailable`` report carries little)."""

    model_config = ConfigDict(extra='forbid')

    packageId: str
    availability: Optional[str] = None
    repo: Optional[str] = None
    gitProvider: Optional[str] = None
    ref: Optional[str] = None
    moduleDir: Optional[str] = None
    crashKind: Optional[str] = None
    exceptionClass: Optional[str] = None
    topFrames: Optional[list[str]] = None
    fileLine: Optional[str] = None
    logTail: Optional[str] = None
    pid: Optional[int] = None
    capturedAt: Optional[str] = None


# --------------------------------------------------------------------------
# Endpoints
# --------------------------------------------------------------------------


def _error_response(exc: CrashError) -> JSONResponse:
    return JSONResponse(
        status_code=exc.status, content={'reason': exc.reason, 'detail': exc.detail}
    )


@apk_crash_router.post('/crash')
async def apk_crash_persist(request: Request, body: CrashBody) -> Any:
    """`POST /api/v1/apk/crash` → ``{crashId}`` (PRD §3.6, T-RC5).

    Persists the caller's crash report under their JWT ``sub`` and returns a stable
    ``crashId`` the Send-to-AI seed can reference. Best-effort symbolication runs
    inside ``persist_crash`` (a no-op in v1 — no mapping is retained yet)."""
    user_id = await _require_user_id(request)
    try:
        report = validate_crash_input(body.model_dump(exclude_none=True))
        saved = persist_crash(report, user_id=user_id)
    except CrashError as exc:
        return _error_response(exc)
    return {'crashId': saved.crash_id, 'symbolicated': saved.symbolicated}


@apk_crash_router.get('/crash/{crash_id}')
async def apk_crash_get(request: Request, crash_id: str) -> dict:
    """`GET /api/v1/apk/crash/:id` — the caller's OWN crash report, else 404.

    A ``crashId`` that is not the caller's (or unknown/malformed) reads as 404 —
    never another user's data, never an "exists but forbidden" that would confirm
    the id (PRD §5 isolation)."""
    user_id = await _require_user_id(request)
    if not is_valid_crash_id(crash_id):
        raise HTTPException(404, {'reason': 'no_crash', 'detail': 'unknown crashId'})
    stored = load_crash(user_id, crash_id)
    if stored is None:
        raise HTTPException(404, {'reason': 'no_crash', 'detail': 'unknown crashId'})
    return stored


__all__ = [
    'apk_crash_router',
    'CrashBody',
]
