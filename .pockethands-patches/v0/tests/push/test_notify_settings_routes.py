"""Isolation + happy-path tests for the Notify-settings endpoints (T-S4).

PRD: `.ralph/prd.md` §3.3 (the six new endpoints —
``GET/PUT /notify/settings``, ``GET/PUT/DELETE /notify/settings/projects``,
``PATCH /notify/keys/{id}``) + §0.4 (per-user isolation is non-negotiable:
every query filters by the auth-resolved ``user_id``; a client never supplies
one — ``extra="forbid"`` makes a smuggled ``user_id`` a 422).

The tracker line for T-S4 calls for: "full isolation matrix (user A cannot
read/write/rename user B's rows/keys), ``extra="forbid"`` → 422". These tests
drive ``notify_router`` through FastAPI's ``TestClient`` with:
- a real SQLite-backed session factory (so settings rows + minted keys
  round-trip across the multiple sessions the router opens per request via
  ``asyncio.to_thread``), and
- a swappable fake ``get_user_auth`` (for the JWT-authed paths), mirroring the
  precedent in ``test_notify_routes_isolation.py`` /
  ``test_notify_routes_dual_auth.py``.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

import pytest

pytest.importorskip('fastapi')
pytest.importorskip('sqlalchemy')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    NotifyProjectSettings,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)


# --------------------------------------------------------------------------
# Fixtures / helpers
# --------------------------------------------------------------------------


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'notify-settings-routes.db'))
    init_db(engine)
    return make_session_factory(engine)


def _seed_key(session_factory, user_id: str, key_id: str, plaintext: str,
              label: str = 'MacBook', revoked: bool = False) -> None:
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id=key_id,
                key_hash=hash_api_key(plaintext),
                user_id=user_id,
                label=label,
                created_at=now,
                revoked_at=now if revoked else None,
            )
        )


def _make_client(monkeypatch, session_factory, current_user: dict) -> TestClient:
    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(current_user['id'])

    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(notify_routes.notify_router)
    app.dependency_overrides[push_routes.get_session_factory] = (
        lambda: session_factory
    )
    return TestClient(app)


_GCK_A = 'Bearer gck_useraaaaaa'
_GCK_B = 'Bearer gck_userbbbbbb'


def _seed_two_user_keys(session_factory) -> None:
    _seed_key(session_factory, 'user-a', 'key-a', 'gck_useraaaaaa', 'A-laptop')
    _seed_key(session_factory, 'user-b', 'key-b', 'gck_userbbbbbb', 'B-laptop')


# --------------------------------------------------------------------------
# GET/PUT /notify/settings — happy path + canonicalisation
# --------------------------------------------------------------------------


def test_get_settings_default_for_new_user(tmp_path, monkeypatch):
    """A user with no stored row gets the canonical §3.4 defaults back."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.get(
        '/api/v1/notify/settings', headers={'Authorization': _GCK_A}
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    s = body['settings']
    assert s['version'] == 1
    assert s['auto_push']['enabled'] is False
    assert s['kinds']['finished'] is True
    assert body['updated_by'] == ''


def test_put_then_get_round_trips_via_gck(tmp_path, monkeypatch):
    """A partial PUT is deep-merged + persisted; GET returns canonical state."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    put = client.put(
        '/api/v1/notify/settings',
        headers={'Authorization': _GCK_A},
        json={'settings': {'auto_push': {'enabled': True}},
              'updated_by': 'cli:A-laptop'},
    )
    assert put.status_code == 200, put.text
    assert put.json()['settings']['auto_push']['enabled'] is True
    # Untouched defaults survive the partial merge.
    assert put.json()['settings']['auto_push']['remote'] == 'origin'
    assert put.json()['updated_by'] == 'cli:A-laptop'

    get = client.get(
        '/api/v1/notify/settings', headers={'Authorization': _GCK_A}
    )
    assert get.json()['settings']['auto_push']['enabled'] is True
    assert get.json()['updated_by'] == 'cli:A-laptop'


def test_put_settings_via_jwt_stamps_app_source(tmp_path, monkeypatch):
    """The JWT (app) path resolves identity from the token + stamps 'app'."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42'})

    put = client.put(
        '/api/v1/notify/settings',
        json={'settings': {'min_duration_seconds': 30}},
    )
    assert put.status_code == 200, put.text
    assert put.json()['settings']['min_duration_seconds'] == 30
    assert put.json()['updated_by'] == 'app'


