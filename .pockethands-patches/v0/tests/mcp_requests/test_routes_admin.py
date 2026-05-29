"""Tests for the admin Request-an-MCP list route (PRD §6.2 / tracker T12).

Mounts `user_router` (to seed rows) + `admin_router` on a throwaway FastAPI
app and monkeypatches `get_user_auth` on BOTH route modules so the tests
bypass JWT validation. The storage layer hits a real (tmp_path) SQLite file.

T12 acceptance: `GET /api/admin/mcp_requests` returns 401 anon, 403 non-admin,
200 admin (cross-user list), supports a `status` filter, and redacts
Bearer/api_key/token-looking values inside `raw_entry_json`.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_requests import routes_admin, routes_user, storage
from openhands.server.mcp_requests.config import ADMIN_IDS_ENV
from openhands.server.mcp_requests.routes_admin import (
    REDACTED,
    redact_raw_entry,
)


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(routes_admin, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.setattr(routes_user, 'get_user_auth', _fake_get_user_auth)


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(routes_user.user_router)
    app.include_router(routes_admin.admin_router)
    return app


def _seed_row(user_safe_id: str, **overrides: object) -> dict[str, object]:
    """Insert one row directly via storage (bypasses auth/rate-limit)."""
    factory = storage.get_session_factory()
    payload: dict[str, object] = {
        'mcp_name': 'Linear',
        'source_info': 'https://linear.app',
        'transport_hint': 'remote',
    }
    payload.update(overrides)
    with factory() as session:
        return storage.insert_request(session, user_safe_id=user_safe_id, **payload)  # type: ignore[arg-type]


# ─── Auth gate ───────────────────────────────────────────────────────────────


def test_list_requires_auth(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    _patch_auth(monkeypatch, None)
    resp = TestClient(_make_app()).get('/api/admin/mcp_requests')
    assert resp.status_code == 401


def test_list_rejects_non_admin(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    _patch_auth(monkeypatch, 'alice')
    resp = TestClient(_make_app()).get('/api/admin/mcp_requests')
    assert resp.status_code == 403


def test_list_allows_admin(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    _seed_row('alice')
    _seed_row('bob')
    _patch_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).get('/api/admin/mcp_requests')
    assert resp.status_code == 200
    body = resp.json()
    # Cross-user list — admin sees BOTH users' rows (PRD §6.2).
    owners = {r['user_safe_id'] for r in body['requests']}
    assert owners == {'alice', 'bob'}


# ─── Status filter ───────────────────────────────────────────────────────────


def test_status_filter(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    new_row = _seed_row('alice')
    accepted = _seed_row('bob')
    factory = storage.get_session_factory()
    with factory() as session:
        storage.update_request(
            session, request_id=str(accepted['id']), status='accepted',
        )
    _patch_auth(monkeypatch, 'joseph-lewis')
    client = TestClient(_make_app())

    only_new = client.get('/api/admin/mcp_requests', params={'status': 'new'})
    assert only_new.status_code == 200
    ids = {r['id'] for r in only_new.json()['requests']}
    assert ids == {str(new_row['id'])}

    only_accepted = client.get(
        '/api/admin/mcp_requests', params={'status': 'accepted'},
    )
    assert {r['id'] for r in only_accepted.json()['requests']} == {
        str(accepted['id'])
    }


def test_bad_status_filter_is_422(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    _patch_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).get(
        '/api/admin/mcp_requests', params={'status': 'bogus'},
    )
    assert resp.status_code == 422


# ─── Secret redaction ────────────────────────────────────────────────────────


def test_admin_list_redacts_secret_in_raw_entry(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    secret = 'sk-live-SUPERSECRET-DO-NOT-LEAK'
    raw = json.dumps(
        {
            'mcpServers': {
                'acme': {
                    'url': 'https://acme.example/mcp',
                    'headers': {'Authorization': f'Bearer {secret}'},
                    'env': {'API_KEY': secret},
                }
            }
        }
    )
    _seed_row('alice', raw_entry_json=raw)
    _patch_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).get('/api/admin/mcp_requests')
    assert resp.status_code == 200
    raw_out = resp.json()['requests'][0]['raw_entry_json']
    assert secret not in raw_out
    assert REDACTED in raw_out
    # Non-secret structure survives so the admin can still find the MCP.
    assert 'acme.example' in raw_out


# ─── PATCH triage (T13) ──────────────────────────────────────────────────────


def test_patch_requires_auth(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    row = _seed_row('alice')
    _patch_auth(monkeypatch, None)
    resp = TestClient(_make_app()).patch(
        f'/api/admin/mcp_requests/{row["id"]}', json={'status': 'reviewing'},
    )
    assert resp.status_code == 401


def test_patch_rejects_non_admin(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    row = _seed_row('alice')
    _patch_auth(monkeypatch, 'bob')
    resp = TestClient(_make_app()).patch(
        f'/api/admin/mcp_requests/{row["id"]}', json={'status': 'accepted'},
    )
    assert resp.status_code == 403


def test_patch_updates_status_and_note(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    row = _seed_row('alice')
    assert row['status'] == 'new'
    assert row['reviewed_at'] is None
    _patch_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).patch(
        f'/api/admin/mcp_requests/{row["id"]}',
        json={'status': 'accepted', 'admin_note': 'added to catalog'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['id'] == str(row['id'])
    assert body['status'] == 'accepted'
    assert body['admin_note'] == 'added to catalog'
    # Setting status stamps reviewed_at (PRD §6.2).
    assert body['reviewed_at'] is not None

    # Persisted — a fresh list reflects the new status.
    listed = TestClient(_make_app()).get(
        '/api/admin/mcp_requests', params={'status': 'accepted'},
    )
    assert {r['id'] for r in listed.json()['requests']} == {str(row['id'])}


def test_patch_note_only_leaves_status(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    row = _seed_row('alice')
    _patch_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).patch(
        f'/api/admin/mcp_requests/{row["id"]}', json={'admin_note': 'pinged user'},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body['admin_note'] == 'pinged user'
    # No status set → unchanged, and reviewed_at NOT stamped.
    assert body['status'] == 'new'
    assert body['reviewed_at'] is None


def test_patch_empty_body_is_400(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    row = _seed_row('alice')
    _patch_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).patch(
        f'/api/admin/mcp_requests/{row["id"]}', json={},
    )
    assert resp.status_code == 400


def test_patch_bad_status_is_422(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    row = _seed_row('alice')
    _patch_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).patch(
        f'/api/admin/mcp_requests/{row["id"]}', json={'status': 'bogus'},
    )
    assert resp.status_code == 422


def test_patch_unknown_id_is_404(
    monkeypatch: pytest.MonkeyPatch, tmp_db_path: Path,
) -> None:
    monkeypatch.setenv(ADMIN_IDS_ENV, 'joseph-lewis')
    _patch_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).patch(
        '/api/admin/mcp_requests/does-not-exist', json={'status': 'reviewing'},
    )
    assert resp.status_code == 404


# ─── redact_raw_entry unit coverage ──────────────────────────────────────────


def test_redact_none_passthrough() -> None:
    assert redact_raw_entry(None) is None


def test_redact_masks_secret_keys() -> None:
    out = redact_raw_entry(
        json.dumps({'token': 'abc123', 'name': 'fine', 'api_key': 'xyz'})
    )
    assert out is not None
    parsed = json.loads(out)
    assert parsed['token'] == REDACTED
    assert parsed['api_key'] == REDACTED
    assert parsed['name'] == 'fine'


def test_redact_non_json_scrubs_bearer() -> None:
    out = redact_raw_entry('authorization: Bearer abc.def-123 trailing')
    assert out is not None
    assert 'abc.def-123' not in out
    assert REDACTED in out
    assert 'trailing' in out
