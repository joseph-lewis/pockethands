"""FOLLOW-UP AC-8 — opt-in WRITE/DELETE against the NESTED prod settings layout.

Production stores per-user settings NESTED as
`<settings_dir>/<colon-form-dir>/settings.json` (the dir name is the raw
colon-form identity, e.g. `github:42229769`, NOT a safe id — the safe id lives
inside the file content). The opt-in WRITE (`POST`) and opt-out DELETE
(`DELETE`) endpoints previously resolved a FLAT `<dir>/<safe_id>.json` path that
does not exist on prod, so every write/delete returned 404
`no settings file for this user`.

These tests prove the resolver (`_resolve_user_settings_path`) now finds the
nested file by content-derived safe id, so a WRITE and a DELETE return 200 and
persist — and that the FLAT layout still works (backward compatibility).

Fixture style mirrors `test_opt_ins_router.py`: the router is mounted on a
throwaway FastAPI app, `get_user_auth` is patched per-fixture, and on-disk
locations are redirected into `tmp_path` via the env-var overrides the router
reads.
"""
from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_catalog import settings_paths
from openhands.server.mcp_opt_ins import router as router_module

# The raw colon-form identity auth hands back, and the sanitised safe id the
# endpoints derive from it.
USER_RAW = 'github:42229769'
USER_SAFE = 'github-42229769'

