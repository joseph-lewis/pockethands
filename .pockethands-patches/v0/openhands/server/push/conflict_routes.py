"""FastAPI router for the conversation git-conflict surface (PRD §6/§7).

PRD: ``.ralph/prd.md`` (GoCode Notify Pull-Before-Push + AI-Solve) §4 (the
persisted ``conversation_conflict`` record), §6 (the in-chat conflict banner +
Acknowledge / AI-Solve actions), §7 (the two NEW endpoints this module mounts):

* ``GET  /api/v1/git/conflict?conversation_id=…`` → the live conflict record or none.
* ``POST /api/v1/git/conflict/acknowledge`` ``{conversation_id}`` → mark
  ``acknowledged`` (the user will resolve manually); the banner clears.
* ``POST /api/v1/git/ai-resolve-conflict`` ``{conversation_id, branch, remote}`` →
  run the §5.2 AI-Solve flow (re-create the merge, drive the conversation's AI to
  resolve with no code loss, push on a confident resolution, abort on any
  failure/timeout). The reasoned per-hunk resolution + the safety invariants live
  in :mod:`ai_resolve`; this module mounts the thin async endpoint that resolves
  the caller, persists the §4 status transitions, and wires the sandbox runtime.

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
import dataclasses
import json
import logging
from datetime import datetime, timezone
from typing import Callable, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy.orm import Session, sessionmaker

from .ai_resolve import (
    ConversationRunner,
    ResolveNotice,
    ai_resolve_conflict,
)
from .models import (
    CONFLICT_STATUS_ACKNOWLEDGED,
    CONFLICT_STATUS_OPEN,
    CONFLICT_STATUSES,
    ConversationConflict,
)
from .notify_routes import _require_notify_user
from .routes import get_session_factory
from .sandbox_push import GitRunner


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


class AiResolveRequest(BaseModel):
    """Body for ``POST /ai-resolve-conflict`` (PRD §5.1 trigger).

    The banner sends the conflict's ``conversation_id`` + ``branch`` (+ optional
    ``remote``, defaulting to ``origin``). ``extra="forbid"`` so a smuggled
    ``user_id`` is a 422 before the handler runs (per-user isolation, like the
    other endpoints — the owner is resolved from auth, never the body).
    """

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    conversation_id: str = Field(min_length=1, max_length=255)
    branch: str = Field(min_length=1, max_length=255)
    remote: str = Field(default="origin", min_length=1, max_length=255)


class AiResolveResponse(BaseModel):
    """``POST /ai-resolve-conflict`` envelope — mirrors :class:`ai_resolve.ResolveResult`.

    ``outcome`` is ``resolved`` (merged + pushed), ``resolving`` (the AI asked a
    question; the merge is left in progress, awaiting the user in chat), or
    ``open`` (aborted/failed — tree restored, nothing pushed).
    """

    model_config = ConfigDict(extra="forbid")

    outcome: str
    pushed: bool
    aborted: bool
    branch: str
    remote: str
    marker: Optional[str] = None
    detail: str = ""
    conflicting_files: list[str] = Field(default_factory=list)


@dataclasses.dataclass
class AiResolveRuntime:
    """The live sandbox runtime for one AI-Solve request (resolved per call).

    ``work_dir`` is the conversation's sandbox working copy; ``run_turn`` drives
    the conversation's AI (injects the §5.2 resolution instruction + watches the
    event stream for the terminal marker); ``git`` is an optional injected git
    runner (defaults to a real subprocess runner over ``work_dir``).
    """

    work_dir: str
    run_turn: ConversationRunner
    git: Optional[GitRunner] = None


# Resolves the AI-Solve sandbox runtime for one ``(user_id, conversation_id)``.
# Returns ``None`` when the conversation has no live sandbox to resolve in.
AiResolveRuntimeResolver = Callable[[str, str], Optional[AiResolveRuntime]]


def get_ai_resolve_runtime() -> Optional[AiResolveRuntimeResolver]:
    """Dependency that returns the AI-Solve runtime resolver (PRD §5.2).

    Default: ``None`` — mapping a conversation to its live sandbox ``work_dir`` +
    a real conversation runner (the OpenHands conversation/sandbox manager + the
    Autopilot marker-watcher) is a DEPLOYMENT concern this additive overlay does
    not own. The route returns ``503`` until a deployment overrides this
    dependency (``app.dependency_overrides[get_ai_resolve_runtime] = …``). The
    full §5.2 flow + every safety invariant (never-force, abort-on-failure,
    tree-restored) lives in :func:`ai_resolve.ai_resolve_conflict` and is fully
    exercised by the unit tests with a fake git + a stubbed conversation runner.
    """
    return None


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


@conflict_router.post("/ai-resolve-conflict", response_model=AiResolveResponse)
async def ai_resolve_conflict_route(
    body: AiResolveRequest,
    user_id: str = Depends(_require_notify_user),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
    runtime_resolver: Optional[AiResolveRuntimeResolver] = Depends(get_ai_resolve_runtime),
) -> AiResolveResponse:
    """Run the §5.2 AI-Solve flow for the caller's conflict (PRD §5/§7).

    Guards (per-user isolation, same posture as the other endpoints): the caller
    must OWN a live (non-acknowledged) conflict record for ``conversation_id`` —
    404 otherwise, so user B can never trigger a merge on user A's conversation.
    Returns 503 when the AI-Solve sandbox runtime is not wired for this
    deployment (see :func:`get_ai_resolve_runtime`).

    Status transitions (``resolving`` → ``resolved``/``open``) are persisted on
    the §4 record via :func:`_set_conflict_status` (scoped to the owner). The
    reasoned per-hunk resolution, the never-force push, and the abort-on-failure
    tree restore all live in :func:`ai_resolve.ai_resolve_conflict`.
    """
    # Ownership/existence guard — the caller must own a live conflict here.
    existing = await asyncio.to_thread(
        _get_active_conflict, session_factory, user_id, body.conversation_id
    )
    if existing is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "No conflict for conversation")

    if runtime_resolver is None:
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE, "AI-Solve runtime not configured"
        )
    runtime = runtime_resolver(user_id, body.conversation_id)
    if runtime is None:
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE,
            "No live sandbox for this conversation",
        )

    def _set_status(new_status: str) -> None:
        # Best-effort persist of the §4 status transition, owner-scoped.
        _set_conflict_status(
            session_factory, user_id, body.conversation_id, new_status
        )

    def _notify(notice: ResolveNotice) -> None:
        # Real chat-event + FCM push wiring is a deployment concern; log so the
        # transition is observable. (The success/error copy is owned by the flow.)
        logger.info(
            "ai_resolve: [%s/%s] %s status=%s: %s",
            user_id,
            body.conversation_id,
            notice.kind,
            notice.status,
            notice.message,
        )

    result = await asyncio.to_thread(
        ai_resolve_conflict,
        conversation_id=body.conversation_id,
        user_id=user_id,
        branch=body.branch,
        remote=body.remote,
        work_dir=runtime.work_dir,
        run_turn=runtime.run_turn,
        git=runtime.git,
        set_status=_set_status,
        notify=_notify,
    )
    return AiResolveResponse(
        outcome=result.outcome,
        pushed=result.pushed,
        aborted=result.aborted,
        branch=result.branch,
        remote=result.remote,
        marker=result.marker,
        detail=result.detail,
        conflicting_files=list(result.conflicting_files),
    )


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


def _set_conflict_status(
    session_factory: sessionmaker[Session],
    user_id: str,
    conversation_id: str,
    new_status: str,
) -> Optional[ConflictRecord]:
    """Persist a §5.2 status transition on the bound user's record.

    The AI-Solve flow drives the record through ``resolving`` →
    ``resolved``/``open`` (a subset of :data:`models.CONFLICT_STATUSES`). Returns
    None — never raising — when there is no record for ``(user_id,
    conversation_id)`` (owner isolation) or ``new_status`` is not a known status,
    so the best-effort status seam can't break the resolution.
    """
    if new_status not in CONFLICT_STATUSES:
        logger.warning("conflict: refusing unknown status %r", new_status)
        return None
    with session_factory() as session:
        with session.begin():
            row = session.get(ConversationConflict, conversation_id)
            if row is None or row.user_id != user_id:
                return None
            row.status = new_status
            row.updated_at = _utcnow()
            session.flush()
            return _to_record(row)


__all__ = [
    "conflict_router",
    "ConflictRecord",
    "ConflictResponse",
    "AcknowledgeRequest",
    "AiResolveRequest",
    "AiResolveResponse",
    "AiResolveRuntime",
    "AiResolveRuntimeResolver",
    "get_ai_resolve_runtime",
    "record_conflict",
]
