"""FastAPI router for IDE chat sync — the read-only external-transcript surface.

PRD: ``docs/FUTURE_PRD_IDE_CHAT_LINK.md`` (2026-06-04 architecture decision).
This is the SERVER half of the optional ``@trygocode/sync`` companion: it
accepts a single current-IDE-session transcript (api-key authed, headless CLI),
stores it per-user-isolated, and lets the phone app list + read it (JWT authed),
plus a tiny per-user opt-in gate (``ideChatSync.enabled``) the companion checks
before uploading.

Isolation (mirrors ``notify_routes`` exactly — PRD §0.4):
- Upload is authed by the SHARED ``gck_…`` push key → its bound ``user_id`` via
  :func:`notify_routes._require_api_key_user`. The body cannot supply a user id
  (``extra="forbid"``) and one is never read.
- The gate read/write is dual-authed (gck OR JWT) via this module's local
  :func:`_require_sync_user` (tries the api-key path, then the JWT path), so the
  CLI can READ its own gate and the app can WRITE it.
- List/read/delete are JWT-authed (the app) via
  :func:`notify_routes._require_user_id`; every query filters by the
  auth-resolved ``user_id`` so a cross-user read is invisible (404), never
  leaked.

Beta gating (PRD "Access gating"): a feature flag ``_ide_chat_link_entitled``
currently returns ``True`` for everyone (beta). The ``# TODO(paywall)`` marker
at that one gate site is the single place to restrict to subscribers post-beta.

This router shares the SAME process-wide session factory the push + notify
routers bind via ``_ph_configure_push_router`` — no extra lifespan wiring.
"""

from __future__ import annotations

import asyncio
import json
import logging
from datetime import datetime, timezone
from typing import Any, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Path, Request, status
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, sessionmaker

from .models import ExternalTranscript, IdeChatSyncSettings
from .notify_routes import (
    _require_api_key_user,
    _require_user_id,
)
from .routes import get_session_factory


