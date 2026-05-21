"""Tests for the per-user MCP restore router (T-AP2-API5, PRD §6.5).

Exit criterion (tracker / PRD §803-804): "unit test that archives then restores
returns identical state."

`test_archive_then_restore_reinstates_identical_state` is that gate test: it
captures the pre-opt-out settings, opts out via the real `DELETE` handler
(T-AP2-API2), restores via the new `POST .../restore` handler, and asserts the
opted-in set, the agent-facing server entry, and the `mcp_opt_in_history` row
are all back to their pre-archive shape. The rest cover the idempotent
already-opted-in no-op, the 7-day window boundary + expiry, the no-opt-out-on-
record 409, and the unknown-MCP / bad-name / missing-file / anonymous refusals.

The router is mounted on a throwaway FastAPI app; `get_user_auth` is patched
per-fixture. On-disk locations (settings dir, locks dir, catalog dir, queue
file) are redirected into `tmp_path` via the env-var overrides the router
reads, so no test touches `/data/openhands`. Fixtures are local to this file
(mirroring `test_opt_out_router.py`) so the test modules stay independent.
"""
from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.app_server.agent_settings_part2 import opt_ins_as_strings
from openhands.server.mcp_catalog.opt_in_queue import (
    JOB_PROVISION,
    read_queue,
)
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


def _utc(delta: timedelta) -> str:
    """An ISO-8601 UTC timestamp `delta` away from now (`...Z` suffix form)."""
    return (datetime.now(timezone.utc) + delta).strftime('%Y-%m-%dT%H:%M:%SZ')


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


def test_archive_then_restore_reinstates_identical_state(
    env: SimpleNamespace, client: TestClient
) -> None:
    """Opt out (archive) then restore → settings back to their pre-archive shape."""
    # Pre-archive state. The seeded server entry is exactly what `_server_entry`
    # rebuilds on restore (sentinel's catalog `request_headers_template`), so an
    # identical-state assertion is meaningful.
    server_entry = {
        'url': 'http://oh-mcp-sentinel:7777',
        'headers': {'X-User-Id': 'joseph-lewis'},
    }
    settings_path = env.seed(
        'joseph-lewis',
        opt_ins=[{'name': 'sentinel', 'status': 'active'}],
        servers={'sentinel': server_entry},
        history=[{
            'name': 'sentinel',
            'opted_in_at': '2026-05-01T00:00:00Z',
            'opted_out_at': None,
        }],
    )

    # Archive: real opt-out handler (T-AP2-API2).
    assert client.delete('/api/users/me/mcp_opt_ins/sentinel').status_code == 200

    # Restore (T-AP2-API5).
    resp = client.post('/api/users/me/mcp_opt_ins/sentinel/restore')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['name'] == 'sentinel'
    assert body['restored'] is True
    assert body['already_restored'] is False
    assert body['status'] == 'provisioning'
    assert body['opt_ins'] == ['sentinel']
    assert body['job_id']

    agent = json.loads(settings_path.read_text())['agent_settings']
    # Opted-in set restored (status is `provisioning` until the reconciler
    # un-archives the resource and flips it to `active`).
    assert opt_ins_as_strings(agent['mcp_opt_ins']) == ['sentinel']
    # Agent-facing server entry restored identically to pre-archive.
    assert agent['mcp_config']['servers'] == {'sentinel': server_entry}
    # History entry RE-OPENED (no new row appended) — identical to pre-archive.
    history = agent['mcp_opt_in_history']
    assert len(history) == 1
    assert history[0] == {
        'name': 'sentinel',
        'opted_in_at': '2026-05-01T00:00:00Z',
        'opted_out_at': None,
    }

    # Settings file is still not world-readable — it holds llm_api_key.
    assert oct(settings_path.stat().st_mode & 0o777) == '0o600'

    # A provision job is enqueued so the reconciler un-archives the resource.
    jobs = read_queue(env.queue_path)
    provision = [j for j in jobs if j['job'] == JOB_PROVISION]
    assert len(provision) == 1
    assert provision[0]['user_safe_id'] == 'joseph-lewis'
    assert provision[0]['mcp_name'] == 'sentinel'
    assert provision[0]['id'] == body['job_id']


# --------------------------------------------------------------------------- #
# Idempotency                                                                 #
# --------------------------------------------------------------------------- #


def test_restore_already_opted_in_is_noop(
    env: SimpleNamespace, client: TestClient
) -> None:
    # Caller is currently opted into sentinel; an earlier on/off cycle left a
    # closed history row, but there is nothing to restore.
    settings_path = env.seed(
        'joseph-lewis',
        opt_ins=[{'name': 'sentinel', 'status': 'active'}],
        history=[{
            'name': 'sentinel',
            'opted_in_at': _utc(timedelta(days=-2)),
            'opted_out_at': _utc(timedelta(days=-1)),
        }],
    )

    resp = client.post('/api/users/me/mcp_opt_ins/sentinel/restore')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['already_restored'] is True
    assert body['restored'] is False
    assert body['status'] == 'active'
    assert body['job_id'] is None
    assert body['opt_ins'] == ['sentinel']

    # No mutation, no provision job.
    agent = json.loads(settings_path.read_text())['agent_settings']
    assert opt_ins_as_strings(agent['mcp_opt_ins']) == ['sentinel']
    assert read_queue(env.queue_path) == []


