"""Smoke tests for sentinel_sync.wiring (PRD §5.6, §9.1; task P1.8).

Acceptance (verbatim from the tracker line P1.8):
    routes mount when the flag is on; hooks are a no-op when off; a smoke test
    asserts both states.

These exercise :func:`attach_sentinel_sync` — the named entry point
``app_server/app.py`` calls — on a fresh ``FastAPI()``, so nothing here needs the
heavy OpenHands app module (mirrors the ``attach_pockethands_routers`` /
``tests/sentinel_sync/test_admin_routes.py`` convention). The module skips cleanly
at collection when FastAPI is unavailable.

    python3 -m pytest tests/sentinel_sync/test_wiring.py
"""

from __future__ import annotations

import pytest

pytest.importorskip("fastapi")  # router + app.state; pydantic comes with it

from fastapi import FastAPI  # noqa: E402

from openhands.server.sentinel_sync import wiring  # noqa: E402
from openhands.server.sentinel_sync.admin_routes import (  # noqa: E402
    get_sync_service,
    get_users_repo,
)
from openhands.server.sentinel_sync.hooks import SentinelSyncHooks  # noqa: E402

#: The two admin paths the router mounts (PRD §5.7) — checked present/absent.
_ADMIN_PATHS = {
    "/api/v1/admin/sentinel-sync/run-for/{user_id}",
    "/api/v1/admin/sentinel-sync/status",
}


class _FakeService:
    """Duck-typed stand-in for SentinelSyncService (hooks ctor never validates)."""

    async def sync_user(self, user_id: str, login: str):  # pragma: no cover
        return None

    async def summarise_all_users(self) -> dict:  # pragma: no cover
        return {"ok": 0, "pending": 0, "error": 0}


class _FakeUsersRepo:
    async def get(self, user_id: str):  # pragma: no cover
        return None


def _mounted_paths(app: FastAPI) -> set[str]:
    return {getattr(route, "path", None) for route in app.routes}


# ─── flag OFF: no routes, hooks are a no-op (app.state is None) ───────────────


def test_flag_unset_is_dark(monkeypatch):
    """Default (env var unset): nothing mounts, hooks state is None."""
    monkeypatch.delenv(wiring.SENTINEL_SYNC_FLAG_ENV, raising=False)
    app = FastAPI()
    mounted = wiring.attach_sentinel_sync(app)
    assert mounted is False
    assert _ADMIN_PATHS.isdisjoint(_mounted_paths(app))
    assert getattr(app.state, wiring.HOOKS_STATE_ATTR) is None


def test_flag_false_string_is_dark(monkeypatch):
    """An explicit ``false`` is treated as off (PRD §9.1 default)."""
    monkeypatch.setenv(wiring.SENTINEL_SYNC_FLAG_ENV, "false")
    app = FastAPI()
    assert wiring.attach_sentinel_sync(app) is False
    assert _ADMIN_PATHS.isdisjoint(_mounted_paths(app))
    assert getattr(app.state, wiring.HOOKS_STATE_ATTR) is None


def test_flag_off_does_not_register_overrides(monkeypatch):
    """Off → the admin Depends providers are never overridden."""
    monkeypatch.setenv(wiring.SENTINEL_SYNC_FLAG_ENV, "0")
    app = FastAPI()
    wiring.attach_sentinel_sync(app, service=_FakeService(), users_repo=_FakeUsersRepo())
    assert get_sync_service not in app.dependency_overrides
    assert get_users_repo not in app.dependency_overrides


# ─── flag ON: admin routes mount ─────────────────────────────────────────────


def test_flag_on_mounts_admin_routes(monkeypatch):
    """On → both admin routes are present on the app (PRD §5.7)."""
    monkeypatch.setenv(wiring.SENTINEL_SYNC_FLAG_ENV, "1")
    app = FastAPI()
    mounted = wiring.attach_sentinel_sync(app)
    assert mounted is True
    assert _ADMIN_PATHS.issubset(_mounted_paths(app))


def test_flag_on_with_service_registers_hooks_and_overrides(monkeypatch):
    """On + live service → hooks registered on app.state, Depends overridden."""
    monkeypatch.setenv(wiring.SENTINEL_SYNC_FLAG_ENV, "true")
    app = FastAPI()
    service, users = _FakeService(), _FakeUsersRepo()
    assert wiring.attach_sentinel_sync(app, service=service, users_repo=users) is True

    hooks = getattr(app.state, wiring.HOOKS_STATE_ATTR)
    assert isinstance(hooks, SentinelSyncHooks)
    assert hooks.service is service
    # The mounted routes resolve the live dependencies (get_supervisor pattern).
    assert app.dependency_overrides[get_sync_service]() is service
    assert app.dependency_overrides[get_users_repo]() is users


def test_flag_on_without_service_mounts_routes_hooks_pending(monkeypatch):
    """On but no service yet → routes mount; hooks state is None (pending wiring)."""
    monkeypatch.setenv(wiring.SENTINEL_SYNC_FLAG_ENV, "yes")
    app = FastAPI()
    assert wiring.attach_sentinel_sync(app) is True
    assert _ADMIN_PATHS.issubset(_mounted_paths(app))
    assert getattr(app.state, wiring.HOOKS_STATE_ATTR) is None
    assert get_sync_service not in app.dependency_overrides


# ─── the is_enabled helper ────────────────────────────────────────────────────


def test_is_sentinel_sync_enabled_parsing():
    f = wiring.SENTINEL_SYNC_FLAG_ENV
    assert wiring.is_sentinel_sync_enabled({}) is False
    assert wiring.is_sentinel_sync_enabled({f: ""}) is False
    assert wiring.is_sentinel_sync_enabled({f: "false"}) is False
    assert wiring.is_sentinel_sync_enabled({f: "0"}) is False
    assert wiring.is_sentinel_sync_enabled({f: "1"}) is True
    assert wiring.is_sentinel_sync_enabled({f: "TRUE"}) is True
    assert wiring.is_sentinel_sync_enabled({f: " On "}) is True
