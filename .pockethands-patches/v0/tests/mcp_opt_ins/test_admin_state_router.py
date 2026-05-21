"""Tests for the admin per-MCP state view (T-AP2-API6, PRD §6.6 + §8 point 6).

Exit criterion (tracker / PRD §807): "returns correct counts for synthetic
3-user fixture; non-admin gets 403."

`test_admin_state_counts_for_three_user_fixture` is that gate test; the rest
cover the 403 (authenticated non-admin) and 401 (anonymous) refusals, the
admin allowlist env override, the DBMCP project total, the disk-usage roll-up,
catalog MCPs nobody opted into still showing a zero row, orphan opt-ins, and a
corrupt settings file being skipped rather than blanking the dashboard.

The router is mounted on a throwaway FastAPI app; `get_user_auth` is patched
per-fixture. On-disk locations (settings dir, catalog dir) are redirected into
`tmp_path` via the env-var overrides the router reads, so no test touches
`/data/openhands`.
"""
from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_opt_ins import router as router_module

_CATALOG_NAMES = ('sentinel', 'obsidian', 'mempalace', 'dbmcp', 'playwright', 'marionette')


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_user_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)
    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.admin_state_router)
    return app


@pytest.fixture
def env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    """Redirect on-disk locations into tmp_path and seed a 6-entry catalog."""
    settings_dir = tmp_path / 'settings'
    catalog_dir = tmp_path / 'catalog'
    settings_dir.mkdir()
    catalog_dir.mkdir()

    monkeypatch.setenv('OH_USER_SETTINGS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', str(catalog_dir))

    for name in _CATALOG_NAMES:
        (catalog_dir / f'{name}.yml').write_text(f'name: {name}\nimage: built-locally\n')

    def seed(
        user_safe_id: str,
        opt_ins: list | None = None,
        mcp_resources: dict | None = None,
    ) -> Path:
        path = settings_dir / f'{user_safe_id}.json'
        agent: dict = {
            'model': 'claude-opus-4-7',
            'mcp_config': {'servers': {}},
            'mcp_opt_ins': opt_ins if opt_ins is not None else [],
        }
        if mcp_resources is not None:
            agent['mcp_resources'] = mcp_resources
        path.write_text(json.dumps({'user_id': user_safe_id, 'agent_settings': agent}))
        return path

    return SimpleNamespace(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        seed=seed,
    )


@pytest.fixture
def admin_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, 'joseph-lewis')
    return TestClient(_make_app())


@pytest.fixture
def non_admin_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, 'brother')
    return TestClient(_make_app())


@pytest.fixture
def anon_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, None)
    return TestClient(_make_app())


# --------------------------------------------------------------------------- #
# The exit-criterion gate test                                                #
# --------------------------------------------------------------------------- #


def test_admin_state_counts_for_three_user_fixture(
    env: SimpleNamespace, admin_client: TestClient
) -> None:
    # joseph-lewis — opted into all 5 Part-1 MCPs, with vault/palace sizes and
    # two DBMCP projects.
    env.seed(
        'joseph-lewis',
        opt_ins=[
            {'name': 'sentinel', 'status': 'active'},
            {'name': 'obsidian', 'status': 'active'},
            {'name': 'mempalace', 'status': 'active'},
            {'name': 'dbmcp', 'status': 'active'},
            {'name': 'playwright', 'status': 'active'},
        ],
        mcp_resources={
            'obsidian': {'vault_path': 'joseph-lewisDefault', 'size_bytes': 52_428_800},
            'mempalace': {
                'palace_path': '/data/mempalace/joseph-lewis/palace.db',
                'size_bytes': 1_610_612_736,
            },
            'dbmcp': {
                'projects': [
                    {'name': 'alerc8', 'port': 5001},
                    {'name': 'mvrassist', 'port': 5002},
                ]
            },
        },
    )
    # brother — opted into Sentinel only (legacy bare-string form), no resources.
    env.seed('brother', opt_ins=['sentinel'])
    # cousin — signed in, opted into nothing (the "default to OFF" user).
    env.seed('cousin', opt_ins=[])

    resp = admin_client.get('/api/admin/mcp_state.json')
    assert resp.status_code == 200, resp.text
    body = resp.json()

    assert body['total_users'] == 3

    mcps = body['mcps']
    # Every catalog MCP has a row, including the one nobody opted into.
    assert set(mcps) == set(_CATALOG_NAMES)

    assert mcps['sentinel']['users_opted_in'] == 2
    assert mcps['sentinel']['user_ids'] == ['brother', 'joseph-lewis']
    assert mcps['obsidian']['users_opted_in'] == 1
    assert mcps['obsidian']['user_ids'] == ['joseph-lewis']
    assert mcps['mempalace']['users_opted_in'] == 1
    assert mcps['playwright']['users_opted_in'] == 1
    assert mcps['marionette']['users_opted_in'] == 0
    assert mcps['marionette']['user_ids'] == []

    # DBMCP row carries the project total (PRD §6.6 "1 user, 2 projects").
    assert mcps['dbmcp']['users_opted_in'] == 1
    assert mcps['dbmcp']['total_projects'] == 2

    # Disk meter is the roll-up of the recorded size_bytes fields.
    assert body['disk_usage_bytes'] == 52_428_800 + 1_610_612_736
    assert body['disk_usage_human'] == '1.55 GB'


# --------------------------------------------------------------------------- #
# Admin gating                                                                #
# --------------------------------------------------------------------------- #


