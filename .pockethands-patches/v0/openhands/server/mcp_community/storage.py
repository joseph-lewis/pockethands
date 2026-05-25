"""SQLAlchemy session factory + CRUD helpers for community submissions.

A single SQLite file holds the table (PRD §2.3, path from
`config.db_path()`). The engine is cached per-path so process startup
doesn't open a fresh connection pool per request. Tests reset the cache
via `reset_engine_cache()` between tmp paths.

Concurrency notes (PRD §7.1): the 3-pending-per-user cap is enforced
inside a `BEGIN IMMEDIATE` transaction so two simultaneous submits from
the same user can't both pass the count check. SQLite's default
`isolation_level=None` (autocommit) is overridden via an explicit
`session.begin()` block per write.
"""
from __future__ import annotations

import os
import uuid
from datetime import datetime
from pathlib import Path
from typing import Iterator

from sqlalchemy import Engine, create_engine, event, select
from sqlalchemy.orm import Session, sessionmaker

from openhands.server.mcp_community.config import DB_DIR_MODE, db_path
from openhands.server.mcp_community.models import (
    ALL_STATUSES,
    STATUS_APPROVED,
    STATUS_PENDING,
    STATUS_REJECTED,
    STATUS_WITHDRAWN,
    Base,
    CommunityMcpSubmission,
    utc_now,
)

# Engine + session-factory cache keyed by the resolved DB path. A fresh
# entry is created lazily the first time a session is requested for a path,
# and reused thereafter so we don't pay the connect cost per request.
_engine_cache: dict[str, tuple[Engine, sessionmaker[Session]]] = {}


def _ensure_parent(path: Path) -> None:
    """Create the DB parent directory with mode 0700 (PRD §2.3)."""
    parent = path.parent
    parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(parent, DB_DIR_MODE)
    except OSError:
        # Best-effort — on some filesystems chmod is a no-op. The
        # functional contract is "the dir exists"; mode is defense-in-depth.
        pass


def _install_sqlite_begin_immediate(engine: Engine) -> None:
    """Make SQLite transactions use BEGIN IMMEDIATE so SELECT-then-INSERT
    flows (e.g. the per-user pending-count check) serialise correctly under
    concurrent writers. SQLAlchemy's default DEFERRED start lets two
    concurrent submitters both read the count of 2 and both insert a 3rd
    row — PRD §7.1 explicitly forbids that race."""
    if engine.dialect.name != 'sqlite':
        return

    @event.listens_for(engine, 'connect')
    def _disable_pysqlite_autobegin(dbapi_conn, _conn_record):  # noqa: ANN001
        # pysqlite's default autocommit isolation_level interferes with
        # SQLAlchemy's own transaction management. Setting None hands txn
        # control fully to SQLAlchemy + our explicit BEGIN IMMEDIATE.
        dbapi_conn.isolation_level = None

    @event.listens_for(engine, 'begin')
    def _begin_immediate(conn):  # noqa: ANN001
        conn.exec_driver_sql('BEGIN IMMEDIATE')


def _build_engine(path: Path) -> Engine:
    """Build a SQLite engine for `path` and create the schema if absent."""
    _ensure_parent(path)
    url = f'sqlite:///{path}'
    engine = create_engine(url, future=True)
    _install_sqlite_begin_immediate(engine)
    Base.metadata.create_all(engine)
    return engine


def get_engine(path: Path | None = None) -> Engine:
    """Return a cached SQLAlchemy engine for the configured DB path."""
    resolved = path if path is not None else db_path()
    key = str(resolved)
    cached = _engine_cache.get(key)
    if cached is None:
        engine = _build_engine(resolved)
        session_factory = sessionmaker(engine, expire_on_commit=False)
        _engine_cache[key] = (engine, session_factory)
        return engine
    return cached[0]


def get_session_factory(path: Path | None = None) -> sessionmaker[Session]:
    """Session factory bound to the cached engine for `path`."""
    resolved = path if path is not None else db_path()
    get_engine(resolved)  # populate cache
    return _engine_cache[str(resolved)][1]


def reset_engine_cache() -> None:
    """Drop every cached engine (tests call this between tmp-path runs)."""
    for engine, _ in _engine_cache.values():
        engine.dispose()
    _engine_cache.clear()


def open_session(path: Path | None = None) -> Iterator[Session]:
    """Context-manager helper: `with open_session() as s: ...`."""
    factory = get_session_factory(path)
    session = factory()
    try:
        yield session
    finally:
        session.close()


# ─── CRUD ────────────────────────────────────────────────────────────────────


def _to_row(s: CommunityMcpSubmission) -> dict[str, object]:
    return {
        'id': s.id,
        'submitter_safe_id': s.submitter_safe_id,
        'name': s.name,
        'yaml_body': s.yaml_body,
        'status': s.status,
        'submitted_at': s.submitted_at,
        'reviewed_at': s.reviewed_at,
        'reviewer_safe_id': s.reviewer_safe_id,
        'review_notes': s.review_notes,
    }


