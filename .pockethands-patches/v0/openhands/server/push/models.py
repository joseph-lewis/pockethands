"""SQLAlchemy models + engine glue for the FCM device-token store.

PRD: `.ralph/prd.md` §2.1 / §2.3. One small SQLite table keyed by `user_id`
(from JWT `sub`), holding the FCM `(token, platform, last_seen)` tuples we
need for direct device-token fan-out in `dispatcher.py`.

PRD §3.1 (gocode-notify) adds two more tables to the SAME push DB so the
device-pairing → scoped-API-key flow has somewhere to live:
- `pairing_codes` — short-lived 6-digit codes the app mints (JWT-authed) and
  the CLI claims (no-JWT). Single-use, 10-min TTL.
- `agent_api_keys` — the push-only scoped keys minted on claim. We store ONLY
  a SHA-256 hash of the key (`key_hash`); the plaintext (`gck_…`) is returned
  to the CLI exactly once and NEVER persisted server-side.

There is no alembic in this overlay yet — the schema is created with
`Base.metadata.create_all(engine)` at startup via `init_db()`. If/when the
upstream OpenHands DB stack grows alembic, switch the migration glue to an
alembic revision and drop the `create_all` call.
"""

from __future__ import annotations

import hashlib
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


class PairingCode(Base):
    """A short-lived 6-digit code bridging the app (JWT) and the CLI (no-JWT).

    PRD §3.1 / §1.1: the app mints a code bound to its `user_id` (TTL 10 min);
    the CLI claims it once to receive a scoped API key. `code` is the primary
    key so it is globally unique; the route layer only ever generates codes
    that are not currently active, satisfying "unique among unexpired".
    `claimed_at` enforces single-use — a non-NULL value means the code is spent.
    """

    __tablename__ = "pairing_codes"

    code = Column(String(6), primary_key=True)
    user_id = Column(String(255), nullable=False, index=True)
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    expires_at = Column(DateTime(timezone=True), nullable=False)
    claimed_at = Column(DateTime(timezone=True), nullable=True)

    # NOTE: `user_id` already declares `index=True` above, which auto-creates
    # `ix_pairing_codes_user_id`. Do NOT also add an explicit same-named
    # `Index(...)` here — two CREATE INDEX stmts collide ("index already
    # exists") under SQLAlchemy 2.0.x's create_all. See guardrails 2026-06-01.

    def __repr__(self) -> str:
        state = "claimed" if self.claimed_at is not None else "open"
        return (
            f"<PairingCode code={self.code!r} user_id={self.user_id!r} "
            f"{state} expires_at={self.expires_at!r}>"
        )


class AgentApiKey(Base):
    """A push-only scoped API key bound to a single `user_id`.

    PRD §3.1 / §0.4: per-user isolation is non-negotiable — every send resolves
    to this `user_id` from the `key_hash` lookup; the client never supplies a
    user id. We store ONLY the SHA-256 hash of the plaintext key (`key_hash`),
    never the plaintext itself — the `gck_…` value is shown to the CLI exactly
    once on claim. A non-NULL `revoked_at` means the key must reject with 401.
    """

    __tablename__ = "agent_api_keys"

    id = Column(String(36), primary_key=True)
    key_hash = Column(String(64), nullable=False)
    user_id = Column(String(255), nullable=False, index=True)
    label = Column(String(255), nullable=False, default="")
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    last_used_at = Column(DateTime(timezone=True), nullable=True)
    revoked_at = Column(DateTime(timezone=True), nullable=True)

    # NOTE: `user_id` already declares `index=True` above (auto-name
    # `ix_agent_api_keys_user_id`); do NOT also add an explicit same-named
    # Index here or create_all collides under SQLAlchemy 2.0.x. `key_hash`
    # is NOT index=True, so its explicit index below is the sole declaration.
    __table_args__ = (
        UniqueConstraint("key_hash", name="uq_agent_api_keys_key_hash"),
        Index("ix_agent_api_keys_key_hash", "key_hash"),
    )

    def __repr__(self) -> str:
        state = "revoked" if self.revoked_at is not None else "active"
        return (
            f"<AgentApiKey id={self.id!r} user_id={self.user_id!r} "
            f"label={self.label!r} {state}>"
        )


def hash_api_key(plaintext: str) -> str:
    """Return the lowercase hex SHA-256 of a plaintext `gck_…` API key.

    This is the ONLY representation persisted server-side (`AgentApiKey.key_hash`).
    Keeping the hashing here means the model and every caller agree on the exact
    digest used for storage and `/notify/send` lookups.
    """
    return hashlib.sha256(plaintext.encode("utf-8")).hexdigest()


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
    """Create the push tables if they don't exist (idempotent).

    Covers `device_tokens` (FCM fan-out) plus the gocode-notify pairing tables
    `pairing_codes` and `agent_api_keys` (PRD §3.1). Listing the tables
    explicitly keeps `create_all` scoped to this package's `Base`.
    """
    Base.metadata.create_all(
        engine,
        tables=[
            DeviceToken.__table__,
            PairingCode.__table__,
            AgentApiKey.__table__,
        ],
    )


def make_session_factory(engine: Engine) -> sessionmaker[Session]:
    return sessionmaker(bind=engine, autoflush=False, autocommit=False, future=True)


__all__ = [
    "Base",
    "DeviceToken",
    "PairingCode",
    "AgentApiKey",
    "hash_api_key",
    "DEFAULT_DB_PATH",
    "make_engine",
    "init_db",
    "make_session_factory",
]
