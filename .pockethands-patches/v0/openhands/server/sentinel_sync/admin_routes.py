"""Operator admin routes for the PocketHands→Sentinel sync (PRD §5.7, §9.3).

POCKETHANDS_SENTINEL_MULTI_TENANT PRD §5.7 (task P1.7). Two operator-only
endpoints, mounted (in ``app_server/app.py``, task P1.8) under the prefix
``/api/v1/admin/sentinel-sync``:

``POST /run-for/{user_id}`` — the escape hatch. Useful when a user reports
"Sentinel is still using the wrong model" and the chip is stuck: the operator
forces a fresh :meth:`SentinelSyncService.sync_user` for that single user and
gets the resulting :class:`SentinelSyncStatus` back inline. 404 if the user is
unknown.

``GET /status`` — the diagnostics aggregate. Returns the per-state counts
(``{"ok": N, "pending": N, "error": N}`` per PRD §9.3) for the operator's
diagnostics screen, by delegating to :meth:`SentinelSyncService.summarise_all_users`.

Auth (acceptance I2: "both require admin auth (401 without)")
-------------------------------------------------------------
Both endpoints gate on :func:`_require_admin_safe_id`, the same convention the
sibling admin routers use (``billing.routes_admin``, ``mcp_community.routes_admin``):
anonymous callers get **401**, signed-in non-admins **403**. The admin allowlist
is the shared ``OH_ADMIN_USER_SAFE_IDS`` env var (default ``joseph-lewis``) — the
same allowlist the rest of the admin-router family reads, so admin membership is
consistent across features.

Importability on a bare host
----------------------------
Like the sibling :mod:`..service` module, this router avoids hard-importing
upstream OpenHands symbols that only exist inside the OH container. ``get_user_auth``
is imported defensively (falling back to ``None``) so the module imports cleanly
on a bare host and under the unit tests, which monkeypatch the module-level
``get_user_auth`` symbol exactly as ``tests/ralph/test_ralph_routes.py`` does.
The sync service and the users repo are NOT constructed here — they are injected
at wiring time (P1.8) via FastAPI ``Depends`` providers that tests / ``app.py``
override (the ``get_supervisor`` pattern from ``routes/ralph.py``). The providers
are typed against the structural :class:`SentinelSyncServiceProtocol` /
:class:`UsersRepoProtocol` contracts below, so anything satisfying them (the real
wiring, or a test fake) works.
"""

from __future__ import annotations

import logging
import os
import re
from typing import TYPE_CHECKING, Any, Optional, Protocol

from fastapi import APIRouter, Depends, HTTPException, Request

if TYPE_CHECKING:  # pragma: no cover - hints only; never imported at runtime
    from ..settings.schema import SentinelSyncStatus
    from .service import SentinelSyncService  # noqa: F401  (doc/type reference)

# ``get_user_auth`` lives in the OpenHands app_server, which is only importable
# inside the OH container. Import it defensively so this module loads on a bare
# host; the unit tests monkeypatch this module-level symbol (mirroring
# ``tests/ralph/test_ralph_routes.py``), and the deployed image provides the
# real dependency.
try:  # pragma: no cover - exercised only inside the OH container
    from openhands.app_server.user_auth.user_auth import get_user_auth  # type: ignore
except Exception:  # noqa: BLE001 - upstream absent on a bare host / in tests
    get_user_auth = None  # type: ignore[assignment]

logger = logging.getLogger(__name__)

#: Env var naming the admin allowlist + its default — shared with the rest of the
#: admin-router family (``mcp_community.config``, ``billing.config``) so admin
#: membership is consistent across features (PRD §9.3).
ADMIN_IDS_ENV = "OH_ADMIN_USER_SAFE_IDS"
DEFAULT_ADMIN_IDS = "joseph-lewis"

#: Same path-safe identity shape the sibling admin routers enforce.
_USER_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,31}$")

admin_router = APIRouter(
    prefix="/api/v1/admin/sentinel-sync",
    tags=["sentinel-sync-admin"],
)


# ─── structural contracts for the injected dependencies (PRD §5.7) ───────────


class SentinelSyncServiceProtocol(Protocol):
    """The slice of :class:`..service.SentinelSyncService` these routes need.

    ``sync_user`` drives one user's push and returns the
    :class:`SentinelSyncStatus`; ``summarise_all_users`` returns the aggregate
    per-state counts for the diagnostics endpoint (PRD §9.3).
    """

    async def sync_user(
        self, user_id: str, login: str
    ) -> Any:  # pragma: no cover - structural
        ...

    async def summarise_all_users(self) -> dict:  # pragma: no cover - structural
        ...