# --------------------------------------------------------------------------- #
# 7-day restore window                                                        #
# --------------------------------------------------------------------------- #


def test_restore_within_window_succeeds(
    env: SimpleNamespace, client: TestClient
) -> None:
    # Opted out 6 days ago — inside the 7-day window.
    settings_path = env.seed(
        'joseph-lewis',
        opt_ins=[],
        history=[{
            'name': 'obsidian',
            'opted_in_at': _utc(timedelta(days=-30)),
            'opted_out_at': _utc(timedelta(days=-6)),
        }],
    )

    resp = client.post('/api/users/me/mcp_opt_ins/obsidian/restore')
    assert resp.status_code == 200, resp.text
    assert resp.json()['restored'] is True

    agent = json.loads(settings_path.read_text())['agent_settings']
    assert opt_ins_as_strings(agent['mcp_opt_ins']) == ['obsidian']
    # The closed history row is re-opened.
    assert agent['mcp_opt_in_history'][0]['opted_out_at'] is None
    jobs = read_queue(env.queue_path)
    assert len(jobs) == 1 and jobs[0]['job'] == JOB_PROVISION


def test_restore_after_window_expired_is_410(
    env: SimpleNamespace, client: TestClient
) -> None:
    # Opted out 8 days ago — past the 7-day window; the archive is long gone.
    settings_path = env.seed(
        'joseph-lewis',
        opt_ins=[],
        history=[{
            'name': 'obsidian',
            'opted_in_at': _utc(timedelta(days=-30)),
            'opted_out_at': _utc(timedelta(days=-8)),
        }],
    )

    resp = client.post('/api/users/me/mcp_opt_ins/obsidian/restore')
    assert resp.status_code == 410, resp.text

    # No mutation, no job — the expired restore is fully rejected.
    agent = json.loads(settings_path.read_text())['agent_settings']
    assert opt_ins_as_strings(agent['mcp_opt_ins']) == []
    assert read_queue(env.queue_path) == []


# --------------------------------------------------------------------------- #
# Nothing to restore                                                          #
# --------------------------------------------------------------------------- #


def test_restore_with_no_optout_on_record_is_409(
    env: SimpleNamespace, client: TestClient
) -> None:
    # The MCP was never opted out (history has only an open row).
    settings_path = env.seed(
        'joseph-lewis',
        opt_ins=[],
        history=[{
            'name': 'obsidian',
            'opted_in_at': _utc(timedelta(days=-1)),
            'opted_out_at': None,
        }],
    )

    resp = client.post('/api/users/me/mcp_opt_ins/obsidian/restore')
    assert resp.status_code == 409, resp.text
    assert read_queue(env.queue_path) == []
    agent = json.loads(settings_path.read_text())['agent_settings']
    assert opt_ins_as_strings(agent['mcp_opt_ins']) == []


def test_restore_with_empty_history_is_409(
    env: SimpleNamespace, client: TestClient
) -> None:
    env.seed('joseph-lewis', opt_ins=[], history=[])
    resp = client.post('/api/users/me/mcp_opt_ins/sentinel/restore')
    assert resp.status_code == 409, resp.text
    assert read_queue(env.queue_path) == []


def test_restore_with_corrupt_opted_out_at_is_409(
    env: SimpleNamespace, client: TestClient
) -> None:
    # A closed-looking row whose `opted_out_at` cannot be parsed gives no
    # window anchor — refuse rather than treat it as in-window.
    env.seed(
        'joseph-lewis',
        opt_ins=[],
        history=[{
            'name': 'obsidian',
            'opted_in_at': _utc(timedelta(days=-2)),
            'opted_out_at': 'not-a-timestamp',
        }],
    )
    resp = client.post('/api/users/me/mcp_opt_ins/obsidian/restore')
    assert resp.status_code == 409, resp.text
    assert read_queue(env.queue_path) == []


# --------------------------------------------------------------------------- #
# Refusals                                                                    #
# --------------------------------------------------------------------------- #


def test_restore_unknown_mcp_is_404(
    env: SimpleNamespace, client: TestClient
) -> None:
    env.seed('joseph-lewis', opt_ins=[])
    resp = client.post('/api/users/me/mcp_opt_ins/nonexistent/restore')
    assert resp.status_code == 404
    assert read_queue(env.queue_path) == []


def test_restore_bad_name_is_400(env: SimpleNamespace, client: TestClient) -> None:
    env.seed('joseph-lewis', opt_ins=[])
    resp = client.post('/api/users/me/mcp_opt_ins/BadName/restore')
    assert resp.status_code == 400


def test_restore_missing_settings_file_is_404(
    env: SimpleNamespace, client: TestClient
) -> None:
    # No settings file seeded for joseph-lewis.
    resp = client.post('/api/users/me/mcp_opt_ins/sentinel/restore')
    assert resp.status_code == 404
    assert read_queue(env.queue_path) == []


def test_restore_anonymous_is_401(
    env: SimpleNamespace, anon_client: TestClient
) -> None:
    resp = anon_client.post('/api/users/me/mcp_opt_ins/sentinel/restore')
    assert resp.status_code == 401
