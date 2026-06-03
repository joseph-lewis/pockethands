"""FastAPI router for the conversation git-conflict surface (PRD §6/§7).

PRD: ``.ralph/prd.md`` (GoCode Notify Pull-Before-Push + AI-Solve) §4 (the
persisted ``conversation_conflict`` record), §6 (the in-chat conflict banner +
Acknowledge / AI-Solve actions), §7 (the two NEW endpoints this module mounts):

* ``GET  /api/v1/git/conflict?conversation_id=…`` → the live conflict record or none.
* ``POST /api/v1/git/conflict/acknowledge`` ``{conversation_id}`` → mark
  ``acknowledged`` (the user will resolve manually); the banner clears.

The ``POST /api/v1/git/ai-resolve-conflict`` endpoint (§5) is a SEPARATE later
task and is intentionally not part of this module.

Per-user isolation (PRD §G* / the Notify §0.4 posture this overlay inherits): a
conflict belongs to exactly one user; every query filters by the auth-resolved
``user_id`` (resolved from a ``gck_…`` push key OR the OpenHands JWT via the
shared :func:`notify_routes._require_notify_user` dependency), NEVER a
body/query-supplied id. Request bodies are ``extra="forbid"`` so a smuggled
``user_id`` is a 422 before the handler runs and is never read regardless.

Wiring mirrors ``notify_routes``: this router imports the SAME
``get_session_factory`` dependency object from ``openhands.server.push.routes``
that the push-dispatcher lifespan already binds, so the app factory just
``include_router``s it. Tests inject a SQLite-backed factory via
``app.dependency_overrides[get_session_factory]`` and monkeypatch
``get_user_auth`` on ``notify_routes`` (the JWT seam the auth dependency uses).
"""

from __future__ import annotations

import asyncio
import json
import logging
from datetime import datetime, timezone
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy.orm import Session, sessionmaker

from .models import (
    CONFLICT_STATUS_ACKNOWLEDGED,
    CONFLICT_STATUS_OPEN,
    ConversationConflict,
)
from .notify_routes import _require_notify_user
from .routes import get_session_factory


logger = logging.getLogger(__name__)

conflict_router = APIRouter(prefix="/api/v1/git", tags=["git-conflict"])


# --------------------------------------------------------------------------
# Request / response schemas (extra="forbid" everywhere — isolation posture)
# --------------------------------------------------------------------------


class ConflictRecord(BaseModel):
    """The §4 conflict record as the app's banner consumes it (PRD §6)."""

    model_config = ConfigDict(extra="forbid")

    conversation_id: str
    status: str
    repo_key: Optional[str] = None
    branch: Optional[str] = None
    remote: Optional[str] = None
    conflicting_files: list[str] = Field(default_factory=list)
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None


class ConflictResponse(BaseModel):
    """``GET /conflict`` envelope — ``conflict`` is null when there is no live one."""

    model_config = ConfigDict(extra="forbid")

    conflict: Optional[ConflictRecord] = None


