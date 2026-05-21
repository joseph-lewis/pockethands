"""Tests for the DBMCP remove-project endpoint (T-AP2-API4, PRD §6.5 / §4.4).

Exit criterion (tracker): "unit test removes project, asserts container
stopped and secrets file deleted."

`test_remove_dbmcp_project_happy_path` is that gate test — it removes a project
and asserts the container was stopped (`docker rm -f`) and the per-project
`.env` credential file was deleted. The rest cover idempotency (removing an
absent project), keeping sibling projects, the path-traversal-bait project
name, anonymous rejection, the missing-settings 404, the recompute fallback
for a missing `container` field, and that a failed container stop still
removes the project (settings is the source of truth).

The router is mounted on a throwaway FastAPI app; `get_user_auth` is patched
per-fixture and `_stop_dbmcp_container` is monkeypatched so no test shells out
to docker. On-disk locations are redirected into `tmp_path` via env-var
overrides.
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


def _project(name: str, *, container: str | None = None) -> dict:
    """A full `mcp_resources.dbmcp.projects` entry, as T-AP2-API3 writes them."""
    entry: dict = {
        'name': name,
        'friendly_name': name,
        'host': 'sql.example.com',
        'database': f'{name}DB',
        'auth_type': 'sql',
        'port': 5001,
        'added_at': '2026-05-22T00:00:00Z',
    }
    if container is not None:
        entry['container'] = container
    return entry


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_user_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)
    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


def _patch_stop(
    monkeypatch: pytest.MonkeyPatch,
    *,
    ok: bool = True,
    detail: str = 'ok',
    capture: list[str] | None = None,
) -> None:
    """Replace the `docker rm -f` container stop with a deterministic fake."""
    def _fake_stop(container: str) -> router_module._ContainerStopResult:
        if capture is not None:
            capture.append(container)
        return router_module._ContainerStopResult(ok, detail)
    monkeypatch.setattr(router_module, '_stop_dbmcp_container', _fake_stop)


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.opt_ins_router)
    return app


def _url(project: str) -> str:
    return f'/api/users/me/mcp_opt_ins/dbmcp/projects/{project}'


@pytest.fixture
def env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    """Redirect every on-disk location into tmp_path."""
    settings_dir = tmp_path / 'settings'
    locks_dir = tmp_path / 'locks'
    secrets_dir = tmp_path / 'secrets'
    queue_path = tmp_path / 'reconciler-queue.json'
    settings_dir.mkdir()

    monkeypatch.setenv('OH_USER_SETTINGS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_USER_LOCKS_DIR', str(locks_dir))
    monkeypatch.setenv('OH_USER_SECRETS_DIR', str(secrets_dir))
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(queue_path))

    def seed(user_safe_id: str, *, projects: list | None = None) -> Path:
        """Write a per-user settings file with the given dbmcp projects."""
        agent: dict = {
            'model': 'claude-opus-4-7',
            'mcp_config': {'servers': {}},
            'mcp_opt_ins': ['dbmcp'],
        }
        if projects is not None:
            agent['mcp_resources'] = {'dbmcp': {'projects': projects}}
        path = settings_dir / f'{user_safe_id}.json'
        path.write_text(json.dumps({'user_id': user_safe_id, 'agent_settings': agent}))
        return path

    def seed_secret(user_safe_id: str, project_safe_id: str) -> Path:
        """Drop a per-project `.env` credential file on disk (mode 0600)."""
        env_path = secrets_dir / user_safe_id / 'dbmcp' / f'{project_safe_id}.env'
        env_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        env_path.write_text('DBMCP_TARGETS=DRIVER={ODBC Driver 18 for SQL Server}\n')
        env_path.chmod(0o600)
        return env_path

    return SimpleNamespace(
        settings_dir=settings_dir,
        secrets_dir=secrets_dir,
        queue_path=queue_path,
        seed=seed,
        seed_secret=seed_secret,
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
# Exit-criterion gate test — happy path                                       #
# --------------------------------------------------------------------------- #


def test_remove_dbmcp_project_happy_path(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    container = 'oh-mcp-dbmcp-joseph-lewis_alerc8'
    settings_path = env.seed(
        'joseph-lewis', projects=[_project('alerc8', container=container)]
    )
    secrets_path = env.seed_secret('joseph-lewis', 'alerc8')
    assert secrets_path.is_file()  # precondition

    stopped: list[str] = []
    _patch_stop(monkeypatch, ok=True, capture=stopped)

    resp = client.delete(_url('alerc8'))
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['name'] == 'alerc8'
    assert body['removed'] is True
    assert body['already_removed'] is False
    assert body['container'] == container
    assert body['container_stopped'] is True
    assert body['secrets_deleted'] is True
    assert body['projects'] == []
    assert body['job_id']

    # The container was stopped + removed via `docker rm -f`.
    assert stopped == [container]

    # The per-project credential file was deleted — creds must not linger.
    assert not secrets_path.exists()

    # The project is gone from settings (the reconciler's source of truth).
    settings = json.loads(settings_path.read_text())
    projects = settings['agent_settings']['mcp_resources']['dbmcp']['projects']
    assert projects == []

    # A dbmcp convergence job was enqueued for the reconciler.
    jobs = read_queue(env.queue_path)
    assert len(jobs) == 1
    assert jobs[0]['job'] == JOB_PROVISION
    assert jobs[0]['user_safe_id'] == 'joseph-lewis'
    assert jobs[0]['mcp_name'] == 'dbmcp'
    assert jobs[0]['id'] == body['job_id']


# --------------------------------------------------------------------------- #
# Idempotency + sibling projects                                              #
# --------------------------------------------------------------------------- #


def test_remove_unknown_project_is_idempotent_no_op(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings_path = env.seed('joseph-lewis', projects=[_project('alerc8')])
    stopped: list[str] = []
    _patch_stop(monkeypatch, ok=True, capture=stopped)

    resp = client.delete(_url('does-not-exist'))
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['removed'] is False
    assert body['already_removed'] is True
    assert body['container'] is None
    assert body['container_stopped'] is False
    assert body['secrets_deleted'] is False
    assert body['projects'] == ['alerc8']
    assert body['job_id'] is None

    # No docker call, no settings mutation, no reconciler job.
    assert stopped == []
    settings = json.loads(settings_path.read_text())
    projects = settings['agent_settings']['mcp_resources']['dbmcp']['projects']
    assert [p['name'] for p in projects] == ['alerc8']
    assert read_queue(env.queue_path) == []


def test_remove_no_projects_block_is_idempotent(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Settings file with dbmcp opted in but no mcp_resources block at all.
    env.seed('joseph-lewis')
    _patch_stop(monkeypatch, ok=True)

    resp = client.delete(_url('alerc8'))
    assert resp.status_code == 200, resp.text
    assert resp.json()['already_removed'] is True
    assert read_queue(env.queue_path) == []


def test_remove_one_of_many_keeps_siblings(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings_path = env.seed(
        'joseph-lewis',
        projects=[
            _project('alerc8', container='oh-mcp-dbmcp-joseph-lewis_alerc8'),
            _project('mvrassist', container='oh-mcp-dbmcp-joseph-lewis_mvrassist'),
        ],
    )
    env.seed_secret('joseph-lewis', 'alerc8')
    sibling_secret = env.seed_secret('joseph-lewis', 'mvrassist')
    _patch_stop(monkeypatch, ok=True)

    resp = client.delete(_url('alerc8'))
    assert resp.status_code == 200, resp.text
    assert resp.json()['projects'] == ['mvrassist']

    # Only the targeted project + its secrets are gone; the sibling survives.
    projects = json.loads(settings_path.read_text())[
        'agent_settings']['mcp_resources']['dbmcp']['projects']
    assert [p['name'] for p in projects] == ['mvrassist']
    assert sibling_secret.is_file()


# --------------------------------------------------------------------------- #
# Container-field fallback + failure tolerance                                #
# --------------------------------------------------------------------------- #


def test_remove_recomputes_container_when_field_missing(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # A project entry without a `container` field — the handler recomputes it
    # deterministically via `_dbmcp_container_name`.
    env.seed('joseph-lewis', projects=[_project('alerc8')])
    stopped: list[str] = []
    _patch_stop(monkeypatch, ok=True, capture=stopped)

    resp = client.delete(_url('alerc8'))
    assert resp.status_code == 200, resp.text
    assert resp.json()['container'] == 'oh-mcp-dbmcp-joseph-lewis_alerc8'
    assert stopped == ['oh-mcp-dbmcp-joseph-lewis_alerc8']


def test_remove_tolerates_container_stop_failure(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # `docker rm -f` fails — the project is STILL removed from settings (the
    # source of truth); the reconciler reclaims the stale container later.
    settings_path = env.seed('joseph-lewis', projects=[_project('alerc8')])
    secrets_path = env.seed_secret('joseph-lewis', 'alerc8')
    _patch_stop(monkeypatch, ok=False, detail='docker rm -f exited rc=1')

    resp = client.delete(_url('alerc8'))
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['removed'] is True
    assert body['container_stopped'] is False
    # Credentials are still deleted even when the container stop failed.
    assert body['secrets_deleted'] is True
    assert not secrets_path.exists()

    projects = json.loads(settings_path.read_text())[
        'agent_settings']['mcp_resources']['dbmcp']['projects']
    assert projects == []
    # A reconciler job is enqueued so the stale container gets swept.
    assert len(read_queue(env.queue_path)) == 1


def test_remove_without_secrets_file_reports_not_deleted(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # No `.env` on disk (e.g. the reconciler already removed it) — removal
    # still succeeds; `secrets_deleted` is False because there was nothing.
    env.seed('joseph-lewis', projects=[_project('alerc8')])
    _patch_stop(monkeypatch, ok=True)

    resp = client.delete(_url('alerc8'))
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['removed'] is True
    assert body['secrets_deleted'] is False


# --------------------------------------------------------------------------- #
# Auth + validation rejects                                                   #
# --------------------------------------------------------------------------- #


def test_remove_anonymous_is_401(
    env: SimpleNamespace, anon_client: TestClient
) -> None:
    env.seed('joseph-lewis', projects=[_project('alerc8')])
    resp = anon_client.delete(_url('alerc8'))
    assert resp.status_code == 401


def test_remove_missing_settings_file_is_404(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # No settings file seeded for joseph-lewis.
    _patch_stop(monkeypatch, ok=True)
    resp = client.delete(_url('alerc8'))
    assert resp.status_code == 404
    assert read_queue(env.queue_path) == []


@pytest.mark.parametrize('bad_name', ['..foo', 'foo.bar', '-evil', 'a_b', 'has space'])
def test_remove_traversal_bait_project_name_is_400(
    env: SimpleNamespace,
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    bad_name: str,
) -> None:
    # A project id that is not `_USER_SAFE_ID_RE`-clean — dot/traversal bait, a
    # leading non-alphanumeric, an underscore (the user/project boundary char),
    # whitespace — is rejected with a 400 before any disk access touches it
    # (T-AP-E5 path-traversal hardening guard). A bare `..`/`.` segment never
    # even reaches the handler — the HTTP layer collapses it — so these names
    # exercise the regex guard with single, non-collapsing path segments.
    env.seed('joseph-lewis', projects=[_project('alerc8')])
    _patch_stop(monkeypatch, ok=True)
    resp = client.delete(_url(bad_name))
    assert resp.status_code == 400, resp.text
    assert 'bad dbmcp project name' in resp.json()['detail']
    assert read_queue(env.queue_path) == []


def test_remove_overlong_project_name_is_400(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    env.seed('joseph-lewis', projects=[_project('alerc8')])
    _patch_stop(monkeypatch, ok=True)
    resp = client.delete(_url('a' * 33))
    assert resp.status_code == 400
    assert read_queue(env.queue_path) == []
