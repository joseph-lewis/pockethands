"""Endpoint tests for the validate-on-add gate (tracker T3, PRD §4.4).

Covers the "422 + reason for blocked entries" path the tracker commissions,
plus the portable 200 path, the anonymous 401, and the bad-name 422.

The router is mounted on a throwaway FastAPI app and `get_user_auth` is
monkeypatched per-test (same pattern as tests/mcp_opt_ins/test_opt_ins_router).
FastAPI is part of the deploy/CI stack but may be absent in bare unit-test
isolation, so the whole module skips cleanly when it can't be imported — the
pure §4.2 truth table (which drives the 422 decision) is exercised
FastAPI-free in test_classify_mcp_entry.py.
"""
from __future__ import annotations

import pytest

pytest.importorskip("fastapi", reason="validate-on-add endpoint needs FastAPI")

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.mcp_add import router as router_module  # noqa: E402


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_user_auth(
    monkeypatch: pytest.MonkeyPatch, user_id: str | None
) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(router_module, "get_user_auth", _fake_get_user_auth)


def _client() -> TestClient:
    app = FastAPI()
    app.include_router(router_module.mcp_add_router)
    return TestClient(app, raise_server_exceptions=True)


_PATH = "/api/users/me/mcp_servers/validate"


# ─── 422 path (the tracker's explicit deliverable) ─────────────────────────────

def test_blocked_host_path_returns_422_with_reason(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _patch_user_auth(monkeypatch, "joseph-lewis")
    resp = _client().post(
        _PATH, json={"name": "mine", "command": "/Users/joe/bin/my-mcp"}
    )
    assert resp.status_code == 422
    detail = resp.json()["detail"]
    assert detail["portable"] is False
    assert detail["transport"] == "stdio"
    assert detail["reason"]


def test_blocked_localhost_returns_422(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user_auth(monkeypatch, "joseph-lewis")
    resp = _client().post(
        _PATH,
        json={
            "name": "proxy",
            "command": "uvx",
            "args": ["mcp-proxy", "--url", "http://localhost:8080"],
        },
    )
    assert resp.status_code == 422
    assert "localhost" in resp.json()["detail"]["reason"]


def test_blocked_playwright_returns_422(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user_auth(monkeypatch, "joseph-lewis")
    resp = _client().post(
        _PATH, json={"name": "pw", "command": "npx", "args": ["@playwright/mcp"]}
    )
    assert resp.status_code == 422


def test_unrecognised_stdio_returns_422(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user_auth(monkeypatch, "joseph-lewis")
    resp = _client().post(
        _PATH, json={"name": "mystery", "command": "some-random-binary"}
    )
    assert resp.status_code == 422


# ─── portable 200 path ─────────────────────────────────────────────────────────

def test_remote_url_returns_200_portable(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _patch_user_auth(monkeypatch, "joseph-lewis")
    resp = _client().post(
        _PATH,
        json={
            "name": "my-self-hosted",
            "url": "https://mcp.example.com/shttp",
            "headers": {"Authorization": "Bearer xyz"},
        },
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body["portable"] is True
    assert body["transport"] == "remote"
    assert body["name"] == "my-self-hosted"


def test_uvx_stdio_returns_200_portable(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _patch_user_auth(monkeypatch, "joseph-lewis")
    resp = _client().post(
        _PATH,
        json={"name": "fetch", "command": "uvx", "args": ["mcp-server-fetch"]},
    )
    assert resp.status_code == 200
    assert resp.json()["portable"] is True


# ─── auth + input guards ───────────────────────────────────────────────────────

def test_anonymous_caller_is_401(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user_auth(monkeypatch, None)
    resp = _client().post(
        _PATH, json={"name": "x", "url": "https://mcp.example.com/shttp"}
    )
    assert resp.status_code == 401


def test_bad_name_is_422(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user_auth(monkeypatch, "joseph-lewis")
    resp = _client().post(
        _PATH, json={"name": "bad name!", "url": "https://mcp.example.com/shttp"}
    )
    assert resp.status_code == 422