# --------------------------------------------------------------------------
# §0.4 isolation — global settings
# --------------------------------------------------------------------------


def test_global_settings_isolated_between_users(tmp_path, monkeypatch):
    """A's PUT never bleeds into B's settings (different bound users)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/notify/settings',
        headers={'Authorization': _GCK_A},
        json={'settings': {'auto_push': {'enabled': True}}},
    )

    # B still sees the default (auto_push OFF).
    b = client.get(
        '/api/v1/notify/settings', headers={'Authorization': _GCK_B}
    )
    assert b.json()['settings']['auto_push']['enabled'] is False


# --------------------------------------------------------------------------
# extra="forbid" + schema validation → 422
# --------------------------------------------------------------------------


def test_put_settings_extra_field_is_422(tmp_path, monkeypatch):
    """A stray top-level body field → 422 (schema ``extra="forbid"``)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/notify/settings',
        headers={'Authorization': _GCK_A},
        json={'settings': {}, 'surprise': 'boom'},
    )
    assert resp.status_code == 422


def test_put_settings_cannot_smuggle_user_id_is_422(tmp_path, monkeypatch):
    """A body ``user_id`` field is forbidden (422) — never an isolation input."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/notify/settings',
        headers={'Authorization': _GCK_A},
        json={'settings': {}, 'user_id': 'victim'},
    )
    assert resp.status_code == 422


def test_put_settings_unknown_inner_key_is_422(tmp_path, monkeypatch):
    """An unknown key INSIDE the settings blob → 422 (§3.4 validator)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/notify/settings',
        headers={'Authorization': _GCK_A},
        json={'settings': {'auto_push': {'enabled': True, 'bogus': 1}}},
    )
    assert resp.status_code == 422


def test_put_settings_bad_enum_is_422(tmp_path, monkeypatch):
    """A bad enum value (commit_message.mode) → 422 (§3.4 validator)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/notify/settings',
        headers={'Authorization': _GCK_A},
        json={'settings': {'commit_message': {'mode': 'nonsense'}}},
    )
    assert resp.status_code == 422


# --------------------------------------------------------------------------
# neither auth → 401
# --------------------------------------------------------------------------


def test_settings_no_auth_is_401(tmp_path, monkeypatch):
    """No ``gck_`` key AND no JWT identity → 401 on GET and PUT."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    assert client.get('/api/v1/notify/settings').status_code == 401
    assert client.put(
        '/api/v1/notify/settings', json={'settings': {}}
    ).status_code == 401


def test_settings_revoked_gck_is_401(tmp_path, monkeypatch):
    """A revoked ``gck_`` key → 401 (no fall-through to JWT)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'user-a', 'key-a', 'gck_useraaaaaa',
              revoked=True)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:99'})

    resp = client.get(
        '/api/v1/notify/settings', headers={'Authorization': _GCK_A}
    )
    assert resp.status_code == 401


# --------------------------------------------------------------------------
# Per-project overrides — upsert, merge, list
# --------------------------------------------------------------------------


def test_project_override_merges_over_global_in_get(tmp_path, monkeypatch):
    """GET with ``repo_key`` deep-merges the repo override over the global blob."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    # Global: auto_push OFF (default). Override for repo 'abc': auto_push ON.
    client.put(
        '/api/v1/notify/settings/projects/abc',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'auto_push': {'enabled': True}},
              'repo_label': 'me/abc'},
    )

    merged = client.get(
        '/api/v1/notify/settings',
        headers={'Authorization': _GCK_A},
        params={'repo_key': 'abc'},
    )
    assert merged.status_code == 200, merged.text
    assert merged.json()['settings']['auto_push']['enabled'] is True

    # Without the repo_key, the global default (OFF) is what comes back.
    glob = client.get(
        '/api/v1/notify/settings', headers={'Authorization': _GCK_A}
    )
    assert glob.json()['settings']['auto_push']['enabled'] is False