_CONTEXT7_YML = """\
name: context7
image: built-locally
port: 8080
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


def _settings_payload(opt_ins=None, *, include_user_id: bool = True) -> dict:
    """A minimal valid settings doc.

    When `include_user_id` is True the doc carries a colon-form `user_id`, which
    `_content_safe_id` sanitises to match the caller's safe id. The REAL prod
    files carry NO such key (their identity is only in the dir NAME), so
    `include_user_id=False` reproduces that shape and exercises the dir-name
    resolution fallback.
    """
    doc: dict = {
        'agent_settings': {
            'model': 'claude-opus-4-7',
            'mcp_config': {'servers': {}},
            'mcp_opt_ins': opt_ins if opt_ins is not None else [],
        },
    }
    if include_user_id:
        doc['user_id'] = USER_RAW
    return doc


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

    (catalog_dir / 'context7.yml').write_text(_CONTEXT7_YML)

    def seed_nested(payload: dict) -> Path:
        """Lay out a prod-style `<dir>/<colon-form-dir>/settings.json`."""
        nested_dir = settings_dir / USER_RAW  # 'github:42229769' — colon-form
        nested_dir.mkdir(parents=True, exist_ok=True)
        p = nested_dir / 'settings.json'
        p.write_text(json.dumps(payload))
        return p

    def seed_sibling_microagents() -> None:
        """A sibling per-user dir that holds NON-settings state (prod reality).

        On prod, alongside `github:42229769/settings.json` there is a
        `github_42229769/microagents/` dir whose name ALSO sanitises to the same
        safe id — but it has no `settings.json`, so the resolver must skip it and
        never let it shadow the real settings file.
        """
        (settings_dir / 'github_42229769' / 'microagents').mkdir(parents=True)

    def seed_flat(payload: dict) -> Path:
        p = settings_dir / f'{USER_SAFE}.json'
        p.write_text(json.dumps(payload))
        return p

    return SimpleNamespace(
        settings_dir=settings_dir,
        seed_nested=seed_nested,
        seed_flat=seed_flat,
        seed_sibling_microagents=seed_sibling_microagents,
    )


@pytest.fixture
def client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, USER_RAW)
    return TestClient(_make_app())


def _opt_in_names(path: Path) -> list[str]:
    data = json.loads(path.read_text())
    opt_ins = data['agent_settings']['mcp_opt_ins']
    return [e['name'] if isinstance(e, dict) else e for e in opt_ins]


# ─── Nested layout (prod) — the AC-8 defect ──────────────────────────────────


def test_opt_in_write_nested_layout_persists_not_404(
    env: SimpleNamespace, client: TestClient
) -> None:
    """POST against a nested prod settings file returns 200 and persists."""
    nested = env.seed_nested(_settings_payload())

    resp = client.post('/api/users/me/mcp_opt_ins/context7')

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['already_opted_in'] is False
    assert 'context7' in body['opt_ins']
    # Persisted into the SAME nested file — no flat file was created.
    assert 'context7' in _opt_in_names(nested)
    assert not (env.settings_dir / f'{USER_SAFE}.json').exists()


def test_opt_out_delete_nested_layout_persists_not_404(
    env: SimpleNamespace, client: TestClient
) -> None:
    """DELETE against a nested prod settings file returns 200 and persists."""
    nested = env.seed_nested(
        _settings_payload(opt_ins=[{'name': 'context7', 'status': 'active'}])
    )

    resp = client.delete('/api/users/me/mcp_opt_ins/context7')

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['already_opted_out'] is False
    assert 'context7' not in body['opt_ins']
    assert 'context7' not in _opt_in_names(nested)


# ─── Nested layout, NO content id key (the actual prod shape) ────────────────


def test_opt_in_write_nested_no_content_id_resolves_by_dir_name(
    env: SimpleNamespace, client: TestClient
) -> None:
    """POST resolves the nested file by SANITISED DIR NAME when the file has no
    id key — the real prod shape (`github:42229769/settings.json` carries no
    `user_id`). Regression for the iter-013/014 fix that matched on content only
    and still 404'd on prod.
    """
    env.seed_sibling_microagents()  # `github_42229769/microagents/` — must be skipped
    nested = env.seed_nested(_settings_payload(include_user_id=False))

    resp = client.post('/api/users/me/mcp_opt_ins/context7')

    assert resp.status_code == 200, resp.text
    assert 'context7' in resp.json()['opt_ins']
    assert 'context7' in _opt_in_names(nested)
    assert not (env.settings_dir / f'{USER_SAFE}.json').exists()


def test_opt_out_delete_nested_no_content_id_resolves_by_dir_name(
    env: SimpleNamespace, client: TestClient
) -> None:
    """DELETE likewise resolves by dir name when the file carries no id key."""
    env.seed_sibling_microagents()
    nested = env.seed_nested(
        _settings_payload(
            opt_ins=[{'name': 'context7', 'status': 'active'}],
            include_user_id=False,
        )
    )

    resp = client.delete('/api/users/me/mcp_opt_ins/context7')

    assert resp.status_code == 200, resp.text
    assert 'context7' not in _opt_in_names(nested)


# ─── Flat layout (legacy / tests) — backward compatibility ───────────────────


def test_opt_in_write_flat_layout_still_works(
    env: SimpleNamespace, client: TestClient
) -> None:
    """The legacy FLAT `<dir>/<safe_id>.json` layout still resolves + persists."""
    flat = env.seed_flat(_settings_payload())

    resp = client.post('/api/users/me/mcp_opt_ins/context7')

    assert resp.status_code == 200, resp.text
    assert 'context7' in _opt_in_names(flat)


# ─── _settings_dir() precedence (the prod root cause) ────────────────────────


def test_settings_dir_precedence(monkeypatch: pytest.MonkeyPatch) -> None:
    """`_settings_dir()` mirrors the reconciler's 4-rung precedence.

    Prod reality: OH_USER_SETTINGS_DIR is NOT forwarded into the container, but
    OPENHANDS_USERS_DIR=/.openhands/users IS — the WRITE path must resolve via
    rung 2, exactly like the reconciler READ path, or every opt-in 404s.
    """
    for var in ('OH_USER_SETTINGS_DIR', 'OPENHANDS_USERS_DIR', 'FILE_STORE_PATH'):
        monkeypatch.delenv(var, raising=False)

    # rung 4: nothing set → default.
    assert router_module._settings_dir() == router_module.DEFAULT_SETTINGS_DIR

    # rung 3: FILE_STORE_PATH/users.
    monkeypatch.setenv('FILE_STORE_PATH', '/.openhands')
    assert router_module._settings_dir() == Path('/.openhands/users')

    # rung 2: OPENHANDS_USERS_DIR wins over FILE_STORE_PATH (the prod case).
    monkeypatch.setenv('OPENHANDS_USERS_DIR', '/.openhands/users')
    assert router_module._settings_dir() == Path('/.openhands/users')

    # rung 1: explicit OH_USER_SETTINGS_DIR wins over everything.
    monkeypatch.setenv('OH_USER_SETTINGS_DIR', '/custom/dir')
    assert router_module._settings_dir() == Path('/custom/dir')

    # empty-string env is treated as unset (falls through to the next rung).
    monkeypatch.setenv('OH_USER_SETTINGS_DIR', '')
    assert router_module._settings_dir() == Path('/.openhands/users')


def test_opt_in_resolves_via_users_dir_env_prod_shape(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """End-to-end prod reproduction: OH_USER_SETTINGS_DIR UNSET, OPENHANDS_USERS_DIR
    points at the per-user root, a nested colon-form dir with NO id key — POST must
    still resolve (rung 2 + dir-name fallback) and persist, not 404.
    """
    settings_dir = tmp_path / 'users'
    locks_dir = tmp_path / 'locks'
    catalog_dir = tmp_path / 'catalog'
    settings_dir.mkdir()
    catalog_dir.mkdir()
    monkeypatch.delenv('OH_USER_SETTINGS_DIR', raising=False)
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_USER_LOCKS_DIR', str(locks_dir))
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', str(catalog_dir))
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(tmp_path / 'queue.json'))
    (catalog_dir / 'context7.yml').write_text(_CONTEXT7_YML)

    nested_dir = settings_dir / USER_RAW
    nested_dir.mkdir()
    (nested_dir / 'settings.json').write_text(
        json.dumps(_settings_payload(include_user_id=False))
    )

    _patch_user_auth(monkeypatch, USER_RAW)
    resp = TestClient(_make_app()).post('/api/users/me/mcp_opt_ins/context7')

    assert resp.status_code == 200, resp.text
    assert 'context7' in _opt_in_names(nested_dir / 'settings.json')


# ─── FOLLOW-UP AC-8 hardening #1 (PERF): dir-name match wins among many users ──


def test_opt_in_nested_resolves_among_many_user_dirs(
    env: SimpleNamespace, client: TestClient
) -> None:
    """With many sibling per-user dirs (none carrying a content id, the prod
    shape), the cheap dir-name pass still selects the CALLER's file — proving the
    dir-name-first resolution is correct, not just fast. Regression guard for the
    perf hardening that stopped JSON-parsing every `<user>/settings.json`.
    """
    # Seed several decoy users plus the caller, none with an id key.
    for raw in ('github:11111111', 'github:22222222', 'github:99999999'):
        d = env.settings_dir / raw
        d.mkdir(parents=True)
        (d / 'settings.json').write_text(
            json.dumps({'agent_settings': {'mcp_opt_ins': []}})
        )
    nested = env.seed_nested(_settings_payload(include_user_id=False))

    resp = client.post('/api/users/me/mcp_opt_ins/context7')

    assert resp.status_code == 200, resp.text
    # Persisted into the CALLER's file only; decoys untouched.
    assert 'context7' in _opt_in_names(nested)
    for raw in ('github:11111111', 'github:22222222', 'github:99999999'):
        decoy = env.settings_dir / raw / 'settings.json'
        assert 'context7' not in _opt_in_names(decoy)


# ─── FOLLOW-UP AC-8 hardening #2 (OBSERVABILITY): miss log carries dir+source ──


def test_resolution_miss_logs_settings_dir_and_source(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog
) -> None:
    """A resolution MISS logs the resolved settings_dir AND which env rung chose
    it, so the log alone distinguishes "user file absent" from "router pointed at
    the wrong dir". Resolves via rung 2 (OPENHANDS_USERS_DIR), the prod rung.
    """
    settings_dir = tmp_path / 'users'
    settings_dir.mkdir()
    for var in ('OH_USER_SETTINGS_DIR', 'FILE_STORE_PATH'):
        monkeypatch.delenv(var, raising=False)
    monkeypatch.setenv('OPENHANDS_USERS_DIR', str(settings_dir))

    with caplog.at_level('WARNING', logger=router_module.logger.name):
        resolved = router_module._resolve_user_settings_path(
            router_module._settings_dir(),
            USER_SAFE,
            for_write=True,
            op='write',
            name='context7',
        )

    # No file exists → flat-path fallback, exactly as before.
    assert resolved == settings_dir / f'{USER_SAFE}.json'
    text = caplog.text
    assert 'settings resolution miss' in text
    assert f'settings_dir={settings_dir}' in text
    # Source label names the env rung that chose the dir (rung 2 here).
    assert f'settings_dir_source={settings_paths.USERS_DIR_ENV}' in text


# ─── FOLLOW-UP AC-8 hardening #3 (MAINTAINABILITY): one shared resolver ───────


def test_settings_dir_resolution_shared_single_source(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """`router._settings_dir()` delegates to the shared `settings_paths` resolver
    (the SAME one the reconciler uses), so the WRITE and READ paths can't drift.
    Asserts agreement across all four precedence rungs + the source labels.
    """
    for var in ('OH_USER_SETTINGS_DIR', 'OPENHANDS_USERS_DIR', 'FILE_STORE_PATH'):
        monkeypatch.delenv(var, raising=False)

    # rung 4: default.
    assert router_module._settings_dir() == settings_paths.resolve_settings_dir()
    assert settings_paths.resolve_settings_dir_with_source() == (
        settings_paths.DEFAULT_SETTINGS_DIR,
        settings_paths.SOURCE_DEFAULT,
    )
    # rung 3: FILE_STORE_PATH/users.
    monkeypatch.setenv('FILE_STORE_PATH', '/.openhands')
    assert router_module._settings_dir() == settings_paths.resolve_settings_dir()
    assert settings_paths.resolve_settings_dir_with_source() == (
        Path('/.openhands/users'),
        settings_paths.FILE_STORE_PATH_ENV,
    )
    # rung 2: OPENHANDS_USERS_DIR (prod).
    monkeypatch.setenv('OPENHANDS_USERS_DIR', '/.openhands/users')
    assert settings_paths.resolve_settings_dir_with_source() == (
        Path('/.openhands/users'),
        settings_paths.USERS_DIR_ENV,
    )
    # rung 1: explicit override.
    monkeypatch.setenv('OH_USER_SETTINGS_DIR', '/custom/dir')
    assert router_module._settings_dir() == Path('/custom/dir')
    assert settings_paths.resolve_settings_dir_with_source() == (
        Path('/custom/dir'),
        settings_paths.SETTINGS_DIR_ENV,
    )
