"""Isolation matrix + effective-merge/overridden-flag tests for the
project-settings endpoints (GoCode Project Settings PRD T-A3 / §4.2).

The tracker line for T-A3 calls for: "full isolation matrix, effective-merge
endpoint returns overridden-vs-inherited flags", with the ``notify`` sub-object
DELEGATED to the Notify store (no duplication) and ``extra="forbid"`` bodies.

These drive ``project_settings_router`` through FastAPI's ``TestClient`` with:
- a real SQLite-backed session factory (settings rows round-trip across the
  multiple sessions the router opens per request via ``asyncio.to_thread``), and
- a swappable fake ``get_user_auth`` (the JWT path) + seeded ``gck_`` keys (the
  CLI path) — mirroring ``test_notify_settings_routes.py``.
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
from openhands.server.push import project_settings_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    NotifyProjectSettings,
    ProjectSettingsOverride,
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
    engine = make_engine(str(tmp_path / 'project-settings-routes.db'))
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

    # The router reuses notify_routes._require_notify_identity, so the JWT seam
    # is notify_routes.get_user_auth.
    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)

    app = FastAPI()
    app.include_router(project_settings_routes.project_settings_router)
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
# GET /global — defaults posture (PRD §3.1 / A4)
# --------------------------------------------------------------------------


def test_get_global_default_for_new_user(tmp_path, monkeypatch):
    """A new user gets the canonical §3 defaults: Create-PR OFF, auto-publish
    OFF, protected-branch guard OFF, all phone-push toggles ON, notify present."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.get(
        '/api/v1/project-settings/global', headers={'Authorization': _GCK_A}
    )
    assert resp.status_code == 200, resp.text
    s = resp.json()['settings']
    assert s['version'] == 1
    assert s['git_publish']['mode'] == 'merge_push'
    assert s['git_publish']['auto_on_finish'] is False
    assert s['git_publish']['allow_protected_branch'] is False
    assert s['llm']['default_profile'] is None
    assert s['push']['autopilot_finished'] is True
    # Notify is delegated but present in the composed blob.
    assert 'auto_push' in s['notify']


def test_put_then_get_global_round_trips(tmp_path, monkeypatch):
    """A partial PUT is deep-merged + persisted; GET returns canonical state."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    put = client.put(
        '/api/v1/project-settings/global',
        headers={'Authorization': _GCK_A},
        json={'settings': {'git_publish': {'mode': 'create_pr'}},
              'updated_by': 'cli:A-laptop'},
    )
    assert put.status_code == 200, put.text
    assert put.json()['settings']['git_publish']['mode'] == 'create_pr'
    # Untouched defaults survive the partial merge.
    assert put.json()['settings']['git_publish']['auto_on_finish'] is False
    assert put.json()['updated_by'] == 'cli:A-laptop'

    get = client.get(
        '/api/v1/project-settings/global', headers={'Authorization': _GCK_A}
    )
    assert get.json()['settings']['git_publish']['mode'] == 'create_pr'


def test_put_global_via_jwt_stamps_app_source(tmp_path, monkeypatch):
    """The JWT (app) path resolves identity from the token + stamps 'app'."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:42'})

    put = client.put(
        '/api/v1/project-settings/global',
        json={'settings': {'git_publish': {'default_branch': 'dev'}}},
    )
    assert put.status_code == 200, put.text
    assert put.json()['settings']['git_publish']['default_branch'] == 'dev'
    assert put.json()['updated_by'] == 'app'


# --------------------------------------------------------------------------
# GET effective + overridden-vs-inherited flags (PRD §4.2 / A2 / A3)
# --------------------------------------------------------------------------


def test_effective_merges_override_and_reports_overridden(tmp_path, monkeypatch):
    """GET ?repo_key deep-merges the override over global AND lists overridden
    leaf paths; untouched fields are inherited (absent from `overridden`)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    # Global: merge_push (default). Override repo 'abc': create_pr + a branch.
    client.put(
        '/api/v1/project-settings/projects/abc',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'git_publish': {'mode': 'create_pr',
                                            'default_branch': 'main'}},
              'repo_label': 'me/abc'},
    )

    eff = client.get(
        '/api/v1/project-settings',
        headers={'Authorization': _GCK_A},
        params={'repo_key': 'abc'},
    )
    assert eff.status_code == 200, eff.text
    body = eff.json()
    assert body['settings']['git_publish']['mode'] == 'create_pr'
    assert body['settings']['git_publish']['default_branch'] == 'main'
    assert set(body['overridden']) == {
        'git_publish.mode', 'git_publish.default_branch'
    }
    # auto_on_finish was not overridden → inherited default.
    assert 'git_publish.auto_on_finish' not in body['overridden']
    assert body['settings']['git_publish']['auto_on_finish'] is False

    # Without repo_key, the global default (merge_push) comes back, no overrides.
    glob = client.get(
        '/api/v1/project-settings', headers={'Authorization': _GCK_A}
    )
    assert glob.json()['settings']['git_publish']['mode'] == 'merge_push'
    assert glob.json()['overridden'] == []


def test_effective_is_a_pure_read_no_notify_row_created(tmp_path, monkeypatch):
    """A project-settings GET never upserts a Notify row (pure read)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.get(
        '/api/v1/project-settings',
        headers={'Authorization': _GCK_A},
        params={'repo_key': 'untouched'},
    )
    with session_factory() as session:
        assert session.get(
            NotifyProjectSettings, ('user-a', 'untouched')
        ) is None