def test_get_with_new_repo_key_upserts_label(tmp_path, monkeypatch):
    """GET with a brand-new ``repo_key`` upserts the label so it lists later."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.get(
        '/api/v1/notify/settings',
        headers={'Authorization': _GCK_A},
        params={'repo_key': 'fresh', 'repo_label': 'me/fresh'},
    )

    listing = client.get(
        '/api/v1/notify/settings/projects', headers={'Authorization': _GCK_A}
    )
    assert listing.status_code == 200, listing.text
    repos = {r['repo_key']: r for r in listing.json()}
    assert 'fresh' in repos
    assert repos['fresh']['repo_label'] == 'me/fresh'
    assert repos['fresh']['overrides'] == {}


def test_list_projects_only_returns_callers_rows(tmp_path, monkeypatch):
    """A's project list never includes B's overrides (§0.4 isolation)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/notify/settings/projects/repoA',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'auto_push': {'enabled': True}}},
    )
    client.put(
        '/api/v1/notify/settings/projects/repoB',
        headers={'Authorization': _GCK_B},
        json={'overrides': {'auto_push': {'enabled': True}}},
    )

    a = client.get(
        '/api/v1/notify/settings/projects', headers={'Authorization': _GCK_A}
    )
    a_keys = {r['repo_key'] for r in a.json()}
    assert a_keys == {'repoA'}


def test_project_override_put_extra_field_is_422(tmp_path, monkeypatch):
    """A stray field on the project PUT body → 422 (``extra="forbid"``)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/notify/settings/projects/abc',
        headers={'Authorization': _GCK_A},
        json={'overrides': {}, 'user_id': 'victim'},
    )
    assert resp.status_code == 422


def test_project_override_put_bad_inner_value_is_422(tmp_path, monkeypatch):
    """An invalid override value → 422 (§3.4 validator runs on overrides too)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/notify/settings/projects/abc',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'auto_push': {'enabled': 'yes-please'}}},
    )
    assert resp.status_code == 422


# --------------------------------------------------------------------------
# DELETE /notify/settings/projects/{repo_key} — isolation matrix
# --------------------------------------------------------------------------


def test_delete_own_override_reverts_to_global(tmp_path, monkeypatch):
    """A user can delete their own override; it disappears from the listing."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/notify/settings/projects/abc',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'auto_push': {'enabled': True}}},
    )
    deleted = client.request(
        'DELETE', '/api/v1/notify/settings/projects/abc',
        headers={'Authorization': _GCK_A},
    )
    assert deleted.status_code == 200, deleted.text
    assert deleted.json() == {'ok': True}

    listing = client.get(
        '/api/v1/notify/settings/projects', headers={'Authorization': _GCK_A}
    )
    assert listing.json() == []


def test_delete_missing_override_is_404(tmp_path, monkeypatch):
    """Deleting a non-existent override → 404."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.request(
        'DELETE', '/api/v1/notify/settings/projects/nope',
        headers={'Authorization': _GCK_A},
    )
    assert resp.status_code == 404