class UsersRepoProtocol(Protocol):
    """The slice of the per-user repo these routes need (PRD §5.7).

    ``get`` resolves a ``user_id`` to a user object exposing ``id`` / ``login``,
    or ``None`` when no such user exists (→ 404).
    """

    async def get(self, user_id: str) -> Optional[Any]:  # pragma: no cover
        ...


# ─── dependency providers (overridden at wiring time / in tests) ─────────────


def get_sync_service() -> SentinelSyncServiceProtocol:
    """Provide the :class:`SentinelSyncService`. Wired in ``app.py`` (P1.8).

    Overridden via ``app.dependency_overrides`` at wiring time and in tests
    (the ``get_supervisor`` pattern). Unwired use is a programming error.
    """
    raise NotImplementedError(
        "sentinel_sync service is not wired — register an override for "
        "get_sync_service in app_server/app.py (task P1.8)."
    )


def get_users_repo() -> UsersRepoProtocol:
    """Provide the per-user repo. Wired in ``app.py`` (P1.8)."""
    raise NotImplementedError(
        "users repo is not wired — register an override for get_users_repo "
        "in app_server/app.py (task P1.8)."
    )


# ─── admin auth (acceptance I2: 401 anon / 403 non-admin) ────────────────────


def _admin_user_safe_ids() -> set[str]:
    """Parse ``OH_ADMIN_USER_SAFE_IDS`` (default ``joseph-lewis``).

    Freshly evaluated each call so tests can ``monkeypatch.setenv`` between
    requests — mirrors ``mcp_community.config.admin_user_safe_ids``.
    """
    raw = os.environ.get(ADMIN_IDS_ENV, DEFAULT_ADMIN_IDS)
    return {part.strip() for part in raw.split(",") if part.strip()}


def _sanitize_user_safe_id(user_id: str) -> Optional[str]:
    """Coerce an identity to the path-safe form, or ``None`` if impossible.

    Identical to the sibling admin routers so the admin allowlist matches.
    """
    if not isinstance(user_id, str) or not user_id:
        return None
    safe = re.sub(r"[^A-Za-z0-9-]", "-", user_id)[:32]
    if not _USER_SAFE_ID_RE.fullmatch(safe):
        return None
    return safe


async def _require_admin_safe_id(request: Request) -> str:
    """Return the caller's admin safe-id, or raise 401/400/403.

    401 when no identity (acceptance I2), 400 when the identity can't be made
    path-safe, 403 when the (valid) identity is not on the admin allowlist.
    """
    if get_user_auth is None:  # pragma: no cover - only on an unwired bare host
        raise HTTPException(500, "user auth backend unavailable")
    user_auth = await get_user_auth(request)
    user_id = await user_auth.get_user_id()
    if not user_id:
        raise HTTPException(401, "Missing user identity")
    safe = _sanitize_user_safe_id(user_id)
    if safe is None:
        raise HTTPException(400, "caller identity cannot be made path-safe")
    if safe not in _admin_user_safe_ids():
        raise HTTPException(403, "admin access required")
    return safe


# ─── routes (PRD §5.7) ───────────────────────────────────────────────────────


@admin_router.post("/run-for/{user_id}")
async def admin_run_for(
    user_id: str,
    request: Request,
    service: SentinelSyncServiceProtocol = Depends(get_sync_service),
    users: UsersRepoProtocol = Depends(get_users_repo),
) -> dict:
    """Force an on-demand sync for one user (PRD §5.7 escape hatch).

    404 if the user is unknown; otherwise returns the resulting
    :class:`SentinelSyncStatus` (acceptance I2 / AC5).
    """
    admin_safe_id = await _require_admin_safe_id(request)
    user = await users.get(user_id)
    if user is None:
        raise HTTPException(404, "user not found")
    status = await service.sync_user(user.id, user.login)
    logger.info(
        "sentinel_sync.admin: admin=%s ran sync for user=%s ok=%s",
        admin_safe_id,
        user_id,
        getattr(status, "ok", None),
    )
    return {"user_id": user_id, "status": status}


@admin_router.get("/status")
async def admin_status(
    request: Request,
    service: SentinelSyncServiceProtocol = Depends(get_sync_service),
) -> dict:
    """Aggregate sync state for the diagnostics screen (PRD §9.3).

    Returns ``{"counts": {"ok": N, "pending": N, "error": N}}``.
    """
    await _require_admin_safe_id(request)
    counts = await service.summarise_all_users()
    return {"counts": counts}


__all__ = [
    "admin_router",
    "get_sync_service",
    "get_users_repo",
    "SentinelSyncServiceProtocol",
    "UsersRepoProtocol",
]
