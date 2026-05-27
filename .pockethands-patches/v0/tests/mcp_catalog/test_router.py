"""Smoke tests for mcp_catalog.router (PRD §10 T-AP-G4).

The PRD spec lists the 4 endpoints + exit criteria:
  - File exists, registered in overlay app.py
  - Smoke tests: POST /reload returns ReconcileReport JSON; GET / returns
    status list

These tests use FastAPI's TestClient against a minimal app that mounts only
the catalog router. The `get_user_auth` dependency and the underlying
`reconcile` / `current_status` helpers are stubbed via monkeypatch so the
test exercises the router contract WITHOUT requiring docker, a real JWT,
or the OpenHands settings store.
"""
from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_catalog import router as router_module
from openhands.server.mcp_catalog.reconciler import ReconcileReport


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _make_app() -> FastAPI:
    """Build a throwaway FastAPI app that mounts only the catalog router.
    Auth is patched per-fixture by monkeypatching `router_module.get_user_auth`,
    so the test isolates the router contract from the full overlay app."""
    app = FastAPI()
    app.include_router(router_module.catalog_router)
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


@pytest.fixture
def non_admin_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    # `github-99999` sanitises to itself and is NOT in the default admin
    # allowlist (`OH_ADMIN_USER_SAFE_IDS` default `joseph-lewis`).
    _patch_user_auth(monkeypatch, 'github-99999')
    return TestClient(_make_app())


# --------------------------------------------------------------------------- #
# Tests                                                                       #
# --------------------------------------------------------------------------- #