def test_cannot_delete_another_users_override(tmp_path, monkeypatch):
    """A's DELETE of B's repo_key → 404, and B's override stays intact (§0.4)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    # B creates an override for 'shared-key'.
    client.put(
        '/api/v1/notify/settings/projects/shared-key',
        headers={'Authorization': _GCK_B},
        json={'overrides': {'auto_push': {'enabled': True}}},
    )

    # A tries to delete B's row (same repo_key string) → clean miss.
    resp = client.request(
        'DELETE', '/api/v1/notify/settings/projects/shared-key',
        headers={'Authorization': _GCK_A},
    )
    assert resp.status_code == 404

    # B's row is untouched.
    with session_factory() as session:
        row = session.get(NotifyProjectSettings, ('user-b', 'shared-key'))
        assert row is not None


def test_cannot_write_then_read_across_users(tmp_path, monkeypatch):
    """A writes an override for a repo_key; B writing the SAME repo_key keeps a
    SEPARATE row (composite PK is (user_id, repo_key)) — no cross-user clobber."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/notify/settings/projects/dup',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'auto_push': {'default_branch': 'a-branch'}}},
    )
    client.put(
        '/api/v1/notify/settings/projects/dup',
        headers={'Authorization': _GCK_B},
        json={'overrides': {'auto_push': {'default_branch': 'b-branch'}}},
    )

    a = client.get(
        '/api/v1/notify/settings', headers={'Authorization': _GCK_A},
        params={'repo_key': 'dup'},
    )
    b = client.get(
        '/api/v1/notify/settings', headers={'Authorization': _GCK_B},
        params={'repo_key': 'dup'},
    )
    assert a.json()['settings']['auto_push']['default_branch'] == 'a-branch'
    assert b.json()['settings']['auto_push']['default_branch'] == 'b-branch'


# --------------------------------------------------------------------------
# PATCH /notify/keys/{id} — rename, isolation matrix
# --------------------------------------------------------------------------


def test_rename_own_key(tmp_path, monkeypatch):
    """The JWT owner can rename their own connected machine's label."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:7', 'key-7', 'gck_xxxxxxxxxx', 'Old')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:7'})

    resp = client.patch(
        '/api/v1/notify/keys/key-7', json={'label': 'New Name'}
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()['label'] == 'New Name'
    assert resp.json()['id'] == 'key-7'


def test_cannot_rename_another_users_key(tmp_path, monkeypatch):
    """Renaming a key owned by another user → 404, and the label is unchanged."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'user-b', 'key-b', 'gck_userbbbbbb', 'B-orig')
    # Caller is user-a (JWT), trying to rename user-b's key.
    client = _make_client(monkeypatch, session_factory, {'id': 'user-a'})

    resp = client.patch(
        '/api/v1/notify/keys/key-b', json={'label': 'Hijacked'}
    )
    assert resp.status_code == 404

    with session_factory() as session:
        row = session.get(AgentApiKey, 'key-b')
        assert row.label == 'B-orig'


def test_rename_missing_key_is_404(tmp_path, monkeypatch):
    """Renaming a non-existent key → 404."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:7'})

    resp = client.patch(
        '/api/v1/notify/keys/ghost', json={'label': 'x'}
    )
    assert resp.status_code == 404


def test_rename_revoked_key_is_404(tmp_path, monkeypatch):
    """A revoked key is invisible to rename (it is not a connected machine)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:7', 'key-7', 'gck_xxxxxxxxxx', 'Old',
              revoked=True)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:7'})

    resp = client.patch(
        '/api/v1/notify/keys/key-7', json={'label': 'New'}
    )
    assert resp.status_code == 404


def test_rename_key_extra_field_is_422(tmp_path, monkeypatch):
    """A stray field on the rename body → 422 (``extra="forbid"``)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:7', 'key-7', 'gck_xxxxxxxxxx', 'Old')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:7'})

    resp = client.patch(
        '/api/v1/notify/keys/key-7',
        json={'label': 'New', 'user_id': 'victim'},
    )
    assert resp.status_code == 422


def test_rename_key_empty_label_is_422(tmp_path, monkeypatch):
    """An empty label is rejected (min_length=1) → 422."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'github:7', 'key-7', 'gck_xxxxxxxxxx', 'Old')
    client = _make_client(monkeypatch, session_factory, {'id': 'github:7'})

    resp = client.patch('/api/v1/notify/keys/key-7', json={'label': ''})
    assert resp.status_code == 422


def test_rename_key_requires_jwt_not_gck(tmp_path, monkeypatch):
    """``PATCH /keys/{id}`` is JWT-only — a ``gck_`` key alone (no JWT) → 401."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'user-a', 'key-a', 'gck_useraaaaaa', 'A')
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.patch(
        '/api/v1/notify/keys/key-a',
        headers={'Authorization': _GCK_A},
        json={'label': 'New'},
    )
    assert resp.status_code == 401
