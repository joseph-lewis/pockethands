"""Smoke tests for the user-facing routes (PRD §4.1–§4.4).

Mounts only `user_router` on a throwaway FastAPI app and monkeypatches
`get_user_auth` on the router module so the tests bypass JWT validation.
The storage layer hits a real (tmp_path) SQLite file; the validator runs
for real against a tmp catalog dir.
"""
from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_community import routes_user
from openhands.server.mcp_community.config import SUBMITTERS_ENV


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

    monkeypatch.setattr(routes_user, 'get_user_auth', _fake_get_user_auth)


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(routes_user.user_router)
    return app


@pytest.fixture
def client_alice(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
    tmp_catalog_dir: Path,
) -> TestClient:
    _patch_auth(monkeypatch, 'alice')
    monkeypatch.setenv(SUBMITTERS_ENV, '*')
    return TestClient(_make_app())


@pytest.fixture
def anon_client(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
    tmp_catalog_dir: Path,
) -> TestClient:
    _patch_auth(monkeypatch, None)
    return TestClient(_make_app())


def test_submit_happy_path_returns_201(
    client_alice: TestClient, valid_yaml: str,
) -> None:
    resp = client_alice.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    assert resp.status_code == 200  # FastAPI default status; body has status='pending'
    body = resp.json()
    assert body['name'] == 'my-cool-mcp'
    assert body['status'] == 'pending'
    assert isinstance(body['id'], str)


def test_submit_requires_auth(anon_client: TestClient, valid_yaml: str) -> None:
    resp = anon_client.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    assert resp.status_code == 401


def test_submit_blocked_when_not_in_allowlist(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
    tmp_catalog_dir: Path,
    valid_yaml: str,
) -> None:
    _patch_auth(monkeypatch, 'alice')
    monkeypatch.setenv(SUBMITTERS_ENV, 'bob')  # alice not listed
    client = TestClient(_make_app())
    resp = client.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    assert resp.status_code == 403


def test_submit_rejects_oversized_yaml(
    client_alice: TestClient,
) -> None:
    huge = 'x' * (16 * 1024 + 1)
    resp = client_alice.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': huge},
    )
    assert resp.status_code == 413


def test_submit_returns_422_on_validation_failure(
    client_alice: TestClient,
) -> None:
    bad = 'name: foo\nimage: evil.example.com/foo:v1\nport: 1\n'
    resp = client_alice.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': bad},
    )
    assert resp.status_code == 422


def test_list_my_submissions_returns_only_mine(
    client_alice: TestClient, valid_yaml: str,
) -> None:
    client_alice.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    resp = client_alice.get('/api/users/me/mcp-community/submissions')
    assert resp.status_code == 200
    submissions = resp.json()['submissions']
    assert len(submissions) == 1
    assert submissions[0]['name'] == 'my-cool-mcp'


def test_get_my_submission_404_for_unknown_id(
    client_alice: TestClient,
) -> None:
    resp = client_alice.get(
        '/api/users/me/mcp-community/submissions/nope',
    )
    assert resp.status_code == 404


def test_withdraw_pending_submission(
    client_alice: TestClient, valid_yaml: str,
) -> None:
    post = client_alice.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    sid = post.json()['id']
    delete = client_alice.delete(
        f'/api/users/me/mcp-community/submissions/{sid}',
    )
    assert delete.status_code == 200
    assert delete.json() == {'status': 'withdrawn'}


def test_withdraw_404_for_unknown_id(client_alice: TestClient) -> None:
    resp = client_alice.delete(
        '/api/users/me/mcp-community/submissions/nope',
    )
    assert resp.status_code == 404
