"""Tests for sentinel_sync.admin_routes (PRD §5.7, §8.2 I2; task P1.7).

Acceptance (verbatim from the tracker line P1.7):
    I2 — run-for triggers a sync and returns the result; status returns
    aggregate counts; both require admin auth (401 without).

The two endpoints are exercised through a FastAPI ``TestClient`` with the
service + users-repo injected via ``app.dependency_overrides`` and ``get_user_auth``
monkeypatched to a fake identity — the same harness ``tests/ralph/test_ralph_routes.py``
uses, so nothing here needs the real OpenHands ``app_server`` (which is absent on
a bare host). The module skips cleanly at collection when FastAPI is unavailable.

    python3 -m pytest tests/sentinel_sync/test_admin_routes.py
"""

from __future__ import annotations

from typing import Any, Optional

import pytest

pytest.importorskip("fastapi")  # router + TestClient; pydantic comes with it

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.sentinel_sync import admin_routes  # noqa: E402
from openhands.server.settings.schema import SentinelSyncStatus  # noqa: E402

ADMIN_ID = "joseph-lewis"


# ─── fakes ───────────────────────────────────────────────────────────────────


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


class _FakeService:
    """Records sync_user calls; returns a real SentinelSyncStatus / counts dict."""

    def __init__(self, counts: Optional[dict] = None) -> None:
        self.sync_calls: list[tuple[str, str]] = []
        self.summarise_calls = 0
        self._counts = counts if counts is not None else {"ok": 3, "pending": 1, "error": 2}

    async def sync_user(self, user_id: str, login: str) -> SentinelSyncStatus:
        self.sync_calls.append((user_id, login))
        return SentinelSyncStatus(
            ok=True,
            last_at="2026-05-28T00:00:00Z",  # pydantic coerces the ISO string
            sentinel_provider_id="prov_run_for",
        )

    async def summarise_all_users(self) -> dict:
        self.summarise_calls += 1
        return self._counts


class _FakeUsersRepo:
    def __init__(self, users: dict[str, Any]) -> None:
        self._users = users

    async def get(self, user_id: str) -> Optional[Any]:
        return self._users.get(user_id)


def _user(uid: str = "github:1234567", login: str = "octocat") -> Any:
    import types

    return types.SimpleNamespace(id=uid, login=login)


def _make_client(
    monkeypatch: pytest.MonkeyPatch,
    *,
    user_id: Optional[str] = ADMIN_ID,
    service: Optional[_FakeService] = None,
    users: Optional[_FakeUsersRepo] = None,
) -> tuple[TestClient, _FakeService, _FakeUsersRepo]:
    # Stable admin allowlist regardless of the host env.
    monkeypatch.setenv(admin_routes.ADMIN_IDS_ENV, ADMIN_ID)

    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(admin_routes, "get_user_auth", _fake_get_user_auth)

    service = service or _FakeService()
    users = users or _FakeUsersRepo({"github:1234567": _user()})

    app = FastAPI()
    app.include_router(admin_routes.admin_router)
    app.dependency_overrides[admin_routes.get_sync_service] = lambda: service
    app.dependency_overrides[admin_routes.get_users_repo] = lambda: users
    return TestClient(app), service, users


# ─── run-for ─────────────────────────────────────────────────────────────────


def test_run_for_triggers_sync_and_returns_result(monkeypatch):
    """I2: run-for triggers a sync (with the user's id+login) and returns it."""
    client, service, _ = _make_client(monkeypatch)
    resp = client.post("/api/v1/admin/sentinel-sync/run-for/github:1234567")
    assert resp.status_code == 200
    body = resp.json()
    assert body["user_id"] == "github:1234567"
    assert body["status"]["ok"] is True
    assert body["status"]["sentinel_provider_id"] == "prov_run_for"
    # Sync fired with the resolved user's canonical id + login (PRD §5.7).
    assert service.sync_calls == [("github:1234567", "octocat")]


def test_run_for_unknown_user_is_404(monkeypatch):
    client, service, _ = _make_client(monkeypatch, users=_FakeUsersRepo({}))
    resp = client.post("/api/v1/admin/sentinel-sync/run-for/ghost")
    assert resp.status_code == 404
    assert service.sync_calls == []  # never synced a non-existent user


# ─── status ──────────────────────────────────────────────────────────────────


def test_status_returns_aggregate_counts(monkeypatch):
    """I2: status returns the aggregate per-state counts (PRD §9.3)."""
    service = _FakeService(counts={"ok": 12, "pending": 1, "error": 2})
    client, service, _ = _make_client(monkeypatch, service=service)
    resp = client.get("/api/v1/admin/sentinel-sync/status")
    assert resp.status_code == 200
    assert resp.json() == {"counts": {"ok": 12, "pending": 1, "error": 2}}
    assert service.summarise_calls == 1


# ─── auth (acceptance I2: "both require admin auth (401 without)") ───────────


def test_run_for_unauthenticated_is_401(monkeypatch):
    client, service, _ = _make_client(monkeypatch, user_id=None)
    resp = client.post("/api/v1/admin/sentinel-sync/run-for/github:1234567")
    assert resp.status_code == 401
    assert service.sync_calls == []


def test_status_unauthenticated_is_401(monkeypatch):
    client, service, _ = _make_client(monkeypatch, user_id=None)
    resp = client.get("/api/v1/admin/sentinel-sync/status")
    assert resp.status_code == 401
    assert service.summarise_calls == 0


def test_non_admin_identity_is_403(monkeypatch):
    """A valid but non-allowlisted identity is forbidden, not unauthorized."""
    client, service, _ = _make_client(monkeypatch, user_id="mallory")
    resp = client.get("/api/v1/admin/sentinel-sync/status")
    assert resp.status_code == 403
    assert service.summarise_calls == 0
