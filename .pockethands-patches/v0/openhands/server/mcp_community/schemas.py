"""Pydantic request/response shapes for the community MCP endpoints.

Mirrors the wire contracts in PRD §4. All response models echo the SQL
row shape with `yaml_body` opt-in (it's large; admin lists omit it,
detail endpoints include it).
"""
from __future__ import annotations

from datetime import datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

SubmissionStatus = Literal['pending', 'approved', 'rejected', 'withdrawn']


class SubmitRequest(BaseModel):
    """POST /api/users/me/mcp-community/submissions body (PRD §4.1)."""

    model_config = ConfigDict(extra='forbid')

    # No max_length here: the route enforces the 16 KB cap explicitly so
    # oversized bodies surface as 413, not pydantic's 422.
    yaml_body: str = Field(min_length=1)


class RejectRequest(BaseModel):
    """POST /api/v1/admin/mcp-community/submissions/{id}/reject body
    (PRD §4.7)."""

    model_config = ConfigDict(extra='forbid')

    reason: str = Field(min_length=1, max_length=2000)


class SubmissionSummary(BaseModel):
    """Listing row — omits `yaml_body` for compactness (PRD §4.2 / §4.5)."""

    model_config = ConfigDict(extra='forbid')

    id: str
    name: str
    status: SubmissionStatus
    submitted_at: datetime
    reviewed_at: datetime | None = None
    reviewer_safe_id: str | None = None
    review_notes: str | None = None
    # Admin listings include the submitter id; user listings always
    # belong to the caller so the field is redundant but harmless.
    submitter_safe_id: str | None = None


class SubmissionDetail(SubmissionSummary):
    """Detail response — adds `yaml_body` (PRD §4.3)."""

    yaml_body: str


class SubmissionList(BaseModel):
    """Wrapper for the list endpoints so the body is a JSON object, not a
    bare array (matches the pattern in PRD §4.2)."""

    model_config = ConfigDict(extra='forbid')

    submissions: list[SubmissionSummary]


class SubmitResponse(BaseModel):
    """201 response from POST /submissions (PRD §4.1)."""

    model_config = ConfigDict(extra='forbid')

    id: str
    name: str
    status: SubmissionStatus
    submitted_at: datetime


class ApproveResponse(BaseModel):
    """200 response from POST /admin/.../{id}/approve (PRD §4.6)."""

    model_config = ConfigDict(extra='forbid')

    id: str
    name: str
    status: SubmissionStatus
    catalog_yaml_path: str
    reconciler_started: bool


class ValidationErrorResponse(BaseModel):
    """422 body when both-pass validation rejects a submission (PRD §4.1)."""

    model_config = ConfigDict(extra='forbid')

    errors: list[str]
