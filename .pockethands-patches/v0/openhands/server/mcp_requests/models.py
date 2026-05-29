"""SQLAlchemy model for user-submitted MCP requests (PRD §6.2).

A single table — `mcp_requests` — one row per "please add this MCP" request.
Users insert `new` rows scoped to their own `user_safe_id`; the admin lists
across users and patches `status` / `admin_note` / `reviewed_at` during triage.

Column shape follows the PRD §6.2 table verbatim:

  | column          | type                | notes                              |
  |-----------------|---------------------|------------------------------------|
  | id              | uuid (hex str) PK   |                                    |
  | user_safe_id    | text                | who requested (sanitized identity) |
  | mcp_name        | text                | free-text name/tool                |
  | source_info     | text                | install/repo/docs/URL              |
  | transport_hint  | text nullable       | remote / stdio / unknown           |
  | reason          | text nullable       | why they want it                   |
  | raw_entry_json  | text nullable       | the blocked entry, if from §4.2    |
  | status          | text                | new / reviewing / accepted /reject |
  | created_at      | timestamptz         |                                    |
  | reviewed_at     | timestamptz nullable|                                    |
  | admin_note      | text nullable       | admin triage note                  |

`id` is a uuid4 hex string (SQLite has no native uuid type; a text PK keeps
the storage portable and matches the rest of the overlay's SQLite tables).
"""
from __future__ import annotations

import uuid
from datetime import datetime, timezone

from sqlalchemy import DateTime, String
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column

# Status values for the `status` column (admin-set after `new`).
STATUS_NEW = 'new'
STATUS_REVIEWING = 'reviewing'
STATUS_ACCEPTED = 'accepted'
STATUS_REJECTED = 'rejected'

ALL_STATUSES = frozenset(
    {STATUS_NEW, STATUS_REVIEWING, STATUS_ACCEPTED, STATUS_REJECTED}
)

# Transport hint values (optional radio in the §6.1 form).
TRANSPORT_REMOTE = 'remote'
TRANSPORT_STDIO = 'stdio'
TRANSPORT_UNKNOWN = 'unknown'

ALL_TRANSPORTS = frozenset(
    {TRANSPORT_REMOTE, TRANSPORT_STDIO, TRANSPORT_UNKNOWN}
)


class Base(DeclarativeBase):
    """Declarative base scoped to the mcp_requests subsystem.

    Kept isolated from `billing.models.Base` / `mcp_community.models.Base`
    so the subsystems deploy independently (separate SQLite files).
    """


class McpRequest(Base):
    __tablename__ = 'mcp_requests'

    id: Mapped[str] = mapped_column(String, primary_key=True)
    user_safe_id: Mapped[str] = mapped_column(
        String, nullable=False, index=True,
    )
    mcp_name: Mapped[str] = mapped_column(String, nullable=False)
    source_info: Mapped[str] = mapped_column(String, nullable=False)
    transport_hint: Mapped[str | None] = mapped_column(String, nullable=True)
    reason: Mapped[str | None] = mapped_column(String, nullable=True)
    raw_entry_json: Mapped[str | None] = mapped_column(String, nullable=True)
    status: Mapped[str] = mapped_column(String, nullable=False)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, index=True,
    )
    reviewed_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True,
    )
    admin_note: Mapped[str | None] = mapped_column(String, nullable=True)


def utc_now() -> datetime:
    """Single source of truth for `created_at` / `reviewed_at`."""
    return datetime.now(timezone.utc)


def new_id() -> str:
    """Fresh uuid4 hex string for a row's `id` PK."""
    return uuid.uuid4().hex