class AcknowledgeRequest(BaseModel):
    """Body for ``POST /conflict/acknowledge`` (PRD §6 — manual-resolve opt-out)."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    conversation_id: str = Field(min_length=1, max_length=255)


# --------------------------------------------------------------------------
# Endpoints
# --------------------------------------------------------------------------


@conflict_router.get("/conflict", response_model=ConflictResponse)
async def get_conflict(
    conversation_id: str = Query(..., min_length=1, max_length=255),
    user_id: str = Depends(_require_notify_user),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> ConflictResponse:
    """Return the live conflict record for ``conversation_id`` (or none) (PRD §7).

    Scoped to the auth-resolved ``user_id``: a record owned by another user reads
    as none (no cross-user leak). An ``acknowledged`` record is treated as cleared
    (the banner is gone), so it also reads as none — only ``open``/``resolving``/
    ``resolved`` records are returned so the banner survives an app restart and
    the cold deep-link works (PRD §4/§6).
    """
    record = await asyncio.to_thread(
        _get_active_conflict, session_factory, user_id, conversation_id
    )
    return ConflictResponse(conflict=record)


@conflict_router.post("/conflict/acknowledge", response_model=ConflictRecord)
async def acknowledge_conflict(
    body: AcknowledgeRequest,
    user_id: str = Depends(_require_notify_user),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> ConflictRecord:
    """Mark the caller's conflict ``acknowledged`` — the banner clears (PRD §6).

    404 when there is no conflict for this ``(user_id, conversation_id)`` — a
    record owned by another user is invisible (same per-user isolation as GET),
    so user B can never acknowledge user A's conflict. Idempotent: acknowledging
    an already-acknowledged record returns it unchanged.
    """
    record = await asyncio.to_thread(
        _acknowledge_conflict, session_factory, user_id, body.conversation_id
    )
    if record is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No conflict for conversation")
    return record


# --------------------------------------------------------------------------
# Store helpers (thread-pooled; one short transaction each)
# --------------------------------------------------------------------------


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def _as_aware(dt: Optional[datetime]) -> Optional[datetime]:
    """Stamp a naive datetime (SQLite drops tzinfo on read) as UTC-aware."""
    if dt is not None and dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt


def _loads_files(raw: Optional[str]) -> list[str]:
    """Parse the stored ``conflicting_files_json`` array; tolerate corruption."""
    if not raw:
        return []
    try:
        data = json.loads(raw)
    except (TypeError, ValueError):
        return []
    if not isinstance(data, list):
        return []
    return [str(x) for x in data]


def _to_record(row: ConversationConflict) -> ConflictRecord:
    return ConflictRecord(
        conversation_id=row.conversation_id,
        status=row.status,
        repo_key=row.repo_key,
        branch=row.branch,
        remote=row.remote,
        conflicting_files=_loads_files(row.conflicting_files_json),
        created_at=_as_aware(row.created_at),
        updated_at=_as_aware(row.updated_at),
    )


def record_conflict(
    session_factory: sessionmaker[Session],
    *,
    user_id: str,
    conversation_id: str,
    repo_key: Optional[str] = None,
    branch: Optional[str] = None,
    remote: Optional[str] = None,
    conflicting_files: Optional[list[str]] = None,
) -> ConflictRecord:
    """Upsert an ``open`` conflict record for ``conversation_id`` (PRD §4).

    The §4 persistence the sandbox auto-push conflict seam wires into (and the
    record-lifecycle tests drive directly). ``conversation_id`` is the PK so a
    re-aborted push for the same conversation REPLACES the row (deduped on the
    record, PRD §R5) and re-opens it: status → ``open``, files/branch/remote
    refreshed, ``created_at`` reset to "now" so the banner reflects the latest
    abort. Per-user isolation: ``user_id`` is stamped from the resolved caller,
    never a client field.
    """
    now = _utcnow()
    files_json = json.dumps([str(f) for f in (conflicting_files or [])])
    with session_factory() as session:
        with session.begin():
            row = session.get(ConversationConflict, conversation_id)
            if row is None:
                row = ConversationConflict(
                    conversation_id=conversation_id,
                    user_id=user_id,
                    repo_key=repo_key,
                    branch=branch,
                    remote=remote,
                    conflicting_files_json=files_json,
                    status=CONFLICT_STATUS_OPEN,
                    created_at=now,
                    updated_at=now,
                )
                session.add(row)
            else:
                row.user_id = user_id
                row.repo_key = repo_key
                row.branch = branch
                row.remote = remote
                row.conflicting_files_json = files_json
                row.status = CONFLICT_STATUS_OPEN
                row.created_at = now
                row.updated_at = now
            session.flush()
            return _to_record(row)


def _get_active_conflict(
    session_factory: sessionmaker[Session],
    user_id: str,
    conversation_id: str,
) -> Optional[ConflictRecord]:
    """Return the live (non-acknowledged) record for the bound user, or None."""
    with session_factory() as session:
        row = session.get(ConversationConflict, conversation_id)
        if (
            row is None
            or row.user_id != user_id
            or row.status == CONFLICT_STATUS_ACKNOWLEDGED
        ):
            return None
        return _to_record(row)


def _acknowledge_conflict(
    session_factory: sessionmaker[Session],
    user_id: str,
    conversation_id: str,
) -> Optional[ConflictRecord]:
    """Mark the bound user's record ``acknowledged``; None when there is none."""
    with session_factory() as session:
        with session.begin():
            row = session.get(ConversationConflict, conversation_id)
            if row is None or row.user_id != user_id:
                return None
            row.status = CONFLICT_STATUS_ACKNOWLEDGED
            row.updated_at = _utcnow()
            session.flush()
            return _to_record(row)


__all__ = [
    "conflict_router",
    "ConflictRecord",
    "ConflictResponse",
    "AcknowledgeRequest",
    "record_conflict",
]
