"""Cross-user isolation tests — the security backbone of the submission flow.

Per AGENTS.md rule 3 and the PRD §6 table, every scenario below MUST be a
real assertion: User B can never see, fetch, mutate, or delete User A's
submissions, and admin endpoints reject non-admins and anonymous callers.
"""
from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_community import (
    catalog_writer,
    routes_admin,
    routes_user,
)
from openhands.server.mcp_community.config import SUBMITTERS_ENV


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_user_auth(
    monkeypatch: pytest.MonkeyPatch,
    module,  # type: ignore[no-untyped-def]
    user_id: str | None,
) -> None:
    async def _fake(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(module, 'get_user_auth', _fake)


def _user_app() -> FastAPI:
    app = FastAPI()
    app.include_router(routes_user.user_router)
    return app


def _admin_app() -> FastAPI:
    app = FastAPI()
    app.include_router(routes_admin.admin_router)
    return app


@pytest.fixture(autouse=True)
def _wire_env(
    monkeypatch: pytest.MonkeyPatch,
    tmp_db_path: Path,
    tmp_catalog_dir: Path,
    tmp_locks_dir: Path,
) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, '*')
    monkeypatch.setattr(catalog_writer, '_reconciler_hook', lambda: None)


def _client_as(
    monkeypatch: pytest.MonkeyPatch, who: str | None, *, admin: bool = False,
) -> TestClient:
    if admin:
        _patch_user_auth(monkeypatch, routes_admin, who)
        return TestClient(_admin_app())
    _patch_user_auth(monkeypatch, routes_user, who)
    return TestClient(_user_app())


# ─── A submits; B's view is empty ────────────────────────────────────────────


def test_user_b_does_not_see_user_a_submission_in_list(
    monkeypatch: pytest.MonkeyPatch, valid_yaml: str,
) -> None:
    a = _client_as(monkeypatch, 'alice')
    a.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    b = _client_as(monkeypatch, 'bob')
    resp = b.get('/api/users/me/mcp-community/submissions')
    assert resp.status_code == 200
    assert resp.json() == {'submissions': []}


def test_user_b_gets_404_for_user_a_submission_detail(
    monkeypatch: pytest.MonkeyPatch, valid_yaml: str,
) -> None:
    a = _client_as(monkeypatch, 'alice')
    post = a.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    a_id = post.json()['id']

    b = _client_as(monkeypatch, 'bob')
    resp = b.get(f'/api/users/me/mcp-community/submissions/{a_id}')
    assert resp.status_code == 404


def test_user_b_cannot_withdraw_user_a_submission(
    monkeypatch: pytest.MonkeyPatch, valid_yaml: str,
) -> None:
    a = _client_as(monkeypatch, 'alice')
    post = a.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    a_id = post.json()['id']

    b = _client_as(monkeypatch, 'bob')
    resp = b.delete(f'/api/users/me/mcp-community/submissions/{a_id}')
    assert resp.status_code == 404


# ─── Admin endpoints reject non-admin / anon ─────────────────────────────────


def test_non_admin_authenticated_user_gets_403(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    c = _client_as(monkeypatch, 'alice', admin=True)
    resp = c.get('/api/v1/admin/mcp-community/submissions')
    assert resp.status_code == 403


def test_anonymous_gets_401_on_admin(monkeypatch: pytest.MonkeyPatch) -> None:
    c = _client_as(monkeypatch, None, admin=True)
    resp = c.get('/api/v1/admin/mcp-community/submissions')
    assert resp.status_code == 401


# ─── Tier gate ───────────────────────────────────────────────────────────────


def test_user_not_in_submitter_allowlist_gets_403(
    monkeypatch: pytest.MonkeyPatch, valid_yaml: str,
) -> None:
    monkeypatch.setenv(SUBMITTERS_ENV, 'bob')  # alice not listed
    a = _client_as(monkeypatch, 'alice')
    resp = a.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': valid_yaml},
    )
    assert resp.status_code == 403


# ─── Validator stays strict across boundaries ────────────────────────────────


def test_privileged_field_rejected_via_base_validator(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    a = _client_as(monkeypatch, 'alice')
    body = (
        'name: bad\n'
        'image: ghcr.io/me/bad:0.1.0\n'
        'port: 4500\n'
        'description: A useful community MCP description goes here.\n'
        'privileged: true\n'
        'isolation:\n'
        '  category: C\n'
        '  per_user_resource:\n'
        '    type: container_per_user\n'
        '    template: oh-mcp-bad-${user_safe_id}\n'
    )
    resp = a.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': body},
    )
    assert resp.status_code == 422


def test_latest_tag_rejected_via_base_validator(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    a = _client_as(monkeypatch, 'alice')
    body = (
        'name: bad\n'
        'image: ghcr.io/me/bad:latest\n'
        'port: 4500\n'
        'description: A useful community MCP description goes here.\n'
        'isolation:\n'
        '  category: C\n'
        '  per_user_resource:\n'
        '    type: container_per_user\n'
        '    template: oh-mcp-bad-${user_safe_id}\n'
    )
    resp = a.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': body},
    )
    assert resp.status_code == 422


def test_category_d_rejected_via_community_validator(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    a = _client_as(monkeypatch, 'alice')
    body = (
        'name: bad\n'
        'image: ghcr.io/me/bad:0.1.0\n'
        'port: 4500\n'
        'description: A useful community MCP description goes here.\n'
        'isolation:\n'
        '  category: D\n'
    )
    resp = a.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': body},
    )
    assert resp.status_code == 422


def test_per_user_pending_cap_enforced(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    a = _client_as(monkeypatch, 'alice')
    for n in ('one', 'two', 'three'):
        body = (
            f'name: {n}\n'
            f'image: ghcr.io/me/{n}:0.1.0\n'
            'port: 4500\n'
            'description: A useful community MCP description goes here.\n'
            'isolation:\n'
            '  category: C\n'
            '  per_user_resource:\n'
            '    type: container_per_user\n'
            f'    template: oh-mcp-{n}-${{user_safe_id}}\n'
        )
        resp = a.post(
            '/api/users/me/mcp-community/submissions',
            json={'yaml_body': body},
        )
        assert resp.status_code == 200, resp.text
    # 4th hits the cap.
    body = (
        'name: four\n'
        'image: ghcr.io/me/four:0.1.0\n'
        'port: 4500\n'
        'description: A useful community MCP description goes here.\n'
        'isolation:\n'
        '  category: C\n'
        '  per_user_resource:\n'
        '    type: container_per_user\n'
        '    template: oh-mcp-four-${user_safe_id}\n'
    )
    resp = a.post(
        '/api/users/me/mcp-community/submissions',
        json={'yaml_body': body},
    )
    assert resp.status_code == 429
