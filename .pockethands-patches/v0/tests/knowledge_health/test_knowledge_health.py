"""Smoke tests for knowledge_health.router (PRD §10 T-AP-G7).

The PRD spec lists three required tests:
  1. fresh palace (no warning)
  2. 48h-stale palace (warning)
  3. Obsidian.app unreachable (graceful degradation, no 500)

These tests use FastAPI's TestClient against a minimal app that mounts only
the knowledge_health router. The `get_user_auth` dependency, the Obsidian
HTTP probe, and the filesystem paths are stubbed via env vars + monkeypatch
so the test exercises the router contract WITHOUT requiring docker, a real
JWT, or a real Obsidian.app / MemPalace install.

If FastAPI isn't installed in the host Python (e.g. when this test file is
collected on the Mac shell during local Ralph iters), pytest skips the
module cleanly rather than ERROR-on-collection. The real deployed image
has FastAPI; the validator/compose_generator/reconciler tests don't depend
on it and stay green either way.
"""
from __future__ import annotations

import sqlite3
import time
from pathlib import Path
from typing import Any

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.knowledge_health import router as router_module  # noqa: E402


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.knowledge_health_router)
    return app


def _patch_user_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


def _seed_mempalace_db(path: Path, last_added: Any = None) -> None:
    """Create a sqlite drawers table with optional latest-added row.

    `last_added` may be None (empty table), an ISO-8601 string, or a unix
    epoch float — the router tolerates all three shapes (see
    `_parse_added_at`)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(path))
    try:
        conn.execute(
            'CREATE TABLE drawers (id INTEGER PRIMARY KEY, added_at TEXT)'
        )
        if last_added is not None:
            conn.execute(
                'INSERT INTO drawers (added_at) VALUES (?)', (last_added,)
            )
        conn.commit()
    finally:
        conn.close()


def _patch_paths(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    *,
    obsidian_url: str = 'https://obsidian.test.invalid:27124/health',
) -> tuple[Path, Path, Path, Path]:
    """Point the router's env-controlled paths at tmp_path. Returns the
    paths it set for vault, backup, db, palace (in that order)."""
    vault = tmp_path / 'vault'
    backup = tmp_path / 'backups'
    palace = tmp_path / 'mempalace'
    db = palace / 'knowledge_graph.sqlite3'

    monkeypatch.setenv('OH_OBSIDIAN_VAULT_PATH', str(vault))
    monkeypatch.setenv('OH_OBSIDIAN_BACKUP_DIR', str(backup))
    monkeypatch.setenv('OH_OBSIDIAN_HEALTH_URL', obsidian_url)
    monkeypatch.setenv('OH_MEMPALACE_DB_PATH', str(db))
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace))
    return vault, backup, db, palace


@pytest.fixture
def client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, 'joseph-lewis')
    return TestClient(_make_app())


@pytest.fixture
def anon_client(monkeypatch: pytest.MonkeyPatch) -> TestClient:
    _patch_user_auth(monkeypatch, None)
    return TestClient(_make_app())


# --------------------------------------------------------------------------- #
# PRD-required tests                                                          #
# --------------------------------------------------------------------------- #


def test_fresh_palace_returns_no_warning(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """PRD test 1 — fresh palace (last drawer 1h ago) → mining_warning=None."""
    vault, backup, db, _ = _patch_paths(monkeypatch, tmp_path)
    one_hour_ago = time.time() - 3600
    _seed_mempalace_db(db, last_added=router_module._iso(one_hour_ago))

    vault.mkdir()
    (vault / 'note.md').write_text('hello\n')
    backup.mkdir()
    (backup / '2026-05-19.zip').write_bytes(b'x' * 1024)

    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: True
    )

    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 200, resp.text
    body = resp.json()

    assert set(body) == {'obsidian', 'mempalace', 'checked_iso'}
    assert body['checked_iso'].endswith('Z')

    obs = body['obsidian']
    assert obs['obsidian_app_reachable'] is True
    assert obs['vault_path'].endswith('vault')
    assert obs['last_write_iso'] is not None
    assert obs['vault_size_mb'] >= 0.0
    assert obs['backup_count'] == 1
    assert obs['newest_backup_iso'] is not None

    mp = body['mempalace']
    assert mp['total_drawers'] == 1
    assert mp['last_drawer_added_iso'] is not None
    assert mp['last_mine_age_hours'] is not None
    assert mp['last_mine_age_hours'] < 2.0
    assert mp['mining_warning'] is None


def test_stale_palace_returns_warning(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """PRD test 2 — 48h-stale palace → mining_warning starts with 'stale:'."""
    _, _, db, _ = _patch_paths(monkeypatch, tmp_path)
    forty_eight_h_ago = time.time() - (48 * 3600)
    _seed_mempalace_db(db, last_added=router_module._iso(forty_eight_h_ago))

    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: True
    )

    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 200, resp.text
    mp = resp.json()['mempalace']
    assert mp['last_mine_age_hours'] is not None
    assert 47.0 <= mp['last_mine_age_hours'] <= 49.0
    assert mp['mining_warning'] is not None
    assert mp['mining_warning'].startswith('stale:')
    assert 'check Mac launchd job' not in mp['mining_warning']


def test_obsidian_unreachable_does_not_500(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """PRD test 3 — probe fails → 200 with obsidian_app_reachable=False."""
    _, _, db, _ = _patch_paths(monkeypatch, tmp_path)
    _seed_mempalace_db(db, last_added=router_module._iso(time.time() - 3600))

    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: False
    )

    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['obsidian']['obsidian_app_reachable'] is False
    # Per-section degradation: mempalace stays healthy.
    assert body['mempalace']['mining_warning'] is None


# --------------------------------------------------------------------------- #
# Additional safety smoke tests                                               #
# --------------------------------------------------------------------------- #


def test_anonymous_request_gets_401(anon_client: TestClient) -> None:
    """No UserAuth identity → 401, never a 500."""
    resp = anon_client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 401


def test_missing_mempalace_db_is_very_stale(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """No DB file → 'very stale' warning, never a 500."""
    _patch_paths(monkeypatch, tmp_path)
    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: True
    )
    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 200, resp.text
    mp = resp.json()['mempalace']
    assert mp['total_drawers'] == 0
    assert mp['mining_warning'] is not None
    assert mp['mining_warning'].startswith('very stale:')


def test_very_stale_threshold(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """200h-stale palace → 'very stale:' warning with launchd-job hint."""
    _, _, db, _ = _patch_paths(monkeypatch, tmp_path)
    two_hundred_h_ago = time.time() - (200 * 3600)
    _seed_mempalace_db(db, last_added=router_module._iso(two_hundred_h_ago))
    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: True
    )
    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 200, resp.text
    mp = resp.json()['mempalace']
    assert mp['mining_warning'] is not None
    assert mp['mining_warning'].startswith('very stale:')
    assert 'check Mac launchd job' in mp['mining_warning']


def test_obsidian_probe_swallows_url_errors(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """`_check_obsidian_reachable` must never raise — any error → False."""
    import urllib.error

    def _explode(*args: Any, **kwargs: Any):
        raise urllib.error.URLError('boom')

    monkeypatch.setattr(router_module.urllib.request, 'urlopen', _explode)
    assert router_module._check_obsidian_reachable('https://nope.invalid') is False


def test_parse_added_at_accepts_epoch_and_iso() -> None:
    """The drawers.added_at column may hold either an ISO string or an epoch
    number. Both must yield a non-None age."""
    iso_in = '2026-05-19T03:14:55Z'
    iso_out, epoch = router_module._parse_added_at(iso_in)
    assert iso_out == '2026-05-19T03:14:55Z'
    assert epoch is not None

    epoch_in = 1747706095.0
    iso_out2, epoch2 = router_module._parse_added_at(epoch_in)
    assert iso_out2 is not None and iso_out2.endswith('Z')
    assert epoch2 == epoch_in

    iso_out3, epoch3 = router_module._parse_added_at(None)
    assert iso_out3 is None and epoch3 is None

    iso_out4, epoch4 = router_module._parse_added_at('garbage')
    assert iso_out4 == 'garbage' and epoch4 is None