# --------------------------------------------------------------------------
# Notify delegation (PRD §4.2 / NG3 / R1)
# --------------------------------------------------------------------------


def test_notify_diff_routed_to_notify_store_not_duplicated(tmp_path, monkeypatch):
    """A `notify` sub-object on a project PUT lands in the Notify store and is
    NOT duplicated into the project_settings override row."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/project-settings/projects/abc',
        headers={'Authorization': _GCK_A},
        json={'overrides': {
            'git_publish': {'mode': 'create_pr'},
            'notify': {'auto_push': {'enabled': True}},
        }},
    )

    # The Notify row holds the notify diff.
    with session_factory() as session:
        n = session.get(NotifyProjectSettings, ('user-a', 'abc'))
        assert n is not None
        assert 'auto_push' in n.overrides_json
        # The project_settings override row must NOT carry a `notify` key.
        ps = session.get(ProjectSettingsOverride, ('user-a', 'abc'))
        assert ps is not None
        assert 'notify' not in ps.overrides_json

    # The effective blob reflects the delegated notify override + flags it.
    eff = client.get(
        '/api/v1/project-settings',
        headers={'Authorization': _GCK_A},
        params={'repo_key': 'abc'},
    ).json()
    assert eff['settings']['notify']['auto_push']['enabled'] is True
    assert 'notify.auto_push.enabled' in eff['overridden']


def test_global_notify_diff_routed_to_notify_store(tmp_path, monkeypatch):
    """A `notify` sub-object on the global PUT updates the Notify global blob."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/project-settings/global',
        headers={'Authorization': _GCK_A},
        json={'settings': {'notify': {'min_duration_seconds': 45}}},
    )
    g = client.get(
        '/api/v1/project-settings/global', headers={'Authorization': _GCK_A}
    ).json()
    assert g['settings']['notify']['min_duration_seconds'] == 45


# --------------------------------------------------------------------------
# §A7 isolation matrix
# --------------------------------------------------------------------------


def test_global_isolated_between_users(tmp_path, monkeypatch):
    """A's global PUT never bleeds into B's settings."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/project-settings/global',
        headers={'Authorization': _GCK_A},
        json={'settings': {'git_publish': {'mode': 'create_pr'}}},
    )
    b = client.get(
        '/api/v1/project-settings/global', headers={'Authorization': _GCK_B}
    )
    assert b.json()['settings']['git_publish']['mode'] == 'merge_push'


def test_list_projects_only_returns_callers_rows(tmp_path, monkeypatch):
    """A's project list never includes B's overrides (§A7 isolation)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/project-settings/projects/repoA',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'git_publish': {'mode': 'create_pr'}}},
    )
    client.put(
        '/api/v1/project-settings/projects/repoB',
        headers={'Authorization': _GCK_B},
        json={'overrides': {'git_publish': {'mode': 'create_pr'}}},
    )

    a = client.get(
        '/api/v1/project-settings/projects', headers={'Authorization': _GCK_A}
    )
    assert {r['repo_key'] for r in a.json()} == {'repoA'}


def test_separate_rows_per_user_for_same_repo_key(tmp_path, monkeypatch):
    """A and B writing the SAME repo_key keep SEPARATE rows (composite PK)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/project-settings/projects/dup',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'git_publish': {'default_branch': 'a-branch'}}},
    )
    client.put(
        '/api/v1/project-settings/projects/dup',
        headers={'Authorization': _GCK_B},
        json={'overrides': {'git_publish': {'default_branch': 'b-branch'}}},
    )

    a = client.get('/api/v1/project-settings', headers={'Authorization': _GCK_A},
                   params={'repo_key': 'dup'})
    b = client.get('/api/v1/project-settings', headers={'Authorization': _GCK_B},
                   params={'repo_key': 'dup'})
    assert a.json()['settings']['git_publish']['default_branch'] == 'a-branch'
    assert b.json()['settings']['git_publish']['default_branch'] == 'b-branch'


def test_cannot_delete_another_users_override(tmp_path, monkeypatch):
    """A's DELETE of B's repo_key → 404; B's row stays intact (§A7)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/project-settings/projects/shared',
        headers={'Authorization': _GCK_B},
        json={'overrides': {'git_publish': {'mode': 'create_pr'}}},
    )
    resp = client.request(
        'DELETE', '/api/v1/project-settings/projects/shared',
        headers={'Authorization': _GCK_A},
    )
    assert resp.status_code == 404
    with session_factory() as session:
        assert session.get(
            ProjectSettingsOverride, ('user-b', 'shared')
        ) is not None


