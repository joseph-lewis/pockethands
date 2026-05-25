"""SQLAlchemy model for community MCP submissions.

A single table — `community_mcp_submissions` — holds every submission a
user has ever made plus its review state. Rows are immutable except for
the `status`/`reviewed_at`/`reviewer_safe_id`/`review_notes` fields the
admin endpoints flip on approve/reject (PRD §2.3).

Rejected and withdrawn rows are PRESERVED, not deleted (PRD §2.7) — the
table is the audit trail. The schema is intentionally narrow; future PRDs
that add (e.g.) submission editing or admin annotations should land via
alembic, not by patching this file.
"""
from __future__ import annotations

from datetime import datetime, timezone

from sqlalchemy import Column, DateTime, String, Text
from sqlalchemy.orm import DeclarativeBase

# Status values the `status` column is allowed to hold (PRD §2.3).
STATUS_PENDING = 'pending'
STATUS_APPROVED = 'approved'
STATUS_REJECTED = 'rejected'
STATUS_WITHDRAWN = 'withdrawn'

ALL_STATUSES = frozenset(
    {STATUS_PENDING, STATUS_APPROVED, STATUS_REJECTED, STATUS_WITHDRAWN}
)


class Base(DeclarativeBase):
    """Declarative base scoped to the mcp_community subsystem.

    Keeping it isolated from the wider OpenHands ORM avoids surprise
    table-creation side effects when the rest of the app imports nothing
    from this package.
    """


class CommunityMcpSubmission(Base):
    __tablename__ = 'community_mcp_submissions'

    id = Column(String, primary_key=True)
    submitter_safe_id = Column(String, nullable=False, index=True)
    name = Column(String, nullable=False, index=True)
    yaml_body = Column(Text, nullable=False)
    status = Column(String, nullable=False, index=True, default=STATUS_PENDING)
    submitted_at = Column(DateTime(timezone=True), nullable=False)
    reviewed_at = Column(DateTime(timezone=True), nullable=True)
    reviewer_safe_id = Column(String, nullable=True)
    review_notes = Column(Text, nullable=True)


def utc_now() -> datetime:
    """Single source of truth for `submitted_at` / `reviewed_at` values."""
    return datetime.now(timezone.utc)
