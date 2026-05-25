"""Smoke tests for the admin routes (PRD §4.5–§4.7).

The admin allowlist defaults to `joseph-lewis`. Non-admin signed-in
users get 403; anonymous callers get 401. We mount only the
`admin_router` on a throwaway app and stub the reconciler hook so
approvals don't try to start docker.
"""
from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_community import (
    catalog_writer,
    routes_admin,
    storage,
)


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_auth(
    monkeypatch: pytest.MonkeyPatch, user_id: str | None,
) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(routes_admin, 'get_user_auth', _fake_get_user_auth)


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(routes_admin.admin_router)
    return app


def _seed_pending(
    tmp_db_path: Path,
    name: str = 'my-cool-mcp',
    yaml_body: str | None = None,
) -> str:
    factory = storage.get_session_factory(tmp_db_path)
    body = yaml_body or (
        f'name: {name}\n'
        f'image: ghcr.io/me/{name}:0.1.0\n'
        'port: 4500\n'
        'description: A useful community MCP description goes here.\n'
        'isolation:\n'
        '  category: C\n'
        '  per_user_resource:\n'
        '    type: container_per_user\n'
        f'    template: oh-mcp-{name}-${{user_safe_id}}\n'
    )
    with factory() as session:
        row = storage.create_submission(
            session,
            submitter_safe_id='alice',
            name=name,
            yaml_body=body,
            max_pending=3,
        )
    return str(row['id'])


@pytest.fixture
def admin_client(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
    tmp_catalog_dir: Path,
    tmp_locks_dir: Path,
) -> TestClient:
    _patch_auth(monkeypatch, 'joseph-lewis')
    # No-op reconciler so approve doesn't try to call into docker.
    monkeypatch.setattr(catalog_writer, '_reconciler_hook', lambda: None)
    return TestClient(_make_app())


@pytest.fixture
def non_admin_client(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
    tmp_catalog_dir: Path,
    tmp_locks_dir: Path,
) -> TestClient:
    _patch_auth(monkeypatch, 'alice')
    return TestClient(_make_app())


@pytest.fixture
def anon_client(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
    tmp_catalog_dir: Path,
    tmp_locks_dir: Path,
) -> TestClient:
    _patch_auth(monkeypatch, None)
    return TestClient(_make_app())


def test_list_submissions_admin_only(
    non_admin_client: TestClient,
) -> None:
    resp = non_admin_client.get(
        '/api/v1/admin/mcp-community/submissions',
    )
    assert resp.status_code == 403


def test_list_submissions_requires_auth(anon_client: TestClient) -> None:
    resp = anon_client.get('/api/v1/admin/mcp-community/submissions')
    assert resp.status_code == 401


def test_list_submissions_returns_all(
    admin_client: TestClient, tmp_db_path: Path,
) -> None:
    _seed_pending(tmp_db_path, name='first')
    _seed_pending(tmp_db_path, name='second')
    resp = admin_client.get('/api/v1/admin/mcp-community/submissions')
    assert resp.status_code == 200
    submissions = resp.json()['submissions']
    assert {s['name'] for s in submissions} == {'first', 'second'}


def test_list_submissions_rejects_bad_status(
    admin_client: TestClient,
) -> None:
    resp = admin_client.get(
        '/api/v1/admin/mcp-community/submissions',
        params={'status': 'garbage'},
    )
    assert resp.status_code == 400


def test_get_one_submission_includes_yaml_body(
    admin_client: TestClient, tmp_db_path: Path,
) -> None:
    sid = _seed_pending(tmp_db_path)
    resp = admin_client.get(
        f'/api/v1/admin/mcp-community/submissions/{sid}',
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['id'] == sid
    assert 'yaml_body' in body and 'name: my-cool-mcp' in body['yaml_body']


def test_get_one_submission_404_for_unknown(
    admin_client: TestClient,
) -> None:
    resp = admin_client.get(
        '/api/v1/admin/mcp-community/submissions/nope',
    )
    assert resp.status_code == 404


def test_approve_flow_happy_path(
    admin_client: TestClient, tmp_db_path: Path, tmp_catalog_dir: Path,
) -> None:
    sid = _seed_pending(tmp_db_path)
    resp = admin_client.post(
        f'/api/v1/admin/mcp-community/submissions/{sid}/approve',
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['status'] == 'approved'
    assert body['catalog_yaml_path'].endswith('my-cool-mcp.yml')
    assert (tmp_catalog_dir / 'my-cool-mcp.yml').exists()


def test_reject_flow_happy_path(
    admin_client: TestClient, tmp_db_path: Path,
) -> None:
    sid = _seed_pending(tmp_db_path)
    resp = admin_client.post(
        f'/api/v1/admin/mcp-community/submissions/{sid}/reject',
        json={'reason': 'image returns 404 — please verify it is pushed'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['status'] == 'rejected'
    assert 'verify' in body['review_notes']


def test_reject_404_for_unknown(admin_client: TestClient) -> None:
    resp = admin_client.post(
        '/api/v1/admin/mcp-community/submissions/nope/reject',
        json={'reason': 'gone'},
    )
    assert resp.status_code == 404
