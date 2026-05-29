"""Pydantic request/response shapes for the Request-an-MCP endpoints (PRD §6).

The wire contract mirrors the §6.1 form fields and the §6.2 `mcp_requests`
table. `transport_hint` is the optional radio (`remote`/`stdio`/`unknown`);
`mcp_name` + `source_info` are the only required fields. Response models echo
the stored row.
"""
from __future__ import annotations

from datetime import datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

# Matches models.ALL_TRANSPORTS / ALL_STATUSES — duplicated here so the wire
# layer rejects bad values as 422 before storage ever sees them.
TransportHint = Literal['remote', 'stdio', 'unknown']
RequestStatus = Literal['new', 'reviewing', 'accepted', 'rejected']

# Field caps — keep free-text bounded so a single request can't bloat the row
# store. The route enforces these via pydantic (422 on overflow).
MAX_NAME_LEN = 200
MAX_SOURCE_LEN = 2000
MAX_REASON_LEN = 2000
MAX_RAW_ENTRY_LEN = 8192


class CreateMcpRequest(BaseModel):
    """POST /api/users/me/mcp_requests body (PRD §6.1 form fields)."""

    model_config = ConfigDict(extra='forbid')

    mcp_name: str = Field(min_length=1, max_length=MAX_NAME_LEN)
    source_info: str = Field(min_length=1, max_length=MAX_SOURCE_LEN)
    transport_hint: TransportHint | None = None
    reason: str | None = Field(default=None, max_length=MAX_REASON_LEN)
    raw_entry_json: str | None = Field(default=None, max_length=MAX_RAW_ENTRY_LEN)


class UpdateMcpRequest(BaseModel):
    """PATCH /api/admin/mcp_requests/{id} body (PRD §6.2 admin triage).

    Both fields optional, but at least one must be set — the route rejects an
    empty patch with 400. `status`, when present, must be a valid
    `RequestStatus`; setting it stamps `reviewed_at` server-side.
    """

    model_config = ConfigDict(extra='forbid')

    status: RequestStatus | None = None
    admin_note: str | None = Field(default=None, max_length=MAX_REASON_LEN)


class McpRequestResponse(BaseModel):
    """One stored request row (PRD §6.2 columns)."""

    model_config = ConfigDict(extra='forbid')

    id: str
    user_safe_id: str
    mcp_name: str
    source_info: str
    transport_hint: TransportHint | None = None
    reason: str | None = None
    raw_entry_json: str | None = None
    status: RequestStatus
    created_at: datetime
    reviewed_at: datetime | None = None
    admin_note: str | None = None


class McpRequestList(BaseModel):
    """Wrapper so list endpoints return a JSON object, not a bare array."""

    model_config = ConfigDict(extra='forbid')

    requests: list[McpRequestResponse]


__all__ = [
    'CreateMcpRequest',
    'McpRequestList',
    'McpRequestResponse',
    'RequestStatus',
    'TransportHint',
    'UpdateMcpRequest',
]
