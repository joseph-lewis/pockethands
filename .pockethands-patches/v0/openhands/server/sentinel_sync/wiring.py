"""Flag-gated wiring for the PocketHands→Sentinel sync (PRD §5.6, §9.1; task P1.8).

:func:`attach_sentinel_sync` is the single named entry point the OpenHands
``app_server/app.py`` calls to mount the admin routes (PRD §5.7) and register the
settings-/profile-update hooks (PRD §5.6) — but ONLY when the server-side feature
flag ``kPocketHandsSentinelSyncEnabled`` is truthy.

Per PRD §9.1 rollout step 2 the whole subsystem "lands behind a feature flag
``kPocketHandsSentinelSyncEnabled=false`` (server-side) so the field can be set
but no sync fires until we flip it." So the DEFAULT (flag unset / ``false``) is a
no-op:

* no admin routes mount (``GET /api/v1/admin/sentinel-sync/status`` etc. 404), and
* no :class:`~..hooks.SentinelSyncHooks` is attached — the settings-update path
  reads ``app.state.sentinel_sync_hooks``, finds ``None``, and does nothing
  (the rollback story in PRD §9.2: "the field can still be set but the hook is a
  no-op").

When the flag is ON the admin router is mounted and, if a live
:class:`~..service.SentinelSyncService` is supplied, a ``SentinelSyncHooks``
instance is registered on ``app.state`` and the admin router's ``Depends``
providers are overridden so the routes resolve the live service / users-repo.

Why a named function (not inline in app.py)
--------------------------------------------
Mirrors the ``attach_pockethands_routers`` convention already in
``app_server/app.py``: a single named entry point keeps the patches-side wiring
easy to grep for AND lets the smoke test (task P1.8 acceptance) attach onto a
fresh ``FastAPI()`` without importing the heavy app module (which drags in the
whole OpenHands container). This module hard-imports only the sibling
``sentinel_sync`` package + stdlib, so it stays importable on a bare host.
"""

from __future__ import annotations

import logging
import os
from typing import TYPE_CHECKING, Optional

from .admin_routes import admin_router, get_sync_service, get_users_repo
from .hooks import SentinelSyncHooks

if TYPE_CHECKING:  # pragma: no cover - hints only
    from fastapi import FastAPI

    from .admin_routes import SentinelSyncServiceProtocol, UsersRepoProtocol

log = logging.getLogger(__name__)

#: Server-side feature flag (PRD §9.1). The PRD writes the name verbatim as
#: ``kPocketHandsSentinelSyncEnabled``; on the server it is read as an env var of
#: that exact name so the operator's deploy config matches the spec 1:1.
SENTINEL_SYNC_FLAG_ENV = "kPocketHandsSentinelSyncEnabled"

#: ``app.state`` attribute the settings-update path reads to find the registered
#: hooks (or ``None`` when the subsystem is dark). Kept here so producer (this
#: wiring) and consumer (the settings route) agree on one name.
HOOKS_STATE_ATTR = "sentinel_sync_hooks"

#: Strings that count as "flag on" (case-insensitive). Anything else is off.
_TRUTHY = {"1", "true", "yes", "on"}


def is_sentinel_sync_enabled(env: Optional[dict] = None) -> bool:
    """Return whether the Sentinel-sync feature flag is on (PRD §9.1).

    Reads ``kPocketHandsSentinelSyncEnabled`` from ``env`` (defaults to
    ``os.environ``). Unset or any non-truthy value → ``False`` (dark by default).
    """
    raw = (env if env is not None else os.environ).get(SENTINEL_SYNC_FLAG_ENV, "")
    return str(raw).strip().lower() in _TRUTHY


def attach_sentinel_sync(
    app: "FastAPI",
    *,
    service: "Optional[SentinelSyncServiceProtocol]" = None,
    users_repo: "Optional[UsersRepoProtocol]" = None,
    env: Optional[dict] = None,
) -> bool:
    """Mount the admin routes + register the sync hooks IFF the flag is on.

    Returns ``True`` when the subsystem was wired (flag on), ``False`` when it
    stayed dark (flag off — the default). Idempotency note: ``app.state`` is
    always written so a caller can distinguish "dark" (``None``) from "wired".

    Off (default, PRD §9.1):
        Nothing mounts; ``app.state.sentinel_sync_hooks`` is set to ``None`` so
        the settings-update path is a guaranteed no-op (PRD §9.2 rollback).

    On:
        ``admin_router`` is mounted. When a live ``service`` is supplied, a
        :class:`SentinelSyncHooks` is built from it and stored on
        ``app.state.sentinel_sync_hooks``, and the admin router's
        ``get_sync_service`` / ``get_users_repo`` ``Depends`` providers are
        overridden so the mounted routes resolve the live dependencies (the
        ``get_supervisor`` override pattern from ``routes/ralph.py``).
    """
    if not is_sentinel_sync_enabled(env):
        setattr(app.state, HOOKS_STATE_ATTR, None)
        log.info(
            "sentinel_sync: %s is unset/false — admin routes + hooks NOT mounted "
            "(dark by default, PRD §9.1)",
            SENTINEL_SYNC_FLAG_ENV,
        )
        return False

    app.include_router(admin_router)

    hooks: Optional[SentinelSyncHooks] = None
    if service is not None:
        app.dependency_overrides[get_sync_service] = lambda: service
        if users_repo is not None:
            app.dependency_overrides[get_users_repo] = lambda: users_repo
        hooks = SentinelSyncHooks(service)
    setattr(app.state, HOOKS_STATE_ATTR, hooks)

    log.info(
        "sentinel_sync: %s is on — admin routes mounted; hooks %s",
        SENTINEL_SYNC_FLAG_ENV,
        "registered" if hooks is not None else "pending service wiring",
    )
    return True


__all__ = [
    "SENTINEL_SYNC_FLAG_ENV",
    "HOOKS_STATE_ATTR",
    "is_sentinel_sync_enabled",
    "attach_sentinel_sync",
]
