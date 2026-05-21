"""Tests for the per-user MCP opt-OUT router (T-AP2-API2, PRD §6.5).

Exit criterion (tracker / PRD §794): "unit test toggles off, asserts archive
scheduled with correct strategy from catalog."

`test_opt_out_mutates_settings_and_schedules_archive` is that gate test; the
rest cover idempotency, per-catalog cleanup strategies, the
history-entry close, legacy string-form upgrade, and the unknown-MCP /
bad-name / missing-file / anonymous refusals.

The router is mounted on a throwaway FastAPI app; `get_user_auth` is patched
per-fixture. On-disk locations (settings dir, locks dir, catalog dir, queue
file) are redirected into `tmp_path` via the env-var overrides the router
reads, so no test touches `/data/openhands`. Fixtures are local to this file
(mirroring `test_opt_ins_router.py`) so the two test modules stay independent.
"""
from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_catalog.opt_in_queue import JOB_ARCHIVE, read_queue
from openhands.server.mcp_opt_ins import router as router_module

# sentinel — category A, soft-delete cleanup (matches the real catalog YAML).
_SENTINEL_YML = """\
name: sentinel
image: built-locally
port: 7777
isolation:
  category: A
  request_headers_template:
    X-User-Id: "${user_safe_id}"
  cleanup_on_optout:
    strategy: sentinel_soft_delete
    archive_days: 7
"""

# obsidian — category A, archive-then-delete cleanup.
_OBSIDIAN_YML = """\
name: obsidian
image: built-locally
port: 3030
isolation:
  category: A
  cleanup_on_optout:
    strategy: archive_then_delete
    archive_days: 7
"""

# dbmcp — category B, immediate hard delete (credentials must not linger).
_DBMCP_YML = """\
name: dbmcp
image: built-locally
port: 5050
isolation:
  category: B
  cleanup_on_optout:
    strategy: hard_delete_immediate
"""

# shadcn — category D stateless, declares no cleanup_on_optout block.
_SHADCN_YML = """\
name: shadcn
image: built-locally
port: 4040
isolation:
  category: D
"""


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
    app.include_router(router_module.opt_ins_router)
    return app


@pytest.fixture
def env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    """Redirect every on-disk location into tmp_path and seed a tiny catalog."""
    settings_dir = tmp_path / 'settings'
    locks_dir = tmp_path / 'locks'
    catalog_dir = tmp_path / 'catalog'
    queue_path = tmp_path / 'reconciler-queue.json'
    settings_dir.mkdir()
    catalog_dir.mkdir()

    monkeypatch.setenv('OH_USER_SETTINGS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_USER_LOCKS_DIR', str(locks_dir))
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', str(catalog_dir))
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(queue_path))

    (catalog_dir / 'sentinel.yml').write_text(_SENTINEL_YML)
    (catalog_dir / 'obsidian.yml').write_text(_OBSIDIAN_YML)
    (catalog_dir / 'dbmcp.yml').write_text(_DBMCP_YML)
    (catalog_dir / 'shadcn.yml').write_text(_SHADCN_YML)

    def seed(
        user_safe_id: str,
        opt_ins: list | None = None,
        servers: dict | None = None,
        history: list | None = None,
    ) -> Path:
        path = settings_dir / f'{user_safe_id}.json'
        agent: dict = {
            'model': 'claude-opus-4-7',
            'mcp_config': {'servers': servers if servers is not None else {}},
            'mcp_opt_ins': opt_ins if opt_ins is not None else [],
        }
        if history is not None:
            agent['mcp_opt_in_history'] = history
        path.write_text(json.dumps({'user_id': user_safe_id, 'agent_settings': agent}))
        return path

    return SimpleNamespace(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        queue_path=queue_path,
        seed=seed,
    )


@pytest.fixture
def client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, 'joseph-lewis')
    return TestClient(_make_app())


@pytest.fixture
def anon_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, None)
    return TestClient(_make_app())


