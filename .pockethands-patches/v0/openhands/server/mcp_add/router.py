"""FastAPI router for user-added MCP validate-on-add (PRD §4.4, tracker T3).

One endpoint:

    POST /api/users/me/mcp_servers/validate   — server-authoritative §4.2
                                                 portability check of a single
                                                 user-supplied MCP entry.

This is the "never trust the client" gate behind the Add-MCP flow (§4.1 Mode A
Remote / Mode B stdio / Mode C Paste-JSON) and the phone-side paste import
(§7.2): the client runs the Dart `classifyMcpEntry` for instant UX feedback,
but the server re-classifies with the SAME logic
(`agent_config_import.core.classify_mcp_entry`) before anything lands in
`agent_config_settings.mcp_config.servers`.

Contract:
  - Portable entry  → 200 `{transport, portable: true, reason: null}`.
  - Non-portable    → 422 with the reason string in `detail` (so the Flutter
                      block dialog, §4.2, can render it verbatim) plus the
                      structured `transport`/`reason` fields.
  - Anonymous       → 401 (a valid UserAuth identity is still required, even
                      though this endpoint reads no per-user state — it keeps
                      the surface consistent with the other /api/users/me
                      routes and avoids an unauthenticated classification
                      oracle).

Persistence (the whole-list re-POST into the user's settings file) is NOT done
here — that stays with the existing settings POST (PRD §4.4 "Keep the existing
whole-list re-POST as the persistence mechanism"); see tracker T5. This router
is purely the validation gate.
"""
from __future__ import annotations

import logging
import re
from typing import Any

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field

from openhands.server.agent_config_import.core import classify_mcp_entry

# Resolve UserAuth via the existing OpenHands DI (same import the sibling
# agent_config_import / mcp_opt_ins routers use).
from openhands.app_server.user_auth.user_auth import UserAuth, get_user_auth

logger = logging.getLogger(__name__)

# MCP entry name: mirrors the §4.1 Mode A field regex `^[A-Za-z0-9_\-]+$`.
NAME_RE = re.compile(r"^[A-Za-z0-9_\-]+$")

mcp_add_router = APIRouter(
    prefix="/api/users/me/mcp_servers",
    tags=["mcp-add"],
)


class ValidateMcpRequest(BaseModel):
    """A single user-supplied MCP entry to validate.

    Accepts both transport shapes the Add-MCP flow can produce:
      - remote: `{"name": ..., "url": ..., "headers": {...}}`
      - stdio:  `{"name": ..., "command": ..., "args": [...], "env": {...}}`
    Extra keys are tolerated (the Paste-JSON path may carry transport hints);
    only the portability-relevant fields are inspected.
    """

    model_config = ConfigDict(extra="allow")

    name: str = Field(..., description="MCP server name (^[A-Za-z0-9_\\-]+$).")
    url: str | None = None
    command: str | None = None
    args: list[Any] | None = None
    env: dict[str, Any] | None = None
    headers: dict[str, Any] | None = None

    def to_entry(self) -> dict[str, Any]:
        """Normalise to the classifier's entry shape (drop None keys)."""
        entry: dict[str, Any] = {}
        if self.url is not None:
            entry["url"] = self.url
        if self.command is not None:
            entry["command"] = self.command
        if self.args is not None:
            entry["args"] = self.args
        if self.env is not None:
            entry["env"] = self.env
        if self.headers is not None:
            entry["headers"] = self.headers
        return entry


async def _require_user_id(request: Request) -> str:
    user_auth: UserAuth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")
    return user_id


@mcp_add_router.post("/validate")
async def validate_mcp_entry(request: Request, body: ValidateMcpRequest) -> dict[str, Any]:
    """Validate a single MCP entry server-side (§4.2). 422 when non-portable."""
    await _require_user_id(request)

    if not NAME_RE.match(body.name):
        # 422 keeps the failure shape uniform with the portability rejection.
        raise HTTPException(
            422,
            "MCP name may only contain letters, digits, underscores and "
            "hyphens.",
        )

    classification = classify_mcp_entry(body.to_entry())
    if not classification["portable"]:
        logger.info(
            "mcp_add: rejected non-portable entry name=%s transport=%s",
            body.name,
            classification["transport"],
        )
        raise HTTPException(
            422,
            detail={
                "transport": classification["transport"],
                "portable": False,
                "reason": classification["reason"],
            },
        )

    return {
        "name": body.name,
        "transport": classification["transport"],
        "portable": True,
        "reason": None,
    }