def create_submission(
    session: Session,
    *,
    submitter_safe_id: str,
    name: str,
    yaml_body: str,
    max_pending: int,
) -> dict[str, object]:
    """Insert one pending submission for `submitter_safe_id`.

    Raises `PendingLimitExceeded` if the caller already has `max_pending`
    or more rows in status='pending' (PRD §7.1 — cap enforced inside a
    serialised transaction via `BEGIN IMMEDIATE`).
    """
    new_id = uuid.uuid4().hex
    now = utc_now()

    # The engine-level `begin` event listener issues BEGIN IMMEDIATE on
    # autobegin too — the SELECT below participates in a write-reserved
    # txn so two concurrent submitters can't both pass the count check.
    try:
        pending_count = (
            session.execute(
                select(CommunityMcpSubmission)
                .where(
                    CommunityMcpSubmission.submitter_safe_id == submitter_safe_id,
                    CommunityMcpSubmission.status == STATUS_PENDING,
                )
            )
            .scalars()
            .all()
        )
        if len(pending_count) >= max_pending:
            session.rollback()
            raise PendingLimitExceeded(
                f'caller has {len(pending_count)} pending submissions '
                f'(cap: {max_pending})'
            )

        row = CommunityMcpSubmission(
            id=new_id,
            submitter_safe_id=submitter_safe_id,
            name=name,
            yaml_body=yaml_body,
            status=STATUS_PENDING,
            submitted_at=now,
        )
        session.add(row)
        session.commit()
    except PendingLimitExceeded:
        raise
    except Exception:
        session.rollback()
        raise

    return _to_row(row)


def get_submission(
    session: Session,
    submission_id: str,
    *,
    submitter_safe_id: str | None = None,
) -> dict[str, object] | None:
    """Fetch one submission by id. If `submitter_safe_id` is given, the
    row only resolves when it belongs to that submitter (PRD §4.3 — never
    leak the existence of another user's submission)."""
    stmt = select(CommunityMcpSubmission).where(
        CommunityMcpSubmission.id == submission_id
    )
    if submitter_safe_id is not None:
        stmt = stmt.where(
            CommunityMcpSubmission.submitter_safe_id == submitter_safe_id
        )
    row = session.execute(stmt).scalar_one_or_none()
    return _to_row(row) if row is not None else None


def list_submissions(
    session: Session,
    *,
    submitter_safe_id: str | None = None,
    status: str | None = None,
) -> list[dict[str, object]]:
    """List submissions, optionally filtered by submitter and/or status."""
    stmt = select(CommunityMcpSubmission)
    if submitter_safe_id is not None:
        stmt = stmt.where(
            CommunityMcpSubmission.submitter_safe_id == submitter_safe_id
        )
    if status is not None:
        if status not in ALL_STATUSES:
            return []
        stmt = stmt.where(CommunityMcpSubmission.status == status)
    stmt = stmt.order_by(CommunityMcpSubmission.submitted_at.desc())
    return [_to_row(r) for r in session.execute(stmt).scalars().all()]


def pending_names(session: Session) -> set[str]:
    """Names currently in flight as pending submissions (for §2.5 rule 3)."""
    stmt = select(CommunityMcpSubmission.name).where(
        CommunityMcpSubmission.status == STATUS_PENDING
    )
    return set(session.execute(stmt).scalars().all())


def update_status(
    session: Session,
    submission_id: str,
    *,
    new_status: str,
    reviewer_safe_id: str | None,
    review_notes: str | None,
    reviewed_at: datetime | None = None,
) -> dict[str, object] | None:
    """Flip a submission's status. Returns the new row or None if id
    doesn't exist. Raises `ValueError` on an unknown status."""
    if new_status not in ALL_STATUSES:
        raise ValueError(f'unknown status: {new_status!r}')
    try:
        row = session.execute(
            select(CommunityMcpSubmission).where(
                CommunityMcpSubmission.id == submission_id
            )
        ).scalar_one_or_none()
        if row is None:
            session.rollback()
            return None
        row.status = new_status
        row.reviewer_safe_id = reviewer_safe_id
        row.review_notes = review_notes
        row.reviewed_at = reviewed_at if reviewed_at is not None else utc_now()
        session.commit()
    except Exception:
        session.rollback()
        raise
    return _to_row(row)


def withdraw_submission(
    session: Session,
    submission_id: str,
    *,
    submitter_safe_id: str,
) -> tuple[dict[str, object] | None, str | None]:
    """Submitter-driven cancel of a pending submission (PRD §2.8).

    Returns `(row_after, error)`. Error codes:
      - `not_found`: id doesn't exist OR doesn't belong to caller
      - `not_pending`: row exists but status != pending (409 in the route)
    """
    try:
        row = session.execute(
            select(CommunityMcpSubmission).where(
                CommunityMcpSubmission.id == submission_id,
                CommunityMcpSubmission.submitter_safe_id == submitter_safe_id,
            )
        ).scalar_one_or_none()
        if row is None:
            session.rollback()
            return None, 'not_found'
        if row.status != STATUS_PENDING:
            snapshot = _to_row(row)
            session.rollback()
            return snapshot, 'not_pending'
        row.status = STATUS_WITHDRAWN
        row.reviewed_at = utc_now()
        # PRD §2.8 — submitter withdrew themselves; no reviewer set.
        row.reviewer_safe_id = None
        session.commit()
    except Exception:
        session.rollback()
        raise
    return _to_row(row), None


# ─── Errors ──────────────────────────────────────────────────────────────────


class PendingLimitExceeded(Exception):
    """Raised when a submitter is already at the per-user pending cap."""


# Status constant re-exports for callers that only import `storage`.
__all__ = [
    'PendingLimitExceeded',
    'STATUS_APPROVED',
    'STATUS_PENDING',
    'STATUS_REJECTED',
    'STATUS_WITHDRAWN',
    'create_submission',
    'get_engine',
    'get_session_factory',
    'get_submission',
    'list_submissions',
    'open_session',
    'pending_names',
    'reset_engine_cache',
    'update_status',
    'withdraw_submission',
]
