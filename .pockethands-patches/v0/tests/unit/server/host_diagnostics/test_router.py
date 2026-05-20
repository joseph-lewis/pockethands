"""Smoke tests for host_diagnostics.router (PRD §11 T-AP-H2).

PRD exit-criteria targets:
  1. GET /api/v1/admin/host-diagnostics returns the command list.
  2. GET /api/v1/admin/host-diagnostics/run?command=uptime returns 200 with
     a stdout field.
  3. GET ?command=ls returns 200 with exit_code=2 (unknown command).

The tests mount only the diagnostics router on a throwaway FastAPI app and
monkeypatch ``router_module.get_user_auth`` so we do not require a real
JWT or upstream OpenHands DI. ``run_diagnostic`` is patched per-test for
deterministic exit codes / stdout shapes (the dispatcher itself is exercised
by ``test_dispatch.py``)."""
from __future__ import annotations

from typing import Any

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.host_diagnostics import router as router_module
from openhands.server.host_diagnostics.dispatch import DiagnosticResult


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.diagnostics_router)
    return app


def _patch_user_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)
    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


@pytest.fixture
def client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, 'joseph-lewis')
    return TestClient(_make_app())


@pytest.fixture
def anon_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, None)
    return TestClient(_make_app())


# --------------------------------------------------------------------------- #
# PRD exit-criteria #1 — GET "" returns the command list
# --------------------------------------------------------------------------- #


def test_list_commands_returns_static_and_parameterized(client: TestClient) -> None:
    resp = client.get('/api/v1/admin/host-diagnostics')
    assert resp.status_code == 200
    body = resp.json()
    assert 'static_commands' in body
    assert 'parameterized' in body
    assert isinstance(body['static_commands'], list)
    # Must include the 7 static command_ids from dispatch._STATIC.
    expected = {
        'df_h', 'docker_ps', 'oh_mcp_status', 'uptime',
        'memory', 'disk_usage', 'journalctl_tail',
    }
    assert expected.issubset(set(body['static_commands']))
    assert 'docker_logs_oh_mcp_<name>' in body['parameterized']
    # Regex pattern is surfaced to the client so it can validate names.
    assert '[a-z]' in body['parameterized']['docker_logs_oh_mcp_<name>']


# --------------------------------------------------------------------------- #
# PRD exit-criteria #2 — GET /run?command=uptime returns 200 with stdout
# --------------------------------------------------------------------------- #