def test_reload_returns_report_dict(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    captured: dict[str, Any] = {}

    def _fake_reconcile(*, repo_catalog_dir: Path, **kw: Any) -> ReconcileReport:
        captured['repo_catalog_dir'] = repo_catalog_dir
        rep = ReconcileReport(
            valid_entries=2,
            built=['sentinel'],
            started=['sentinel', 'obsidian'],
            duration_seconds=1.25,
        )
        return rep

    monkeypatch.setattr(router_module, 'reconcile', _fake_reconcile)
    resp = client.post('/api/v1/admin/mcp-catalog/reload')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['valid_entries'] == 2
    assert body['built'] == ['sentinel']
    assert body['started'] == ['sentinel', 'obsidian']
    assert body['duration_seconds'] == 1.25
    # Every ReconcileReport field is serialised, even empty defaults.
    for k in ('pulled', 'unchanged', 'build_failed', 'validation_errors', 'runtime_errors'):
        assert k in body
    assert captured['repo_catalog_dir'] == router_module._repo_catalog_dir()


def test_list_catalog_returns_status_list(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    def _fake_current_status(*, repo_catalog_dir: Path, **kw: Any) -> list[dict[str, Any]]:
        return [
            {
                'name': 'sentinel',
                'image': 'built-locally',
                'port': 8765,
                'description': 'Sentinel MCP',
                'status': 'Up 5 minutes',
                'last_health': None,
                'errors': [],
                'disabled': False,
            },
        ]

    monkeypatch.setattr(router_module, 'current_status', _fake_current_status)
    resp = client.get('/api/v1/admin/mcp-catalog')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert isinstance(body, list)
    assert body[0]['name'] == 'sentinel'
    assert body[0]['status'].startswith('Up')


def test_logs_endpoint_returns_combined_logs(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    build_logs_dir = tmp_path / 'build-logs'
    build_logs_dir.mkdir()
    (build_logs_dir / 'sentinel-20260520T000000Z.log').write_text(
        '\n'.join(f'line {i}' for i in range(20)) + '\n'
    )
    monkeypatch.setattr(router_module, 'BUILD_LOGS_DIR', build_logs_dir)

    calls: list[list[str]] = []

    class _FakeProc:
        def __init__(self) -> None:
            self.stdout = 'runtime line 1\nruntime line 2\n'
            self.stderr = ''
            self.returncode = 0

    def _fake_run(argv, **kw):  # type: ignore[no-untyped-def]
        calls.append(list(argv))
        return _FakeProc()

    monkeypatch.setattr(router_module.subprocess, 'run', _fake_run)

    resp = client.get('/api/v1/admin/mcp-catalog/sentinel/logs?tail=5')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['name'] == 'sentinel'
    assert 'line 19' in body['build_log']
    assert 'line 14' not in body['build_log']  # tail trimmed
    assert 'runtime line 1' in body['runtime_log']
    assert body['runtime_returncode'] == 0
    assert calls == [
        ['docker', 'logs', '--tail', '5', 'oh-mcp-sentinel'],
    ]


def test_logs_endpoint_reports_nonzero_docker_rc(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """A failed `docker logs` returns 200 with the stderr inline AND
    `runtime_returncode != 0` so callers (and the Flutter UI) can tell
    the runtime fetch failed without parsing prose."""
    monkeypatch.setattr(router_module, 'BUILD_LOGS_DIR', tmp_path / 'no-logs')

    class _FailProc:
        def __init__(self) -> None:
            self.stdout = ''
            self.stderr = 'Error: No such container: oh-mcp-sentinel\n'
            self.returncode = 1

    monkeypatch.setattr(
        router_module.subprocess, 'run', lambda *a, **kw: _FailProc(),
    )
    resp = client.get('/api/v1/admin/mcp-catalog/sentinel/logs?tail=10')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['runtime_returncode'] == 1
    assert 'No such container' in body['runtime_log']


def test_logs_endpoint_rejects_bad_name(client: TestClient) -> None:
    resp = client.get('/api/v1/admin/mcp-catalog/..%2Fetc/logs')
    # Path validation rejects upstream (FastAPI may 404 the path segment) or
    # the regex rejects it; either way it must not 200.
    assert resp.status_code in (400, 404)

    resp = client.get('/api/v1/admin/mcp-catalog/UPPER/logs')
    assert resp.status_code == 400

    resp = client.get('/api/v1/admin/mcp-catalog/sentinel/logs?tail=99999999')
    assert resp.status_code == 400


def test_build_status_returns_hash_and_log(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    hash_dir = tmp_path / 'build-state'
    log_dir = tmp_path / 'build-logs'
    hash_dir.mkdir()
    log_dir.mkdir()
    (hash_dir / 'sentinel.sha256').write_text('abc123\n')
    (log_dir / 'sentinel-20260520T000000Z.log').write_text('ok\n')
    (log_dir / 'sentinel-20260520T010000Z.log').write_text('ok newer\n')

    monkeypatch.setattr(router_module, 'HASH_STATE_DIR', hash_dir)
    monkeypatch.setattr(router_module, 'BUILD_LOGS_DIR', log_dir)

    resp = client.get('/api/v1/admin/mcp-catalog/sentinel/build-status')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body == {
        'name': 'sentinel',
        'last_build_hash': 'abc123',
        'last_build_log': 'sentinel-20260520T010000Z.log',
        'built_at_least_once': True,
    }


def test_build_status_unknown_entry_returns_none(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    monkeypatch.setattr(router_module, 'HASH_STATE_DIR', tmp_path / 'hashes')
    monkeypatch.setattr(router_module, 'BUILD_LOGS_DIR', tmp_path / 'logs')

    resp = client.get('/api/v1/admin/mcp-catalog/dbmcp/build-status')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body == {
        'name': 'dbmcp',
        'last_build_hash': None,
        'last_build_log': None,
        'built_at_least_once': False,
    }


def test_anonymous_requests_get_401(anon_client: TestClient) -> None:
    for path, method in [
        ('/api/v1/admin/mcp-catalog/reload', 'POST'),
        ('/api/v1/admin/mcp-catalog', 'GET'),
        ('/api/v1/admin/mcp-catalog/sentinel/logs', 'GET'),
        ('/api/v1/admin/mcp-catalog/sentinel/build-status', 'GET'),
    ]:
        resp = anon_client.request(method, path)
        assert resp.status_code == 401, f'{method} {path} expected 401 got {resp.status_code}: {resp.text}'


# --------------------------------------------------------------------------- #
# T-MP-5 — admin-vs-public response shaping wired into GET /                  #
# --------------------------------------------------------------------------- #


def _entry_with_admin_fields() -> dict[str, Any]:
    return {
        'name': 'dbmcp',
        'image': 'built-locally',
        'port': 8901,
        'description': 'SQL Server bridge — connect your own SQL Server databases.',
        'status': 'Up 4 hours (healthy)',
        'last_health': '2026-05-27T00:00:00Z',
        'errors': ['some internal error'],
        'disabled': False,
    }


def _patch_status(monkeypatch: pytest.MonkeyPatch, entries: list[dict[str, Any]]) -> None:
    def _fake_current_status(*, repo_catalog_dir: Path, **kw: Any) -> list[dict[str, Any]]:
        return [dict(e) for e in entries]
    monkeypatch.setattr(router_module, 'current_status', _fake_current_status)


def test_non_admin_list_strips_admin_fields_and_uses_status_label(
    non_admin_client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A non-admin JWT sees the curated `status_label`, not the raw docker
    string, and none of the infra-leaking admin fields (AC-CAT-3/4)."""
    _patch_status(monkeypatch, [_entry_with_admin_fields()])
    resp = non_admin_client.get('/api/v1/admin/mcp-catalog')
    assert resp.status_code == 200, resp.text
    row = resp.json()[0]
    assert row['status_label'] == 'active'
    assert row == {
        'name': 'dbmcp',
        'description': 'SQL Server bridge — connect your own SQL Server databases.',
        'disabled': False,
        'status_label': 'active',
    }
    for k in ('image', 'port', 'status', 'last_health', 'errors'):
        assert k not in row


def test_admin_list_keeps_full_payload_plus_label(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """`joseph-lewis` is the default admin → full payload + `status_label`."""
    _patch_status(monkeypatch, [_entry_with_admin_fields()])
    resp = client.get('/api/v1/admin/mcp-catalog')
    assert resp.status_code == 200, resp.text
    row = resp.json()[0]
    assert row['status'] == 'Up 4 hours (healthy)'
    assert row['port'] == 8901
    assert row['image'] == 'built-locally'
    assert row['status_label'] == 'active'


def test_admin_allowlist_env_promotes_caller(
    non_admin_client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Adding the caller to `OH_ADMIN_USER_SAFE_IDS` makes them an admin —
    proving the catalog re-uses the same allowlist as the opt-in admin view."""
    monkeypatch.setenv('OH_ADMIN_USER_SAFE_IDS', 'joseph-lewis,github-99999')
    _patch_status(monkeypatch, [_entry_with_admin_fields()])
    resp = non_admin_client.get('/api/v1/admin/mcp-catalog')
    assert resp.status_code == 200, resp.text
    row = resp.json()[0]
    # Now sees the full payload despite being a different user.
    assert row['status'] == 'Up 4 hours (healthy)'
    assert row['port'] == 8901


def test_non_admin_drops_catalog_errors_sentinel(
    non_admin_client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The `_catalog_errors` sentinel `current_status` may append leaks
    validator output → dropped entirely for non-admins."""
    _patch_status(
        monkeypatch,
        [
            _entry_with_admin_fields(),
            {'_catalog_errors': ['bad.yml: missing field', '/internal/path']},
        ],
    )
    resp = non_admin_client.get('/api/v1/admin/mcp-catalog')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert len(body) == 1  # sentinel dropped, only the real entry survives
    assert body[0]['name'] == 'dbmcp'


def test_admin_keeps_catalog_errors_sentinel(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    _patch_status(
        monkeypatch,
        [
            _entry_with_admin_fields(),
            {'_catalog_errors': ['bad.yml: missing field']},
        ],
    )
    resp = client.get('/api/v1/admin/mcp-catalog')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert len(body) == 2
    assert body[1] == {'_catalog_errors': ['bad.yml: missing field']}


def test_repo_catalog_dir_respects_env(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', '/tmp/example-catalog')
    assert router_module._repo_catalog_dir() == Path('/tmp/example-catalog')
    monkeypatch.delenv('OH_MCP_CATALOG_REPO_PATH', raising=False)
    # Default is the reconciler's REPO_CATALOG_DEFAULT — exact value not asserted
    # to keep the test resilient if the default is ever bumped, only its type.
    assert isinstance(router_module._repo_catalog_dir(), Path)