def test_admin_state_non_admin_is_403(
    env: SimpleNamespace, non_admin_client: TestClient
) -> None:
    env.seed('joseph-lewis', opt_ins=['sentinel'])
    env.seed('brother', opt_ins=['sentinel'])

    resp = non_admin_client.get('/api/admin/mcp_state.json')
    assert resp.status_code == 403
    assert 'admin' in resp.text.lower()


def test_admin_state_anonymous_is_401(
    env: SimpleNamespace, anon_client: TestClient
) -> None:
    env.seed('joseph-lewis', opt_ins=['sentinel'])
    resp = anon_client.get('/api/admin/mcp_state.json')
    assert resp.status_code == 401


def test_admin_state_allowlist_env_override(
    env: SimpleNamespace,
    monkeypatch: pytest.MonkeyPatch,
    non_admin_client: TestClient,
) -> None:
    # Widen the allowlist so `brother` is now an admin too.
    monkeypatch.setenv('OH_ADMIN_USER_SAFE_IDS', 'joseph-lewis, brother')
    env.seed('brother', opt_ins=['sentinel'])

    resp = non_admin_client.get('/api/admin/mcp_state.json')
    assert resp.status_code == 200, resp.text
    assert resp.json()['total_users'] == 1


# --------------------------------------------------------------------------- #
# Counting edge cases                                                         #
# --------------------------------------------------------------------------- #


def test_admin_state_empty_settings_dir(
    env: SimpleNamespace, admin_client: TestClient
) -> None:
    # No users at all — every catalog MCP shows a zero row, no disk used.
    resp = admin_client.get('/api/admin/mcp_state.json')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['total_users'] == 0
    assert all(row['users_opted_in'] == 0 for row in body['mcps'].values())
    assert body['mcps']['dbmcp']['total_projects'] == 0
    assert body['disk_usage_bytes'] == 0
    assert body['disk_usage_human'] == '0 B'


def test_admin_state_surfaces_orphan_opt_in(
    env: SimpleNamespace, admin_client: TestClient
) -> None:
    # A user opted into an MCP no longer in the catalog — it must still surface.
    env.seed('joseph-lewis', opt_ins=['sentinel', 'retired-mcp'])
    resp = admin_client.get('/api/admin/mcp_state.json')
    assert resp.status_code == 200, resp.text
    mcps = resp.json()['mcps']
    assert mcps['retired-mcp']['users_opted_in'] == 1
    assert mcps['retired-mcp']['user_ids'] == ['joseph-lewis']


def test_admin_state_skips_corrupt_settings_file(
    env: SimpleNamespace, admin_client: TestClient
) -> None:
    env.seed('joseph-lewis', opt_ins=['sentinel'])
    # A corrupt (non-JSON) settings file must be skipped, not blank the view.
    (env.settings_dir / 'broken.json').write_text('{not valid json')

    resp = admin_client.get('/api/admin/mcp_state.json')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    # Only the one good user is counted.
    assert body['total_users'] == 1
    assert body['mcps']['sentinel']['users_opted_in'] == 1


def test_admin_state_counts_pre_part2_settings_file(
    env: SimpleNamespace, admin_client: TestClient
) -> None:
    # A pre-Part-2 settings file (no mcp_opt_ins key) is a valid user with no
    # opt-ins — it counts toward total_users but adds no MCP rows.
    path = env.settings_dir / 'legacy.json'
    path.write_text(json.dumps({
        'user_id': 'legacy',
        'agent_settings': {'model': 'claude-opus-4-7', 'mcp_config': {'servers': {}}},
    }))

    resp = admin_client.get('/api/admin/mcp_state.json')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['total_users'] == 1
    assert all(row['users_opted_in'] == 0 for row in body['mcps'].values())


def test_admin_state_dbmcp_total_sums_across_users(
    env: SimpleNamespace, admin_client: TestClient
) -> None:
    env.seed(
        'joseph-lewis',
        opt_ins=['dbmcp'],
        mcp_resources={'dbmcp': {'projects': [{'name': 'alerc8'}, {'name': 'mvr'}]}},
    )
    env.seed(
        'brother',
        opt_ins=['dbmcp'],
        mcp_resources={'dbmcp': {'projects': [{'name': 'homeserver'}]}},
    )

    body = admin_client.get('/api/admin/mcp_state.json').json()
    assert body['mcps']['dbmcp']['users_opted_in'] == 2
    assert body['mcps']['dbmcp']['total_projects'] == 3


# --------------------------------------------------------------------------- #
# Disk-usage roll-up + human formatting                                       #
# --------------------------------------------------------------------------- #


def test_admin_state_disk_usage_sums_nested_size_bytes(
    env: SimpleNamespace, admin_client: TestClient
) -> None:
    env.seed(
        'joseph-lewis',
        opt_ins=['obsidian'],
        mcp_resources={'obsidian': {'size_bytes': 1024}},
    )
    env.seed(
        'brother',
        opt_ins=['mempalace'],
        mcp_resources={'mempalace': {'size_bytes': 2048}},
    )
    body = admin_client.get('/api/admin/mcp_state.json').json()
    assert body['disk_usage_bytes'] == 3072
    assert body['disk_usage_human'] == '3.00 KB'


def test_admin_state_disk_usage_ignores_garbage_size_bytes(
    env: SimpleNamespace, admin_client: TestClient
) -> None:
    # A non-int / negative / boolean size_bytes must not corrupt the total.
    env.seed(
        'joseph-lewis',
        opt_ins=['obsidian'],
        mcp_resources={
            'obsidian': {'size_bytes': 'not-a-number'},
            'mempalace': {'size_bytes': -500},
            'sentinel': {'size_bytes': True},
        },
    )
    body = admin_client.get('/api/admin/mcp_state.json').json()
    assert body['disk_usage_bytes'] == 0
