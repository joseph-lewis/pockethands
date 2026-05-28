"""Community MCP catalog submission subsystem (PRD §0–§13).

Public surface:

  - `user_router`  — `APIRouter` mounted at `/api/users/me/mcp-community`
  - `admin_router` — `APIRouter` mounted at `/api/v1/admin/mcp-community`
  - `register_routes(app)` — convenience helper called from `app.py`
    overlay so the include_router wiring lives in one place.

The actual implementation modules (`storage`, `community_validator`,
`catalog_writer`, etc.) are NOT re-exported here — callers should import
them directly when they need them.
"""
from __future__ import annotations

from typing import TYPE_CHECKING

from openhands.server.mcp_community.routes_admin import admin_router
from openhands.server.mcp_community.routes_user import user_router

if TYPE_CHECKING:  # pragma: no cover — type-only import
    from fastapi import FastAPI


def register_routes(app: 'FastAPI') -> None:
    """Mount both community routers on `app`. Called from the patches-side
    `attach_pockethands_routers` block in the `app.py` overlay."""
    app.include_router(user_router)
    app.include_router(admin_router)


__all__ = ['admin_router', 'register_routes', 'user_router']
