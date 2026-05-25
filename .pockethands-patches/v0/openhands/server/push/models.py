"""SQLAlchemy models + engine glue for the FCM device-token store.

PRD: `.ralph/prd.md` §2.1 / §2.3. One small SQLite table keyed by `user_id`
(from JWT `sub`), holding the FCM `(token, platform, last_seen)` tuples we
need for direct device-token fan-out in `dispatcher.py`.

There is no alembic in this overlay yet — the schema is created with
`Base.metadata.create_all(engine)` at startup via `init_db()`. If/when the
upstream OpenHands DB stack grows alembic, switch the migration glue to an
alembic revision and drop the `create_all` call.
"""

from __future__ import annotations

import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

from sqlalchemy import (
    Column,
    DateTime,
    Index,
    Integer,
    String,
    UniqueConstraint,
    create_engine,
)
from sqlalchemy.engine import Engine
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker


DEFAULT_DB_PATH = "~/.openhands/push.db"


class Base(DeclarativeBase):
    """Declarative base for the push subsystem.

    Kept private to this package — do NOT share with other OpenHands
    SQLAlchemy modules so create_all() never touches unrelated tables.
    """


class DeviceToken(Base):
    __tablename__ = "device_tokens"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(255), nullable=False, index=True)
    fcm_token = Column(String(4096), nullable=False)
    platform = Column(String(16), nullable=False)
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    last_seen_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        UniqueConstraint("fcm_token", name="uq_device_tokens_fcm_token"),
        Index("ix_device_tokens_user_id_platform", "user_id", "platform"),
    )

    def __repr__(self) -> str:
        return (
            f"<DeviceToken id={self.id} user_id={self.user_id!r} "
            f"platform={self.platform!r} token=...{str(self.fcm_token)[-8:]}>"
        )


def _resolve_db_path(db_path: Optional[str] = None) -> Path:
    raw = db_path or os.environ.get("POCKETHANDS_FCM_DB_PATH") or DEFAULT_DB_PATH
    return Path(raw).expanduser().resolve()


def make_engine(db_path: Optional[str] = None, *, echo: bool = False) -> Engine:
    """Build a SQLite engine for the device-token store.

    Parent directory is created if missing (sqlite refuses to create it).
    `check_same_thread=False` because FastAPI hands sessions across threads
    in some deployment topologies; SQLAlchemy's session-per-request usage
    keeps that safe.
    """
    path = _resolve_db_path(db_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    url = f"sqlite:///{path}"
    return create_engine(url, echo=echo, future=True, connect_args={"check_same_thread": False})


def init_db(engine: Engine) -> None:
    """Create the device_tokens table if it doesn't exist (idempotent)."""
    Base.metadata.create_all(engine, tables=[DeviceToken.__table__])


def make_session_factory(engine: Engine) -> sessionmaker[Session]:
    return sessionmaker(bind=engine, autoflush=False, autocommit=False, future=True)


__all__ = [
    "Base",
    "DeviceToken",
    "DEFAULT_DB_PATH",
    "make_engine",
    "init_db",
    "make_session_factory",
]
