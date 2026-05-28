"""SQLAlchemy session factory + CRUD helpers for billing entitlements.

A single SQLite file holds `user_entitlements` (PRD §9.1, path from
`config.db_path()`). The engine is cached per-path so process startup
doesn't open a fresh connection pool per request. Tests reset the cache
via `reset_engine_cache()` between tmp paths.

The webhook handler upserts rows here; the route handlers read them.
"""
from __future__ import annotations

import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterator

from sqlalchemy import Engine, create_engine, delete, select
from sqlalchemy.orm import Session, sessionmaker

from openhands.server.billing.config import DB_DIR_MODE, db_path
from openhands.server.billing.models import (
    ALL_SOURCES,
    Base,
    UserEntitlement,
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


def _to_row(row: UserEntitlement) -> dict[str, object]:
    return {
        'user_safe_id': row.user_safe_id,
        'entitlement': row.entitlement,
        'granted_at': _as_utc(row.granted_at),
        'expires_at': _as_utc(row.expires_at),
        'source': row.source,
        'stripe_subscription_id': row.stripe_subscription_id,
        'stripe_customer_id': row.stripe_customer_id,
        'last_updated_at': _as_utc(row.last_updated_at),
    }


# ─── CRUD ────────────────────────────────────────────────────────────────────


def upsert_entitlement(
    session: Session,
    *,
    user_safe_id: str,
    entitlement: str,
    source: str,
    expires_at: datetime | None,
    stripe_subscription_id: str | None = None,
    stripe_customer_id: str | None = None,
) -> dict[str, object]:
    """Insert or update one row for `(user_safe_id, entitlement)`.

    On UPDATE: `granted_at` is preserved (the original grant moment never
    moves); `expires_at`, `source`, and the Stripe IDs all refresh.

    `source` must be one of `models.ALL_SOURCES`; ValueError otherwise.
    """
    if source not in ALL_SOURCES:
        raise ValueError(f'unknown source: {source!r}')

    now = utc_now()
    try:
        row = session.execute(
            select(UserEntitlement).where(
                UserEntitlement.user_safe_id == user_safe_id,
                UserEntitlement.entitlement == entitlement,
            )
        ).scalar_one_or_none()
        if row is None:
            row = UserEntitlement(
                user_safe_id=user_safe_id,
                entitlement=entitlement,
                granted_at=now,
                expires_at=expires_at,
                source=source,
                stripe_subscription_id=stripe_subscription_id,
                stripe_customer_id=stripe_customer_id,
                last_updated_at=now,
            )
            session.add(row)
        else:
            row.expires_at = expires_at
            row.source = source
            # Don't overwrite known Stripe IDs with None during a partial
            # update (e.g. an admin grant on a stripe-sourced row).
            if stripe_subscription_id is not None:
                row.stripe_subscription_id = stripe_subscription_id
            if stripe_customer_id is not None:
                row.stripe_customer_id = stripe_customer_id
            row.last_updated_at = now
        session.commit()
    except Exception:
        session.rollback()
        raise
    return _to_row(row)


def revoke_entitlement(
    session: Session,
    *,
    user_safe_id: str,
    entitlement: str,
) -> dict[str, object] | None:
    """Set `expires_at = now()` so the entitlement immediately lapses.

    Rows are NOT deleted — the audit trail is the table.
    Returns the updated row, or None if the row didn't exist.
    """
    try:
        row = session.execute(
            select(UserEntitlement).where(
                UserEntitlement.user_safe_id == user_safe_id,
                UserEntitlement.entitlement == entitlement,
            )
        ).scalar_one_or_none()
        if row is None:
            session.rollback()
            return None
        now = utc_now()
        row.expires_at = now
        row.last_updated_at = now
        session.commit()
    except Exception:
        session.rollback()
        raise
    return _to_row(row)


def get_entitlement(
    session: Session,
    *,
    user_safe_id: str,
    entitlement: str,
) -> dict[str, object] | None:
    row = session.execute(
        select(UserEntitlement).where(
            UserEntitlement.user_safe_id == user_safe_id,
            UserEntitlement.entitlement == entitlement,
        )
    ).scalar_one_or_none()
    return _to_row(row) if row is not None else None


def list_entitlements(
    session: Session,
    *,
    user_safe_id: str,
) -> list[dict[str, object]]:
    """All rows for one user, newest-grant first."""
    stmt = (
        select(UserEntitlement)
        .where(UserEntitlement.user_safe_id == user_safe_id)
        .order_by(UserEntitlement.granted_at.desc())
    )
    return [_to_row(r) for r in session.execute(stmt).scalars().all()]


def has_entitlement(
    user_safe_id: str,
    entitlement: str,
    *,
    now: datetime | None = None,
) -> bool:
    """High-level gate: True iff a row exists for the pair AND it has not
    expired. Opens its own short-lived session via the cached factory.

    `now` lets tests pin time deterministically; production passes None.
    """
    from openhands.server.billing.models import utc_now as _utc_now  # late import

    factory = get_session_factory()
    with factory() as session:
        row = get_entitlement(
            session, user_safe_id=user_safe_id, entitlement=entitlement,
        )
    if row is None:
        return False
    expires_at = row['expires_at']
    if expires_at is None:
        return True
    # row['expires_at'] is timezone-aware (DateTime(timezone=True)).
    current = now if now is not None else _utc_now()
    return current < expires_at  # type: ignore[operator]


def delete_for_user(session: Session, *, user_safe_id: str) -> int:
    """Test/admin helper — hard-deletes every row for a given user.

    Returns the number of rows removed. Not exposed via HTTP routes.
    """
    try:
        result = session.execute(
            delete(UserEntitlement).where(
                UserEntitlement.user_safe_id == user_safe_id,
            )
        )
        session.commit()
        rowcount = getattr(result, 'rowcount', 0) or 0
        return int(rowcount)
    except Exception:
        session.rollback()
        raise


__all__ = [
    'delete_for_user',
    'get_engine',
    'get_entitlement',
    'get_session_factory',
    'has_entitlement',
    'list_entitlements',
    'open_session',
    'reset_engine_cache',
    'revoke_entitlement',
    'upsert_entitlement',
]
