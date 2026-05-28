"""Tests for the DBMCP add-project endpoint (T-AP2-API3, PRD §6.4 / §4.4).

Exit criterion (tracker / PRD §797): "happy-path + bad-password unit tests;
secrets file mode 0600 asserted."

`test_add_dbmcp_project_happy_path` and `test_add_dbmcp_project_bad_password`
are those two gate tests; the happy-path test also asserts the `.env` secrets
file is mode 0600. The rest cover the precondition rejects (no dbmcp opt-in,
duplicate project, per-user ceiling, bad project name), anonymous rejection,
the missing-settings 404, DSN escaping, control-char rejection, and that a
failed probe persists NOTHING.

The router is mounted on a throwaway FastAPI app; `get_user_auth` is patched
per-fixture and `_probe_connection` is monkeypatched so no test shells out to
docker. On-disk locations are redirected into `tmp_path` via env-var overrides.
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

_DBMCP_YML = """\
name: dbmcp
image: built-locally
port: 5050
isolation:
  category: B
  cleanup_on_optout:
    strategy: hard_delete_immediate
"""

_GOOD_BODY = {
    'name': 'alerc8',
    'host': 'sql.example.com',
    'database': 'AlercDB',
    'username': 'sa',
    'password': 's3cr3t-pw',
    'auth_type': 'sql',
}

_ADD_URL = '/api/users/me/mcp_opt_ins/dbmcp/projects'


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _patch_user_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)
    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


def _patch_probe(
    monkeypatch: pytest.MonkeyPatch,
    *,
    ok: bool,
    detail: str = 'ok',
    capture: list[str] | None = None,
) -> None:
    """Replace the transient test-connect with a deterministic fake."""
    def _fake_probe(dsn: str) -> router_module._ProbeResult:
        if capture is not None:
            capture.append(dsn)
        return router_module._ProbeResult(ok, detail)
    monkeypatch.setattr(router_module, '_probe_connection', _fake_probe)


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.opt_ins_router)
    return app


@pytest.fixture
def env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    """Redirect every on-disk location into tmp_path and seed a dbmcp catalog."""
    settings_dir = tmp_path / 'settings'
    locks_dir = tmp_path / 'locks'
    catalog_dir = tmp_path / 'catalog'
    secrets_dir = tmp_path / 'secrets'
    queue_path = tmp_path / 'reconciler-queue.json'
    settings_dir.mkdir()
    catalog_dir.mkdir()

    monkeypatch.setenv('OH_USER_SETTINGS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_USER_LOCKS_DIR', str(locks_dir))
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', str(catalog_dir))
    monkeypatch.setenv('OH_USER_SECRETS_DIR', str(secrets_dir))
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(queue_path))

    (catalog_dir / 'dbmcp.yml').write_text(_DBMCP_YML)

    def seed(
        user_safe_id: str,
        *,
        opt_ins: list | None = None,
        projects: list | None = None,
    ) -> Path:
        """Write a per-user settings file. Defaults: dbmcp opted in, 0 projects."""
        agent: dict = {
            'model': 'claude-opus-4-7',
            'mcp_config': {'servers': {}},
            'mcp_opt_ins': opt_ins if opt_ins is not None else ['dbmcp'],
        }
        if projects is not None:
            agent['mcp_resources'] = {'dbmcp': {'projects': projects}}
        path = settings_dir / f'{user_safe_id}.json'
        path.write_text(json.dumps({'user_id': user_safe_id, 'agent_settings': agent}))
        return path

    return SimpleNamespace(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        secrets_dir=secrets_dir,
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
# Exit-criterion gate test #1 — happy path                                    #
# --------------------------------------------------------------------------- #


def test_add_dbmcp_project_happy_path(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings_path = env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['name'] == 'alerc8'
    assert body['project_safe_id'] == 'alerc8'
    assert body['container'] == 'oh-mcp-dbmcp-joseph-lewis_alerc8'
    assert body['connection_ok'] is True
    assert body['projects'] == ['alerc8']
    assert body['job_id']

    # Secrets file written with mode 0600 — it holds a live SQL Server password.
    secrets_path = Path(body['secrets_path'])
    assert secrets_path == (
        env.secrets_dir / 'joseph-lewis' / 'dbmcp' / 'alerc8.env'
    )
    assert secrets_path.is_file()
    assert oct(secrets_path.stat().st_mode & 0o777) == '0o600'
    content = secrets_path.read_text()
    assert content.startswith('# DBMCP per-project credentials')
    assert 'DBMCP_TARGETS=' in content
    assert 's3cr3t-pw' in content  # the verified password is what gets persisted

    # Project recorded under mcp_resources.dbmcp.projects.
    settings = json.loads(settings_path.read_text())
    projects = settings['agent_settings']['mcp_resources']['dbmcp']['projects']
    assert len(projects) == 1
    proj = projects[0]
    assert proj['name'] == 'alerc8'
    assert proj['friendly_name'] == 'alerc8'
    assert proj['host'] == 'sql.example.com'
    assert proj['database'] == 'AlercDB'
    assert proj['auth_type'] == 'sql'
    assert proj['container'] == 'oh-mcp-dbmcp-joseph-lewis_alerc8'
    assert proj['port'] is None
    assert proj['added_at']

    # Reconciler queue contains the provision job, keyed on the dbmcp MCP.
    jobs = read_queue(env.queue_path)
    assert len(jobs) == 1
    assert jobs[0]['job'] == JOB_PROVISION
    assert jobs[0]['user_safe_id'] == 'joseph-lewis'
    assert jobs[0]['mcp_name'] == 'dbmcp'
    assert jobs[0]['id'] == body['job_id']


# --------------------------------------------------------------------------- #
# Exit-criterion gate test #2 — bad password                                  #
# --------------------------------------------------------------------------- #


def test_add_dbmcp_project_bad_password(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings_path = env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=False, detail="Login failed for user 'sa'.")

    resp = client.post(_ADD_URL, json={**_GOOD_BODY, 'password': 'wrong-pw'})
    assert resp.status_code == 400, resp.text
    assert 'connection test failed' in resp.json()['detail']
    assert "Login failed for user 'sa'." in resp.json()['detail']

    # PRD §4.4 — on a failed connection test, creds are NOT stored.
    secrets_path = env.secrets_dir / 'joseph-lewis' / 'dbmcp' / 'alerc8.env'
    assert not secrets_path.exists()

    # Settings untouched, no reconciler job enqueued.
    settings = json.loads(settings_path.read_text())
    assert 'mcp_resources' not in settings['agent_settings'] or not (
        settings['agent_settings'].get('mcp_resources', {})
        .get('dbmcp', {})
        .get('projects')
    )
    assert read_queue(env.queue_path) == []


# --------------------------------------------------------------------------- #
# Precondition rejects                                                        #
# --------------------------------------------------------------------------- #


def test_add_requires_dbmcp_optin(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Caller has not toggled the dbmcp master switch on.
    env.seed('joseph-lewis', opt_ins=['sentinel'])
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 409
    assert 'opt into the dbmcp MCP' in resp.json()['detail']
    # Rejected before the probe — nothing on disk.
    assert not (env.secrets_dir / 'joseph-lewis').exists()
    assert read_queue(env.queue_path) == []


def test_add_duplicate_project_is_409(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    env.seed('joseph-lewis', projects=[{'name': 'alerc8'}])
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 409
    assert 'already exists' in resp.json()['detail']
    assert read_queue(env.queue_path) == []


def test_add_project_limit_is_429(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Ten existing projects — the caller is at the per-user ceiling.
    env.seed('joseph-lewis', projects=[{'name': f'db{i}'} for i in range(10)])
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 429
    assert 'limit reached' in resp.json()['detail']
    assert not (env.secrets_dir / 'joseph-lewis' / 'dbmcp' / 'alerc8.env').exists()


def test_add_bad_project_name_is_400(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)

    # A name that sanitises to an empty / all-separator string has no safe id.
    resp = client.post(_ADD_URL, json={**_GOOD_BODY, 'name': '   '})
    assert resp.status_code == 400
    assert 'safe id' in resp.json()['detail']
    assert read_queue(env.queue_path) == []


def test_add_friendly_name_derives_safe_id(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings_path = env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json={**_GOOD_BODY, 'name': 'My Prod DB!'})
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['project_safe_id'] == 'My-Prod-DB-'
    assert body['name'] == 'My Prod DB!'

    proj = json.loads(settings_path.read_text())[
        'agent_settings']['mcp_resources']['dbmcp']['projects'][0]
    assert proj['name'] == 'My-Prod-DB-'
    assert proj['friendly_name'] == 'My Prod DB!'


def test_add_control_chars_rejected(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json={**_GOOD_BODY, 'password': 'pw\nINJECT=1'})
    assert resp.status_code == 400
    assert 'control characters' in resp.json()['detail']
    assert not (env.secrets_dir / 'joseph-lewis' / 'dbmcp' / 'alerc8.env').exists()


def test_add_anonymous_is_401(
    env: SimpleNamespace, anon_client: TestClient
) -> None:
    resp = anon_client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 401


def test_add_missing_settings_file_is_404(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # No settings file seeded for joseph-lewis.
    _patch_probe(monkeypatch, ok=True)
    resp = client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 404
    assert read_queue(env.queue_path) == []


def test_add_extra_field_is_422(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)
    resp = client.post(_ADD_URL, json={**_GOOD_BODY, 'rogue': 'x'})
    assert resp.status_code == 422


def test_add_bad_auth_type_is_422(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)
    resp = client.post(_ADD_URL, json={**_GOOD_BODY, 'auth_type': 'kerberos'})
    assert resp.status_code == 422


# --------------------------------------------------------------------------- #
# DSN construction + probe wiring                                             #
# --------------------------------------------------------------------------- #


def test_probe_receives_brace_escaped_dsn(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    env.seed('joseph-lewis')
    captured: list[str] = []
    _patch_probe(monkeypatch, ok=True, capture=captured)

    # A password containing ODBC-significant chars must be brace-escaped so the
    # connection string round-trips intact.
    resp = client.post(_ADD_URL, json={**_GOOD_BODY, 'password': 'p;w}x'})
    assert resp.status_code == 200, resp.text

    assert len(captured) == 1
    dsn = captured[0]
    assert 'DRIVER={ODBC Driver 18 for SQL Server}' in dsn
    assert 'SERVER={sql.example.com}' in dsn
    # `}` inside the value is doubled per the ODBC grammar.
    assert 'PWD={p;w}}x}' in dsn


def test_secrets_dir_tree_is_private(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 200, resp.text

    # The WHOLE per-user secrets sub-tree is created mode 0700 — not just the
    # leaf `dbmcp` dir. `mkdir(parents=True, mode=0o700)` only sets the leaf, so
    # without the explicit chmod the `${user_safe_id}` dir would land at 0755
    # and a local user could enumerate which MCPs a user holds secrets for.
    user_dir = env.secrets_dir / 'joseph-lewis'
    dbmcp_dir = user_dir / 'dbmcp'
    assert oct(user_dir.stat().st_mode & 0o777) == '0o700'
    assert oct(dbmcp_dir.stat().st_mode & 0o777) == '0o700'


def test_second_project_appends(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings_path = env.seed('joseph-lewis', projects=[{'name': 'alerc8'}])
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json={**_GOOD_BODY, 'name': 'mvrassist'})
    assert resp.status_code == 200, resp.text
    assert resp.json()['projects'] == ['alerc8', 'mvrassist']

    projects = json.loads(settings_path.read_text())[
        'agent_settings']['mcp_resources']['dbmcp']['projects']
    assert [p['name'] for p in projects] == ['alerc8', 'mvrassist']


# --------------------------------------------------------------------------- #
# T-MP-37 — per-user secrets path perms audit (file 0600, dir tree 0700)      #
# --------------------------------------------------------------------------- #


def test_dbmcp_secrets_perms_after_create(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """T-MP-37: after a create, the full secrets path is locked down.

    `${secrets_root}/${user_safe_id}/dbmcp/${project_safe_id}.env` must be 0600
    (live SQL Server password) and EVERY per-user directory component down to
    the `dbmcp` leaf must be 0700, so no other local user can traverse the tree
    or enumerate which MCPs a user holds secrets for.
    """
    env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 200, resp.text

    user_dir = env.secrets_dir / 'joseph-lewis'
    dbmcp_dir = user_dir / 'dbmcp'
    env_file = dbmcp_dir / 'alerc8.env'

    assert env_file.is_file()
    assert oct(env_file.stat().st_mode & 0o777) == '0o600'
    assert oct(dbmcp_dir.stat().st_mode & 0o777) == '0o700'
    # The intermediate per-user dir is the one `mkdir(parents=True, mode=...)`
    # would have left at the default umask (0755) — this is the regression
    # guard for that gap.
    assert oct(user_dir.stat().st_mode & 0o777) == '0o700'


def test_dbmcp_secrets_repairs_preexisting_loose_perms(
    env: SimpleNamespace, client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """T-MP-37: a per-user dir that pre-existed at a loose mode gets tightened.

    Simulates a tree created before the hardening (or by `mkdir -p`'s default
    umask): the `${user_safe_id}` dir already exists at 0755. The create path
    must `chmod` it back down to 0700 (the `exist_ok=True` repair branch).
    """
    user_dir = env.secrets_dir / 'joseph-lewis'
    user_dir.mkdir(parents=True)
    user_dir.chmod(0o755)  # pre-existing world-traversable dir
    assert oct(user_dir.stat().st_mode & 0o777) == '0o755'

    env.seed('joseph-lewis')
    _patch_probe(monkeypatch, ok=True)

    resp = client.post(_ADD_URL, json=_GOOD_BODY)
    assert resp.status_code == 200, resp.text

    assert oct(user_dir.stat().st_mode & 0o777) == '0o700'
    assert oct((user_dir / 'dbmcp').stat().st_mode & 0o777) == '0o700'