async def _require_sync_user(
    request: Request,
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> str:
    """Resolve the caller's ``user_id`` from EITHER auth path (gck key OR JWT).

    The ``/settings`` gate is hit by BOTH callers: the ``@trygocode/sync`` CLI
    presents its scoped ``gck_…`` api-key (Bearer) to decide whether to upload,
    and the Flutter app presents its JWT to render/toggle the switch. We try the
    api-key path first (cheap hash lookup, no JWT verify), then fall back to the
    JWT path. A 401 from BOTH means no valid identity -> 401. This is a
    self-contained dual-path resolver so this router does not depend on helpers
    that may not be present in older deployed ``notify_routes`` revisions.

    ``session_factory`` is injected by FastAPI (so this works as a ``Depends``);
    we forward it explicitly to ``_require_api_key_user`` because calling that
    helper as a plain function would otherwise leave its own ``Depends`` default
    unresolved.
    """
    # Try the gck api-key path first (Authorization: Bearer gck_…).
    try:
        return await _require_api_key_user(request, session_factory=session_factory)
    except HTTPException:
        pass
    # Fall back to the JWT path (raises 401 itself on missing/invalid).
    return await _require_user_id(request)


logger = logging.getLogger(__name__)

ide_chats_router = APIRouter(prefix="/api/v1/ide-chats", tags=["ide-chats"])


# --------------------------------------------------------------------------
# Policy knobs
# --------------------------------------------------------------------------

# Hard server-side cap on a single uploaded transcript (defence in depth — the
# CLI also size-caps client-side). Rejects with 413 above this.
MAX_MESSAGES = 2000
MAX_TRANSCRIPT_BYTES = 1_500_000  # ~1.5 MB serialized messages

SyncSourceLit = Literal["cursor", "claude_code", "opencode"]
SyncStatusLit = Literal["finished", "error", "awaiting_input", "halted"]


def _ide_chat_link_entitled(_user_id: str) -> bool:
    """Beta entitlement gate (PRD "Access gating").

    # TODO(paywall): restrict to subscribers post-beta. During beta this returns
    True for everyone so we can dogfood the pipeline. This is the SINGLE gate
    site referenced by the PRD — flip the body to an entitlement check here.
    """
    return True


# --------------------------------------------------------------------------
# Schemas (extra="forbid" everywhere — isolation contract)
# --------------------------------------------------------------------------


class TranscriptMessageModel(BaseModel):
    model_config = ConfigDict(extra="forbid")

    role: Literal["user", "assistant", "system", "tool"]
    content: str = Field(max_length=200_000)
    ts: Optional[str] = Field(default=None, max_length=64)


class UploadRequest(BaseModel):
    """Body for ``POST /ide-chats/upload`` (api-key authed, current session)."""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    external_chat_id: str = Field(min_length=8, max_length=64, pattern=r"^[0-9a-f]+$")
    source: SyncSourceLit
    ide_session_id: str = Field(min_length=1, max_length=255)
    workspace_path: str = Field(min_length=1, max_length=1024)
    project: Optional[str] = Field(default=None, max_length=255)
    title: Optional[str] = Field(default=None, max_length=512)
    status: SyncStatusLit = "finished"
    messages: list[TranscriptMessageModel] = Field(default_factory=list)
    autopilot: bool = Field(default=False, description="True when session originated from an autonomous loop (Ralph/Homer).")
    repo_key: Optional[str] = Field(default=None, max_length=64, description="16-hex stable key or local:<basename>")
    repo_label: Optional[str] = Field(default=None, max_length=512, description="Friendly owner/repo or basename")
    git_provider: Optional[str] = Field(default=None, max_length=32, description="'github' | 'gitlab' | null")
    branch: Optional[str] = Field(default=None, max_length=255, description="Branch name from git rev-parse --abbrev-ref HEAD")
    synced: Optional[bool] = Field(default=None, description="True when derived from an origin remote")


class UploadResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    ok: bool
    external_chat_id: str


class SyncSettingsResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    enabled: bool


class SyncSettingsPutRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    enabled: bool


class IdeChatSummary(BaseModel):
    model_config = ConfigDict(extra="forbid")

    external_chat_id: str
    source: str
    project: Optional[str] = None
    title: Optional[str] = None
    status: str
    message_count: int
    updated_at: Optional[datetime] = None
    autopilot: bool = False
    repo_key: Optional[str] = None
    repo_label: Optional[str] = None
    branch: Optional[str] = None


class IdeChatDetail(BaseModel):
    model_config = ConfigDict(extra="forbid")

    external_chat_id: str
    source: str
    ide_session_id: str
    workspace_path: str
    project: Optional[str] = None
    title: Optional[str] = None
    status: str
    messages: list[TranscriptMessageModel]
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None
    autopilot: bool = False
    repo_key: Optional[str] = None
    repo_label: Optional[str] = None
    git_provider: Optional[str] = None
    branch: Optional[str] = None
    synced: Optional[bool] = None


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def _as_aware(dt: Optional[datetime]) -> Optional[datetime]:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt


# --------------------------------------------------------------------------
# Endpoints
# --------------------------------------------------------------------------


@ide_chats_router.get("/settings", response_model=SyncSettingsResponse)
async def get_sync_settings(
    user_id: str = Depends(_require_sync_user),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> SyncSettingsResponse:
    """Return the caller's ``ideChatSync.enabled`` gate (dual-authed).

    The ``@trygocode/sync`` CLI reads this (gck key) to decide whether to upload;
    the app reads it (JWT) to render the toggle. Default OFF — a user with no row
    yet is reported ``enabled: false`` (fail-closed).
    """
    enabled = await asyncio.to_thread(_read_sync_enabled, session_factory, user_id)
    return SyncSettingsResponse(enabled=enabled)


@ide_chats_router.put("/settings", response_model=SyncSettingsResponse)
async def put_sync_settings(
    body: SyncSettingsPutRequest,
    user_id: str = Depends(_require_sync_user),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> SyncSettingsResponse:
    """Upsert the caller's ``ideChatSync.enabled`` gate (dual-authed).

    Universal cross-device setting (PRD): toggling on one device persists
    server-side so every device reflects it. ``extra="forbid"`` blocks a
    smuggled ``user_id``; identity is the auth-resolved one only.
    """
    enabled = await asyncio.to_thread(
        _write_sync_enabled, session_factory, user_id, body.enabled
    )
    return SyncSettingsResponse(enabled=enabled)


@ide_chats_router.post("/upload", response_model=UploadResponse)
async def upload_transcript(
    body: UploadRequest,
    user_id: str = Depends(_require_api_key_user),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> UploadResponse:
    """Upsert ONE current-IDE-session transcript for the key's bound user.

    API-key authed (the headless companion). The ``user_id`` comes ONLY from the
    key→user binding; the body cannot supply one. Upserts on
    ``(user_id, external_chat_id)`` so re-syncing the same IDE session UPDATES in
    place (no duplicate chats). Refuses (403) when the per-user gate is OFF —
    defence in depth even though the CLI also gates client-side — and (413) when
    the transcript exceeds the server cap.
    """
    # TODO(paywall): the beta entitlement currently returns True for everyone.
    if not _ide_chat_link_entitled(user_id):
        raise HTTPException(
            status.HTTP_402_PAYMENT_REQUIRED,
            "IDE chat link requires a subscription",
        )

    # Server-side gate (fail-closed): never store a transcript for a user who
    # has not opted in, even if a stale CLI uploads.
    enabled = await asyncio.to_thread(_read_sync_enabled, session_factory, user_id)
    if not enabled:
        raise HTTPException(
            status.HTTP_403_FORBIDDEN, "IDE chat sync is disabled for this user"
        )

    if len(body.messages) > MAX_MESSAGES:
        raise HTTPException(
            status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, "too many messages"
        )
    messages_json = json.dumps([m.model_dump() for m in body.messages])
    if len(messages_json.encode("utf-8")) > MAX_TRANSCRIPT_BYTES:
        raise HTTPException(
            status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, "transcript too large"
        )

    await asyncio.to_thread(
        _upsert_transcript, session_factory, user_id, body, messages_json
    )
    return UploadResponse(ok=True, external_chat_id=body.external_chat_id)


@ide_chats_router.get("", response_model=list[IdeChatSummary])
async def list_ide_chats(
    repo_key: Optional[str] = None,
    repo_label: Optional[str] = None,
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> list[IdeChatSummary]:
    """List the caller's synced IDE chats, newest first (JWT authed, app).

    Supports optional repo_key/repo_label filters for listing chats under a specific project.

    # TODO(paywall): non-entitled users should get an upsell instead post-beta.
    """
    rows = await asyncio.to_thread(_list_transcripts, session_factory, user_id, repo_key, repo_label)
    return [
        IdeChatSummary(
            external_chat_id=r_id,
            source=r_source,
            project=r_project,
            title=r_title,
            status=r_status,
            message_count=r_count,
            updated_at=_as_aware(r_updated),
            autopilot=r_autopilot,
            repo_key=r_repo_key,
            repo_label=r_repo_label,
            branch=r_branch,
        )
        for (r_id, r_source, r_project, r_title, r_status, r_count, r_updated, r_autopilot, r_repo_key, r_repo_label, r_branch) in rows
    ]


@ide_chats_router.get("/{external_chat_id}", response_model=IdeChatDetail)
async def get_ide_chat(
    external_chat_id: str = Path(..., max_length=64),
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> IdeChatDetail:
    """Read ONE synced IDE chat (JWT authed, app).

    Scoped to ``(user_id, external_chat_id)`` — another user's transcript is
    invisible to the filter, so a cross-user read gets the same 404 as a
    non-existent chat (no leak, PRD §0.4).
    """
    row = await asyncio.to_thread(
        _read_transcript, session_factory, user_id, external_chat_id
    )
    if row is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "chat not found")
    return row


@ide_chats_router.delete("/{external_chat_id}")
async def delete_ide_chat(
    external_chat_id: str = Path(..., max_length=64),
    user_id: str = Depends(_require_user_id),
    session_factory: sessionmaker[Session] = Depends(get_session_factory),
) -> dict:
    """Delete ONE synced IDE chat (JWT authed) — the "delete my synced chats"
    control the PRD's security section requires. Cross-user delete is a clean
    miss (404)."""
    deleted = await asyncio.to_thread(
        _delete_transcript, session_factory, user_id, external_chat_id
    )
    if not deleted:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "chat not found")
    return {"ok": True}


# --------------------------------------------------------------------------
# DB helpers (run via asyncio.to_thread — same pattern as notify_routes).
# --------------------------------------------------------------------------


def _read_sync_enabled(
    session_factory: sessionmaker[Session], user_id: str
) -> bool:
    with session_factory() as session:
        row = session.get(IdeChatSyncSettings, user_id)
        return bool(row.enabled) if row is not None else False


def _write_sync_enabled(
    session_factory: sessionmaker[Session], user_id: str, enabled: bool
) -> bool:
    now = _utcnow()
    with session_factory() as session:
        with session.begin():
            row = session.get(IdeChatSyncSettings, user_id)
            if row is None:
                session.add(
                    IdeChatSyncSettings(
                        user_id=user_id,
                        enabled=1 if enabled else 0,
                        updated_at=now,
                    )
                )
            else:
                row.enabled = 1 if enabled else 0
                row.updated_at = now
    return enabled


def _upsert_transcript(
    session_factory: sessionmaker[Session],
    user_id: str,
    body: UploadRequest,
    messages_json: str,
) -> None:
    """Upsert on ``(user_id, external_chat_id)`` — update-in-place, no dup rows.

    Read-then-insert is NOT atomic across two concurrent FIRST uploads of the
    same IDE session: both could observe no row and both attempt the insert,
    and one would hit the composite-PK constraint. Because the operation is
    meant to be idempotent, we catch that race: on an ``IntegrityError`` from a
    losing insert we roll back and re-run as a pure update (the row the winner
    inserted now exists). Worst case we make one extra round-trip on a genuine
    collision — correctness over a micro-optimisation.
    """
    now = _utcnow()

    def _apply_update(row: ExternalTranscript) -> None:
        row.source = body.source
        row.ide_session_id = body.ide_session_id
        row.workspace_path = body.workspace_path
        row.project = body.project
        row.title = body.title
        row.status = body.status
        row.messages_json = messages_json
        row.autopilot = body.autopilot
        row.repo_key = body.repo_key
        row.repo_label = body.repo_label
        row.git_provider = body.git_provider
        row.branch = body.branch
        row.synced = body.synced
        row.updated_at = now

    try:
        with session_factory() as session:
            with session.begin():
                row = session.get(
                    ExternalTranscript, (user_id, body.external_chat_id)
                )
                if row is None:
                    session.add(
                        ExternalTranscript(
                            user_id=user_id,
                            external_chat_id=body.external_chat_id,
                            source=body.source,
                            ide_session_id=body.ide_session_id,
                            workspace_path=body.workspace_path,
                            project=body.project,
                            title=body.title,
                            status=body.status,
                            messages_json=messages_json,
                            autopilot=body.autopilot,
                            repo_key=body.repo_key,
                            repo_label=body.repo_label,
                            git_provider=body.git_provider,
                            branch=body.branch,
                            synced=body.synced,
                            created_at=now,
                            updated_at=now,
                        )
                    )
                else:
                    _apply_update(row)
        return
    except IntegrityError:
        # Lost the insert race — the winner's row now exists. Retry as update.
        logger.debug(
            "ide-chats upsert insert race for user=%s chat=%s; retrying as update",
            user_id,
            body.external_chat_id,
        )

    with session_factory() as session:
        with session.begin():
            row = session.get(ExternalTranscript, (user_id, body.external_chat_id))
            if row is not None:
                _apply_update(row)


def _loads_messages(raw: Optional[str]) -> list[dict[str, Any]]:
    if not raw:
        return []
    try:
        data = json.loads(raw)
    except (TypeError, ValueError):
        return []
    return data if isinstance(data, list) else []


def _list_transcripts(
    session_factory: sessionmaker[Session], user_id: str, repo_key: Optional[str] = None, repo_label: Optional[str] = None
) -> list[tuple[str, str, Optional[str], Optional[str], str, int, Optional[datetime], bool, Optional[str], Optional[str], Optional[str]]]:
    with session_factory() as session:
        query = select(ExternalTranscript).where(
            ExternalTranscript.user_id == user_id
        )
        if repo_key:
            query = query.where(ExternalTranscript.repo_key == repo_key)
        if repo_label:
            query = query.where(ExternalTranscript.repo_label == repo_label)
        rows = session.scalars(query).all()
    out = []
    for r in rows:
        out.append(
            (
                r.external_chat_id,
                r.source,
                r.project,
                r.title,
                r.status,
                len(_loads_messages(r.messages_json)),
                _as_aware(r.updated_at),
                r.autopilot,
                r.repo_key,
                r.repo_label,
                r.branch,
            )
        )
    # Newest first.
    out.sort(key=lambda t: (t[6] or datetime.min.replace(tzinfo=timezone.utc)), reverse=True)
    return out


def _read_transcript(
    session_factory: sessionmaker[Session], user_id: str, external_chat_id: str
) -> Optional[IdeChatDetail]:
    with session_factory() as session:
        row = session.get(ExternalTranscript, (user_id, external_chat_id))
        if row is None:
            return None
        messages = [
            TranscriptMessageModel(**m)
            for m in _loads_messages(row.messages_json)
            if isinstance(m, dict) and "role" in m and "content" in m
        ]
        return IdeChatDetail(
            external_chat_id=row.external_chat_id,
            source=row.source,
            ide_session_id=row.ide_session_id,
            workspace_path=row.workspace_path,
            project=row.project,
            title=row.title,
            status=row.status,
            messages=messages,
            created_at=_as_aware(row.created_at),
            updated_at=_as_aware(row.updated_at),
            autopilot=row.autopilot,
            repo_key=row.repo_key,
            repo_label=row.repo_label,
            git_provider=row.git_provider,
            branch=row.branch,
            synced=row.synced,
        )


def _delete_transcript(
    session_factory: sessionmaker[Session], user_id: str, external_chat_id: str
) -> bool:
    with session_factory() as session:
        with session.begin():
            row = session.get(ExternalTranscript, (user_id, external_chat_id))
            if row is None:
                return False
            session.delete(row)
            return True


__all__ = [
    "ide_chats_router",
    "UploadRequest",
    "UploadResponse",
    "SyncSettingsResponse",
    "SyncSettingsPutRequest",
    "IdeChatSummary",
    "IdeChatDetail",
    "upload_transcript",
    "get_sync_settings",
    "put_sync_settings",
    "list_ide_chats",
    "get_ide_chat",
    "delete_ide_chat",
]