# --------------------------------------------------------------------------- #
# The exit-criterion gate test                                                #
# --------------------------------------------------------------------------- #


def test_opt_out_mutates_settings_and_schedules_archive(
    env: SimpleNamespace, client: TestClient
) -> None:
    settings_path = env.seed(
        'joseph-lewis',
        opt_ins=[{'name': 'sentinel', 'status': 'active'}],
        servers={'sentinel': {'url': 'http://oh-mcp-sentinel:7777', 'headers': {}}},
        history=[{
            'name': 'sentinel',
            'opted_in_at': '2026-05-01T00:00:00Z',
            'opted_out_at': None,
        }],
    )

    resp = client.delete('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['name'] == 'sentinel'
    assert body['status'] == 'off'
    assert body['already_opted_out'] is False
    assert body['job_id']
    assert body['opt_ins'] == []
    # Archive scheduled with the strategy declared in the catalog YAML.
    assert body['cleanup_strategy'] == 'sentinel_soft_delete'

    # Settings file mutated: opt-in entry + server entry dropped, history closed.
    settings = json.loads(settings_path.read_text())
    agent = settings['agent_settings']
    assert agent['mcp_opt_ins'] == []
    assert 'sentinel' not in agent['mcp_config']['servers']

    history = agent['mcp_opt_in_history']
    assert len(history) == 1
    assert history[0]['name'] == 'sentinel'
    assert history[0]['opted_in_at'] == '2026-05-01T00:00:00Z'
    assert history[0]['opted_out_at']  # stamped on opt-out

    # Settings file is not world-readable — it holds llm_api_key.
    assert oct(settings_path.stat().st_mode & 0o777) == '0o600'

    # Reconciler queue contains the archive job.
    jobs = read_queue(env.queue_path)
    assert len(jobs) == 1
    assert jobs[0]['job'] == JOB_ARCHIVE
    assert jobs[0]['user_safe_id'] == 'joseph-lewis'
    assert jobs[0]['mcp_name'] == 'sentinel'
    assert jobs[0]['id'] == body['job_id']


# --------------------------------------------------------------------------- #
# Per-catalog cleanup strategy                                                #
# --------------------------------------------------------------------------- #


@pytest.mark.parametrize(
    ('mcp', 'expected_strategy'),
    [
        ('sentinel', 'sentinel_soft_delete'),
        ('obsidian', 'archive_then_delete'),
        ('dbmcp', 'hard_delete_immediate'),
    ],
)
def test_opt_out_reports_strategy_from_catalog(
    env: SimpleNamespace, client: TestClient, mcp: str, expected_strategy: str
) -> None:
    env.seed('joseph-lewis', opt_ins=[mcp])

    resp = client.delete(f'/api/users/me/mcp_opt_ins/{mcp}')
    assert resp.status_code == 200, resp.text
    assert resp.json()['cleanup_strategy'] == expected_strategy

    # The archive job is enqueued regardless of which strategy applies.
    jobs = read_queue(env.queue_path)
    assert len(jobs) == 1
    assert jobs[0]['job'] == JOB_ARCHIVE
    assert jobs[0]['mcp_name'] == mcp


def test_opt_out_category_d_has_null_strategy(
    env: SimpleNamespace, client: TestClient
) -> None:
    # shadcn (category D) declares no cleanup_on_optout block.
    env.seed('joseph-lewis', opt_ins=['shadcn'])

    resp = client.delete('/api/users/me/mcp_opt_ins/shadcn')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['cleanup_strategy'] is None
    # An archive job is still enqueued — the reconciler no-ops a category-D
    # entry, but the queue contract stays uniform across categories.
    assert body['job_id']
    jobs = read_queue(env.queue_path)
    assert len(jobs) == 1 and jobs[0]['job'] == JOB_ARCHIVE


# --------------------------------------------------------------------------- #
# Idempotency                                                                 #
# --------------------------------------------------------------------------- #


def test_opt_out_is_idempotent(env: SimpleNamespace, client: TestClient) -> None:
    # Caller is opted into obsidian, NOT sentinel.
    settings_path = env.seed('joseph-lewis', opt_ins=['obsidian'])

    resp = client.delete('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['already_opted_out'] is True
    assert body['status'] == 'off'
    assert body['job_id'] is None
    assert body['cleanup_strategy'] == 'sentinel_soft_delete'
    assert body['opt_ins'] == ['obsidian']

    # No mutation, no archive job.
    settings = json.loads(settings_path.read_text())
    assert settings['agent_settings']['mcp_opt_ins'] == ['obsidian']
    assert read_queue(env.queue_path) == []


def test_opt_out_twice_second_call_is_noop(
    env: SimpleNamespace, client: TestClient
) -> None:
    settings_path = env.seed('joseph-lewis', opt_ins=['sentinel'])

    first = client.delete('/api/users/me/mcp_opt_ins/sentinel')
    assert first.status_code == 200
    assert first.json()['already_opted_out'] is False

    second = client.delete('/api/users/me/mcp_opt_ins/sentinel')
    assert second.status_code == 200
    assert second.json()['already_opted_out'] is True
    assert second.json()['job_id'] is None

    # Single archive job survives the double-tap (enqueue_job dedups the triple).
    settings = json.loads(settings_path.read_text())
    assert settings['agent_settings']['mcp_opt_ins'] == []
    assert len(read_queue(env.queue_path)) == 1


# --------------------------------------------------------------------------- #
# History-entry close + legacy string upgrade                                 #
# --------------------------------------------------------------------------- #


def test_opt_out_appends_history_when_none_open(
    env: SimpleNamespace, client: TestClient
) -> None:
    # Legacy opt-in with no history row at all.
    settings_path = env.seed('joseph-lewis', opt_ins=['sentinel'])

    resp = client.delete('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 200, resp.text

    history = json.loads(settings_path.read_text())[
        'agent_settings']['mcp_opt_in_history']
    # A synthetic already-closed entry is appended so API5's restore window
    # has an opted_out_at to anchor on.
    assert len(history) == 1
    assert history[0]['name'] == 'sentinel'
    assert history[0]['opted_out_at']


def test_opt_out_upgrades_legacy_string_opt_ins(
    env: SimpleNamespace, client: TestClient
) -> None:
    # Pre-T-AP2-RC2 settings store opt-ins as bare strings; opting out of one
    # must leave the survivors in canonical object form.
    settings_path = env.seed('joseph-lewis', opt_ins=['sentinel', 'obsidian'])

    resp = client.delete('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 200, resp.text
    assert resp.json()['opt_ins'] == ['obsidian']

    opt_ins = json.loads(settings_path.read_text())['agent_settings']['mcp_opt_ins']
    assert opt_ins == [{'name': 'obsidian', 'status': 'active'}]


# --------------------------------------------------------------------------- #
# Refusals                                                                    #
# --------------------------------------------------------------------------- #


def test_opt_out_unknown_mcp_is_404(
    env: SimpleNamespace, client: TestClient
) -> None:
    env.seed('joseph-lewis', opt_ins=['sentinel'])
    resp = client.delete('/api/users/me/mcp_opt_ins/nonexistent')
    assert resp.status_code == 404
    assert read_queue(env.queue_path) == []


def test_opt_out_bad_name_is_400(env: SimpleNamespace, client: TestClient) -> None:
    env.seed('joseph-lewis', opt_ins=['sentinel'])
    resp = client.delete('/api/users/me/mcp_opt_ins/BadName')
    assert resp.status_code == 400


def test_opt_out_missing_settings_file_is_404(
    env: SimpleNamespace, client: TestClient
) -> None:
    # No settings file seeded for joseph-lewis.
    resp = client.delete('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 404
    assert read_queue(env.queue_path) == []


def test_opt_out_anonymous_is_401(
    env: SimpleNamespace, anon_client: TestClient
) -> None:
    resp = anon_client.delete('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 401