def test_run_uptime_returns_200_with_stdout(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    captured: dict[str, Any] = {}

    def _fake_run_diagnostic(command_id: str) -> DiagnosticResult:
        captured['command_id'] = command_id
        return DiagnosticResult(
            command_id=command_id,
            exit_code=0,
            stdout=' 10:42:00 up 7 days, 3:14, 0 users, load average: 0.10, 0.05, 0.01\n',
            stderr='',
            duration_seconds=0.012,
            truncated=False,
        )

    monkeypatch.setattr(router_module, 'run_diagnostic', _fake_run_diagnostic)
    resp = client.get('/api/v1/admin/host-diagnostics/run', params={'command': 'uptime'})
    assert resp.status_code == 200
    body = resp.json()
    assert body['command_id'] == 'uptime'
    assert body['exit_code'] == 0
    assert 'load average' in body['stdout']
    assert body['stderr'] == ''
    assert body['truncated'] is False
    assert isinstance(body['duration_seconds'], float)
    assert captured['command_id'] == 'uptime'


# --------------------------------------------------------------------------- #
# PRD exit-criteria #3 — GET ?command=ls returns 200 with exit_code=2
# --------------------------------------------------------------------------- #


def test_run_unknown_command_returns_200_with_exit_code_2(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    def _fake_run_diagnostic(command_id: str) -> DiagnosticResult:
        return DiagnosticResult(
            command_id=command_id,
            exit_code=2,
            stdout='',
            stderr=f"unknown command: {command_id!r}. Allowed: [...]",
            duration_seconds=0.0,
            truncated=False,
        )

    monkeypatch.setattr(router_module, 'run_diagnostic', _fake_run_diagnostic)
    resp = client.get('/api/v1/admin/host-diagnostics/run', params={'command': 'ls'})
    assert resp.status_code == 200
    body = resp.json()
    assert body['command_id'] == 'ls'
    assert body['exit_code'] == 2
    assert body['stdout'] == ''
    assert 'unknown command' in body['stderr']


# --------------------------------------------------------------------------- #
# Auth — anonymous requests must 401 on every endpoint
# --------------------------------------------------------------------------- #


def test_list_commands_requires_auth(anon_client: TestClient) -> None:
    resp = anon_client.get('/api/v1/admin/host-diagnostics')
    assert resp.status_code == 401


def test_run_requires_auth(anon_client: TestClient) -> None:
    resp = anon_client.get(
        '/api/v1/admin/host-diagnostics/run', params={'command': 'uptime'}
    )
    assert resp.status_code == 401


# --------------------------------------------------------------------------- #
# Missing ?command parameter must 422 (FastAPI validation)
# --------------------------------------------------------------------------- #


def test_run_without_command_is_422(client: TestClient) -> None:
    resp = client.get('/api/v1/admin/host-diagnostics/run')
    assert resp.status_code == 422


# --------------------------------------------------------------------------- #
# Truncation flag is propagated through the JSON body
# --------------------------------------------------------------------------- #


def test_run_truncated_flag_propagates(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    big_stdout = 'x' * 100 + '\n[TRUNCATED]'

    def _fake_run_diagnostic(command_id: str) -> DiagnosticResult:
        return DiagnosticResult(
            command_id=command_id,
            exit_code=0,
            stdout=big_stdout,
            stderr='',
            duration_seconds=0.05,
            truncated=True,
        )

    monkeypatch.setattr(router_module, 'run_diagnostic', _fake_run_diagnostic)
    resp = client.get(
        '/api/v1/admin/host-diagnostics/run', params={'command': 'docker_ps'}
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['truncated'] is True
    assert '[TRUNCATED]' in body['stdout']


# --------------------------------------------------------------------------- #
# Timeout reflects through as exit_code=124 (dispatcher contract)
# --------------------------------------------------------------------------- #


def test_run_timeout_exit_124(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    def _fake_run_diagnostic(command_id: str) -> DiagnosticResult:
        return DiagnosticResult(
            command_id=command_id,
            exit_code=124,
            stdout='',
            stderr='timeout',
            duration_seconds=30.0,
            truncated=False,
        )

    monkeypatch.setattr(router_module, 'run_diagnostic', _fake_run_diagnostic)
    resp = client.get(
        '/api/v1/admin/host-diagnostics/run',
        params={'command': 'journalctl_tail'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['exit_code'] == 124
    assert body['stderr'] == 'timeout'


# --------------------------------------------------------------------------- #
# Parameterized docker_logs_oh_mcp_<name> reaches the dispatcher verbatim
# --------------------------------------------------------------------------- #


def test_run_docker_logs_param_passes_command_id_through(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    captured: dict[str, Any] = {}

    def _fake_run_diagnostic(command_id: str) -> DiagnosticResult:
        captured['command_id'] = command_id
        return DiagnosticResult(
            command_id=command_id,
            exit_code=0,
            stdout='line1\nline2\n',
            stderr='',
            duration_seconds=0.07,
            truncated=False,
        )

    monkeypatch.setattr(router_module, 'run_diagnostic', _fake_run_diagnostic)
    resp = client.get(
        '/api/v1/admin/host-diagnostics/run',
        params={'command': 'docker_logs_oh_mcp_sentinel'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['command_id'] == 'docker_logs_oh_mcp_sentinel'
    assert captured['command_id'] == 'docker_logs_oh_mcp_sentinel'
