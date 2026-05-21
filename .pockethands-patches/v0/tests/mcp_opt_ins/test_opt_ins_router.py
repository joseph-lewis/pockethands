"""Tests for the per-user MCP opt-in router (T-AP2-API1, PRD §6.3).

Exit criterion (tracker / PRD §789): "unit test toggles, asserts settings
file mutated and reconciler queue contains item."

`test_opt_in_mutates_settings_and_enqueues` is that gate test; the rest cover
idempotency, the rate limit, unknown-MCP / bad-name / missing-file refusals,
anonymous rejection, and the per-user `X-User-Id` header rendering.

The router is mounted on a throwaway FastAPI app; `get_user_auth` is patched
per-fixture. On-disk locations (settings dir, locks dir, catalog dir, queue
file) are redirected into `tmp_path` via the env-var overrides the router
reads, so no test touches `/data/openhands`.
"""
from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_catalog.opt_in_queue import JOB_PROVISION, read_queue
from openhands.server.mcp_opt_ins import router as router_module

_SENTINEL_YML = """\
name: sentinel
image: built-locally
port: 7777
isolation:
  category: A
  request_headers_template:
    X-User-Id: "${user_safe_id}"
"""

_PLAYWRIGHT_YML = """\
name: playwright
image: built-locally
port: 6080
isolation:
  category: C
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
    (catalog_dir / 'playwright.yml').write_text(_PLAYWRIGHT_YML)

    def seed(user_safe_id: str, opt_ins: list | None = None) -> Path:
        path = settings_dir / f'{user_safe_id}.json'
        path.write_text(json.dumps({
            'user_id': user_safe_id,
            'agent_settings': {
                'model': 'claude-opus-4-7',
                'mcp_config': {'servers': {}},
                'mcp_opt_ins': opt_ins if opt_ins is not None else [],
            },
        }))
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


def test_opt_in_mutates_settings_and_enqueues(
    env: SimpleNamespace, client: TestClient
) -> None:
    settings_path = env.seed('joseph-lewis')

    resp = client.post('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['name'] == 'sentinel'
    assert body['status'] == 'provisioning'
    assert body['already_opted_in'] is False
    assert body['job_id']
    assert body['opt_ins'] == ['sentinel']

    # Settings file mutated: opt-in entry, server entry, history entry.
    settings = json.loads(settings_path.read_text())
    agent = settings['agent_settings']
    assert agent['mcp_opt_ins'] == [{'name': 'sentinel', 'status': 'provisioning'}]

    server = agent['mcp_config']['servers']['sentinel']
    assert server['url'] == 'http://oh-mcp-sentinel:7777'
    assert server['headers'] == {'X-User-Id': 'joseph-lewis'}

    history = agent['mcp_opt_in_history']
    assert len(history) == 1
    assert history[0]['name'] == 'sentinel'
    assert history[0]['opted_out_at'] is None
    assert history[0]['opted_in_at']

    # Settings file is not world-readable — it holds llm_api_key.
    assert oct(settings_path.stat().st_mode & 0o777) == '0o600'

    # Reconciler queue contains the provision job.
    jobs = read_queue(env.queue_path)
    assert len(jobs) == 1
    assert jobs[0]['job'] == JOB_PROVISION
    assert jobs[0]['user_safe_id'] == 'joseph-lewis'
    assert jobs[0]['mcp_name'] == 'sentinel'
    assert jobs[0]['id'] == body['job_id']


# --------------------------------------------------------------------------- #
# Idempotency                                                                 #
# --------------------------------------------------------------------------- #


def test_opt_in_is_idempotent(env: SimpleNamespace, client: TestClient) -> None:
    settings_path = env.seed('joseph-lewis')

    first = client.post('/api/users/me/mcp_opt_ins/sentinel')
    assert first.status_code == 200

    second = client.post('/api/users/me/mcp_opt_ins/sentinel')
    assert second.status_code == 200
    body = second.json()
    assert body['already_opted_in'] is True
    assert body['status'] == 'provisioning'
    assert body['job_id'] is None

    # No duplicate opt-in / history rows, single reconciler job.
    settings = json.loads(settings_path.read_text())
    agent = settings['agent_settings']
    assert len(agent['mcp_opt_ins']) == 1
    assert len(agent['mcp_opt_in_history']) == 1
    assert len(read_queue(env.queue_path)) == 1


# --------------------------------------------------------------------------- #
# Refusals                                                                    #
# --------------------------------------------------------------------------- #


def test_opt_in_unknown_mcp_is_404(env: SimpleNamespace, client: TestClient) -> None:
    env.seed('joseph-lewis')
    resp = client.post('/api/users/me/mcp_opt_ins/nonexistent')
    assert resp.status_code == 404
    assert read_queue(env.queue_path) == []


def test_opt_in_bad_name_is_400(env: SimpleNamespace, client: TestClient) -> None:
    env.seed('joseph-lewis')
    resp = client.post('/api/users/me/mcp_opt_ins/BadName')
    assert resp.status_code == 400


def test_opt_in_missing_settings_file_is_404(
    env: SimpleNamespace, client: TestClient
) -> None:
    # No settings file seeded for joseph-lewis.
    resp = client.post('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 404
    assert read_queue(env.queue_path) == []


def test_opt_in_anonymous_is_401(
    env: SimpleNamespace, anon_client: TestClient
) -> None:
    resp = anon_client.post('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 401


def test_opt_in_rate_limit_is_429(env: SimpleNamespace, client: TestClient) -> None:
    # Seed 10 distinct opt-ins — the caller is at the concurrent-opt-in ceiling.
    settings_path = env.seed('joseph-lewis', opt_ins=[f'm{i}' for i in range(10)])

    resp = client.post('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 429

    # Settings untouched, no job enqueued.
    settings = json.loads(settings_path.read_text())
    assert len(settings['agent_settings']['mcp_opt_ins']) == 10
    assert 'sentinel' not in settings['agent_settings']['mcp_config']['servers']
    assert read_queue(env.queue_path) == []


# --------------------------------------------------------------------------- #
# Server-entry rendering + string-form upgrade                                #
# --------------------------------------------------------------------------- #


def test_opt_in_default_header_when_catalog_has_no_template(
    env: SimpleNamespace, client: TestClient
) -> None:
    settings_path = env.seed('joseph-lewis')

    resp = client.post('/api/users/me/mcp_opt_ins/playwright')
    assert resp.status_code == 200, resp.text

    server = json.loads(settings_path.read_text())[
        'agent_settings']['mcp_config']['servers']['playwright']
    assert server['url'] == 'http://oh-mcp-playwright:6080'
    # No request_headers_template → default per-user X-User-Id header.
    assert server['headers'] == {'X-User-Id': 'joseph-lewis'}


def test_opt_in_upgrades_legacy_string_opt_ins(
    env: SimpleNamespace, client: TestClient
) -> None:
    # Pre-T-AP2-RC2 settings store opt-ins as bare strings.
    settings_path = env.seed('joseph-lewis', opt_ins=['playwright'])

    resp = client.post('/api/users/me/mcp_opt_ins/sentinel')
    assert resp.status_code == 200, resp.text

    opt_ins = json.loads(settings_path.read_text())['agent_settings']['mcp_opt_ins']
    # Both the legacy entry and the new one are in canonical object form.
    assert {'name': 'playwright', 'status': 'active'} in opt_ins
    assert {'name': 'sentinel', 'status': 'provisioning'} in opt_ins
