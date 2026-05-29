"""SQLAlchemy session factory + CRUD helpers for the `mcp_requests` table.

Mirrors `openhands.server.billing.storage`: a single SQLite file holds
`mcp_requests` (PRD §6.2, path from `config.db_path()`). The engine is cached
per-path so process startup doesn't open a fresh connection pool per request.
Tests reset the cache via `reset_engine_cache()` between tmp paths.

The user submit route (PRD §6.2 `POST /api/users/me/mcp_requests`) calls
`insert_request`; the admin routes (`GET`/`PATCH /api/admin/mcp_requests`)
call `list_requests` / `update_request`. Rate limiting uses
`count_requests_since`.
"""
from __future__ import annotations

import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterator

from sqlalchemy import Engine, create_engine, delete, func, select
from sqlalchemy.orm import Session, sessionmaker

from openhands.server.mcp_requests.config import DB_DIR_MODE, db_path
from openhands.server.mcp_requests.models import (
    ALL_STATUSES,
    ALL_TRANSPORTS,
    STATUS_NEW,
    Base,
    McpRequest,
    new_id,
    utc_now,
)

_engine_cache: dict[str, tuple[Engine, sessionmaker[Session]]] = {}


def _ensure_parent(path: Path) -> None:
    parent = path.parent
    parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(parent, DB_DIR_MODE)
    except OSError:
        # Best-effort — defence in depth, not a functional requirement.
        pass


def _build_engine(path: Path) -> Engine:
    _ensure_parent(path)
    url = f'sqlite:///{path}'
    engine = create_engine(url, future=True)
    Base.metadata.create_all(engine)
    return engine


def get_engine(path: Path | None = None) -> Engine:
    resolved = path if path is not None else db_path()
    key = str(resolved)
    cached = _engine_cache.get(key)
    if cached is None:
        engine = _build_engine(resolved)
        factory = sessionmaker(engine, expire_on_commit=False)
        _engine_cache[key] = (engine, factory)
        return engine
    return cached[0]


def get_session_factory(path: Path | None = None) -> sessionmaker[Session]:
    resolved = path if path is not None else db_path()
    get_engine(resolved)
    return _engine_cache[str(resolved)][1]


def reset_engine_cache() -> None:
    """Drop every cached engine (tests call this between tmp-path runs)."""
    for engine, _ in _engine_cache.values():
        engine.dispose()
    _engine_cache.clear()


def open_session(path: Path | None = None) -> Iterator[Session]:
    factory = get_session_factory(path)
    session = factory()
    try:
        yield session
    finally:
        session.close()


# ─── Row marshalling ─────────────────────────────────────────────────────────


def _as_utc(dt: datetime | None) -> datetime | None:
    """SQLite strips tzinfo on round-trip; reattach UTC so callers can
    safely compare against `datetime.now(timezone.utc)` etc.
    """
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt


def _to_row(row: McpRequest) -> dict[str, object]:
    return {
        'id': row.id,
        'user_safe_id': row.user_safe_id,
        'mcp_name': row.mcp_name,
        'source_info': row.source_info,
        'transport_hint': row.transport_hint,
        'reason': row.reason,
        'raw_entry_json': row.raw_entry_json,
        'status': row.status,
        'created_at': _as_utc(row.created_at),
        'reviewed_at': _as_utc(row.reviewed_at),
        'admin_note': row.admin_note,
    }


# ─── CRUD ────────────────────────────────────────────────────────────────────


def insert_request(
    session: Session,
    *,
    user_safe_id: str,
    mcp_name: str,
    source_info: str,
    transport_hint: str | None = None,
    reason: str | None = None,
    raw_entry_json: str | None = None,
) -> dict[str, object]:
    """Insert one `new` request row for `user_safe_id`.

    `status` is always `new` on insert — only the admin moves it forward
    (PRD §6.2). `transport_hint`, when provided, must be one of
    `models.ALL_TRANSPORTS`; ValueError otherwise.
    """
    if transport_hint is not None and transport_hint not in ALL_TRANSPORTS:
        raise ValueError(f'unknown transport_hint: {transport_hint!r}')

    now = utc_now()
    try:
        row = McpRequest(
            id=new_id(),
            user_safe_id=user_safe_id,
            mcp_name=mcp_name,
            source_info=source_info,
            transport_hint=transport_hint,
            reason=reason,
            raw_entry_json=raw_entry_json,
            status=STATUS_NEW,
            created_at=now,
            reviewed_at=None,
            admin_note=None,
        )
        session.add(row)
        session.commit()
    except Exception:
        session.rollback()
        raise
    return _to_row(row)


def get_request(session: Session, *, request_id: str) -> dict[str, object] | None:
    row = session.execute(
        select(McpRequest).where(McpRequest.id == request_id)
    ).scalar_one_or_none()
    return _to_row(row) if row is not None else None


def list_requests(
    session: Session,
    *,
    user_safe_id: str | None = None,
    status: str | None = None,
) -> list[dict[str, object]]:
    """List requests newest-first.

    `user_safe_id` scopes to one user (the per-user view); omit it for the
    admin cross-user list. `status` filters by status when provided.
    """
    stmt = select(McpRequest)
    if user_safe_id is not None:
        stmt = stmt.where(McpRequest.user_safe_id == user_safe_id)
    if status is not None:
        stmt = stmt.where(McpRequest.status == status)
    stmt = stmt.order_by(McpRequest.created_at.desc())
    return [_to_row(r) for r in session.execute(stmt).scalars().all()]


def count_requests_since(
    session: Session,
    *,
    user_safe_id: str,
    since: datetime,
) -> int:
    """Count one user's rows created at-or-after `since` (rate-limit helper)."""
    stmt = (
        select(func.count())
        .select_from(McpRequest)
        .where(
            McpRequest.user_safe_id == user_safe_id,
            McpRequest.created_at >= since,
        )
    )
    return int(session.execute(stmt).scalar_one())


def update_request(
    session: Session,
    *,
    request_id: str,
    status: str | None = None,
    admin_note: str | None = None,
) -> dict[str, object] | None:
    """Admin triage: set `status` and/or `admin_note`.

    Setting `status` stamps `reviewed_at = now()`. `status`, when provided,
    must be one of `models.ALL_STATUSES`; ValueError otherwise. Returns the
    updated row, or None if the row didn't exist.
    """
    if status is not None and status not in ALL_STATUSES:
        raise ValueError(f'unknown status: {status!r}')
    try:
        row = session.execute(
            select(McpRequest).where(McpRequest.id == request_id)
        ).scalar_one_or_none()
        if row is None:
            session.rollback()
            return None
        if status is not None:
            row.status = status
            row.reviewed_at = utc_now()
        if admin_note is not None:
            row.admin_note = admin_note
        session.commit()
    except Exception:
        session.rollback()
        raise
    return _to_row(row)


def delete_for_user(session: Session, *, user_safe_id: str) -> int:
    """Test/admin helper — hard-deletes every row for a given user.

    Returns the number of rows removed. Not exposed via HTTP routes.
    """
    try:
        result = session.execute(
            delete(McpRequest).where(McpRequest.user_safe_id == user_safe_id)
        )
        session.commit()
        rowcount = getattr(result, 'rowcount', 0) or 0
        return int(rowcount)
    except Exception:
        session.rollback()
        raise


__all__ = [
    'count_requests_since',
    'delete_for_user',
    'get_engine',
    'get_request',
    'get_session_factory',
    'insert_request',
    'list_requests',
    'open_session',
    'reset_engine_cache',
    'update_request',
]