# --------------------------------------------------------------------------
# DELETE — revert to global (PS + delegated notify)
# --------------------------------------------------------------------------


def test_delete_own_override_reverts_to_global(tmp_path, monkeypatch):
    """A delete drops the override (and the delegated notify override) — the repo
    disappears from the listing and reverts to global defaults."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    client.put(
        '/api/v1/project-settings/projects/abc',
        headers={'Authorization': _GCK_A},
        json={'overrides': {
            'git_publish': {'mode': 'create_pr'},
            'notify': {'auto_push': {'enabled': True}},
        }},
    )
    deleted = client.request(
        'DELETE', '/api/v1/project-settings/projects/abc',
        headers={'Authorization': _GCK_A},
    )
    assert deleted.status_code == 200, deleted.text
    assert deleted.json() == {'ok': True}

    listing = client.get(
        '/api/v1/project-settings/projects', headers={'Authorization': _GCK_A}
    )
    assert listing.json() == []
    # Both stores reverted.
    with session_factory() as session:
        assert session.get(ProjectSettingsOverride, ('user-a', 'abc')) is None
        assert session.get(NotifyProjectSettings, ('user-a', 'abc')) is None


def test_delete_missing_override_is_404(tmp_path, monkeypatch):
    """Deleting a non-existent override → 404."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.request(
        'DELETE', '/api/v1/project-settings/projects/nope',
        headers={'Authorization': _GCK_A},
    )
    assert resp.status_code == 404


# --------------------------------------------------------------------------
# extra="forbid" + §3 validation → 422
# --------------------------------------------------------------------------


def test_put_global_extra_field_is_422(tmp_path, monkeypatch):
    """A stray top-level body field → 422 (``extra="forbid"``)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/project-settings/global',
        headers={'Authorization': _GCK_A},
        json={'settings': {}, 'surprise': 'boom'},
    )
    assert resp.status_code == 422


def test_put_global_cannot_smuggle_user_id_is_422(tmp_path, monkeypatch):
    """A body ``user_id`` field is forbidden (422) — never an isolation input."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/project-settings/global',
        headers={'Authorization': _GCK_A},
        json={'settings': {}, 'user_id': 'victim'},
    )
    assert resp.status_code == 422


def test_put_global_unknown_inner_key_is_422(tmp_path, monkeypatch):
    """An unknown key INSIDE the §3 blob → 422 (validator)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/project-settings/global',
        headers={'Authorization': _GCK_A},
        json={'settings': {'git_publish': {'mode': 'merge_push', 'bogus': 1}}},
    )
    assert resp.status_code == 422


def test_put_global_bad_enum_is_422(tmp_path, monkeypatch):
    """A bad enum value (git_publish.mode) → 422 (validator)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/project-settings/global',
        headers={'Authorization': _GCK_A},
        json={'settings': {'git_publish': {'mode': 'nonsense'}}},
    )
    assert resp.status_code == 422


def test_project_override_bad_notify_value_is_422(tmp_path, monkeypatch):
    """An invalid delegated `notify` value → 422 (Notify validator runs)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    resp = client.put(
        '/api/v1/project-settings/projects/abc',
        headers={'Authorization': _GCK_A},
        json={'overrides': {'notify': {'auto_push': {'enabled': 'yes-please'}}}},
    )
    assert resp.status_code == 422


# --------------------------------------------------------------------------
# neither auth → 401
# --------------------------------------------------------------------------


def test_no_auth_is_401(tmp_path, monkeypatch):
    """No ``gck_`` key AND no JWT identity → 401 on GET and PUT."""
    session_factory = _make_session_factory(tmp_path)
    client = _make_client(monkeypatch, session_factory, {'id': None})

    assert client.get('/api/v1/project-settings/global').status_code == 401
    assert client.put(
        '/api/v1/project-settings/global', json={'settings': {}}
    ).status_code == 401


def test_revoked_gck_is_401(tmp_path, monkeypatch):
    """A revoked ``gck_`` key → 401 (no fall-through to JWT)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_key(session_factory, 'user-a', 'key-a', 'gck_useraaaaaa', revoked=True)
    client = _make_client(monkeypatch, session_factory, {'id': 'github:99'})

    resp = client.get(
        '/api/v1/project-settings/global', headers={'Authorization': _GCK_A}
    )
    assert resp.status_code == 401
