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
    # T-KH-S6.5 wired `_gather_mempalace()` onto the lru_cached
    # `_resolve_mempalace_db()`; clear it so each endpoint test resolves against
    # the env vars it just set instead of a prior test's cached resolution.
    router_module._resolve_mempalace_db.cache_clear()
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

    # T-KH-S3 adds the top-level `schema_version` contract key (PRD §1.4); the
    # other three keys are unchanged.
    assert set(body) == {'schema_version', 'obsidian', 'mempalace', 'checked_iso'}
    assert body['schema_version'] == 2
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


# --------------------------------------------------------------------------- #
# T-KH-S1 — MemPalace DB filename + schema auto-detect (PRD §1.1, §3.A)        #
# --------------------------------------------------------------------------- #


def _seed_chroma_db(path: Path) -> None:
    """Create a Chroma-shaped sqlite3 file (has an `embeddings` table)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(path))
    try:
        conn.execute(
            'CREATE TABLE embeddings (id INTEGER PRIMARY KEY, embedding BLOB)'
        )
        conn.execute('CREATE TABLE collections (id TEXT PRIMARY KEY, name TEXT)')
        conn.commit()
    finally:
        conn.close()


def _clear_resolve_cache() -> None:
    """`_resolve_mempalace_db` is module-level @lru_cache'd; clear it so each
    test reads the env it just set (otherwise the first call's result bleeds)."""
    router_module._resolve_mempalace_db.cache_clear()


def test_mempalace_db_auto_detect_chroma(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """T-KH-T1 — a palace dir holding chroma.sqlite3 resolves to schema 'chroma'."""
    palace = tmp_path / 'palace'
    palace.mkdir()
    _seed_chroma_db(palace / 'chroma.sqlite3')
    monkeypatch.delenv('OH_MEMPALACE_DB_PATH', raising=False)
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace))
    _clear_resolve_cache()

    db_path, schema = router_module._resolve_mempalace_db()
    assert schema == 'chroma'
    assert db_path == palace / 'chroma.sqlite3'

    # _detect_mempalace_schema agrees directly.
    kind, tables = router_module._detect_mempalace_schema(palace / 'chroma.sqlite3')
    assert kind == 'chroma'
    assert 'embeddings' in tables


def test_mempalace_db_auto_detect_legacy(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """T-KH-T2 — a palace dir holding only knowledge_graph.sqlite3 with a
    `drawers` table resolves to schema 'legacy'."""
    palace = tmp_path / 'palace'
    palace.mkdir()
    _seed_mempalace_db(palace / 'knowledge_graph.sqlite3')
    monkeypatch.delenv('OH_MEMPALACE_DB_PATH', raising=False)
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace))
    _clear_resolve_cache()

    db_path, schema = router_module._resolve_mempalace_db()
    assert schema == 'legacy'
    assert db_path == palace / 'knowledge_graph.sqlite3'

    kind, tables = router_module._detect_mempalace_schema(
        palace / 'knowledge_graph.sqlite3'
    )
    assert kind == 'legacy'
    assert 'drawers' in tables


def test_mempalace_db_auto_detect_none(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """T-KH-T3 — an empty palace dir resolves to the legacy default filename
    inside the palace + schema 'unknown'. (The candidate-list warning string is
    built by _gather_mempalace in a later task; here we assert the resolution.)"""
    palace = tmp_path / 'palace'
    palace.mkdir()
    monkeypatch.delenv('OH_MEMPALACE_DB_PATH', raising=False)
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace))
    _clear_resolve_cache()

    db_path, schema = router_module._resolve_mempalace_db()
    assert schema == 'unknown'
    assert db_path == palace / 'knowledge_graph.sqlite3'
    # All three documented candidates are still the canonical list.
    assert router_module.MEMPALACE_DB_CANDIDATES == (
        'chroma.sqlite3',
        'knowledge_graph.sqlite3',
        'mempalace.db',
    )


def test_mempalace_db_explicit_override_takes_precedence(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """T-KH-T4 — a valid OH_MEMPALACE_DB_PATH bypasses auto-detect entirely."""
    explicit = tmp_path / 'explicit.db'
    _seed_chroma_db(explicit)
    # A different, also-valid candidate sits in the palace dir; the explicit
    # override must win over it.
    palace = tmp_path / 'palace'
    palace.mkdir()
    _seed_mempalace_db(palace / 'knowledge_graph.sqlite3')

    monkeypatch.setenv('OH_MEMPALACE_DB_PATH', str(explicit))
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace))
    _clear_resolve_cache()

    db_path, schema = router_module._resolve_mempalace_db()
    assert db_path == explicit
    assert schema == 'chroma'


def test_mempalace_db_explicit_override_falls_back_if_broken(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """T-KH-T5 — a missing OH_MEMPALACE_DB_PATH logs a WARNING and falls back to
    auto-detect on the palace dir."""
    import logging

    missing = tmp_path / 'does-not-exist.db'
    palace = tmp_path / 'palace'
    palace.mkdir()
    _seed_chroma_db(palace / 'chroma.sqlite3')

    monkeypatch.setenv('OH_MEMPALACE_DB_PATH', str(missing))
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace))
    _clear_resolve_cache()

    with caplog.at_level(logging.WARNING, logger=router_module.logger.name):
        db_path, schema = router_module._resolve_mempalace_db()

    assert db_path == palace / 'chroma.sqlite3'
    assert schema == 'chroma'
    assert any(
        'OH_MEMPALACE_DB_PATH' in rec.message and 'does not exist' in rec.message
        for rec in caplog.records
    )


def test_sighup_invalidates_resolution_cache(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """T-KH-T8 — SIGHUP clears the resolution cache so a changed palace is
    picked up on the next call (PRD §1.1 caching, §8.4)."""
    import os
    import signal as signal_mod
    import time as time_mod

    if not hasattr(signal_mod, 'SIGHUP'):
        pytest.skip('SIGHUP not available on this platform')

    # Make sure the handler is registered before we raise the signal — otherwise
    # the default SIGHUP disposition would terminate the test process.
    router_module._register_sighup_handler()
    if signal_mod.getsignal(signal_mod.SIGHUP) in (
        signal_mod.SIG_DFL,
        signal_mod.SIG_IGN,
    ):
        pytest.skip('SIGHUP handler not registered (not main thread)')

    palace1 = tmp_path / 'palace1'
    palace1.mkdir()
    _seed_chroma_db(palace1 / 'chroma.sqlite3')
    monkeypatch.delenv('OH_MEMPALACE_DB_PATH', raising=False)
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace1))
    _clear_resolve_cache()

    db1, schema1 = router_module._resolve_mempalace_db()
    assert schema1 == 'chroma'
    assert db1 == palace1 / 'chroma.sqlite3'

    # Point at a different palace holding a legacy DB. Without invalidation the
    # cache should still return the first result.
    palace2 = tmp_path / 'palace2'
    palace2.mkdir()
    _seed_mempalace_db(palace2 / 'knowledge_graph.sqlite3')
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace2))

    db_cached, _ = router_module._resolve_mempalace_db()
    assert db_cached == db1, 'cache should still hold the first resolution'

    # SIGHUP → handler clears the cache.
    os.kill(os.getpid(), signal_mod.SIGHUP)
    # Python runs the handler between bytecodes on the main thread; give it a
    # beat to be delivered.
    for _ in range(20):
        if router_module._resolve_mempalace_db.cache_info().currsize == 0:
            break
        time_mod.sleep(0.01)

    db2, schema2 = router_module._resolve_mempalace_db()
    assert schema2 == 'legacy'
    assert db2 == palace2 / 'knowledge_graph.sqlite3'


# --------------------------------------------------------------------------- #
# T-KH-S2 — Obsidian mode branching (PRD §1.3, §8.6, §3.A.3)                   #
# --------------------------------------------------------------------------- #


def test_obsidian_local_only_mode_default(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """T-KH-T6 — with all OH_OBSIDIAN_* env vars unset, _gather_obsidian()
    returns the local_only shape and makes NO HTTP probe (PRD §1.3, §3.C)."""
    for var in (
        'OH_OBSIDIAN_MODE',
        'OH_OBSIDIAN_VAULT_PATH',
        'OH_OBSIDIAN_BACKUP_DIR',
        'OH_OBSIDIAN_HEALTH_URL',
    ):
        monkeypatch.delenv(var, raising=False)

    def _spy_urlopen(*args: Any, **kwargs: Any):
        raise AssertionError('urlopen must not be called in local_only mode')

    monkeypatch.setattr(router_module.urllib.request, 'urlopen', _spy_urlopen)

    section = router_module._gather_obsidian()
    assert section['mode'] == 'local_only'
    assert section['reachable'] is True
    assert section['summary'] == router_module.DEFAULT_OBSIDIAN_LOCAL_ONLY_SUMMARY
    # Vault-specific fields are NULL (Flutter renders "—" not "0 MB"/"unknown").
    assert section['vault_path'] is None
    assert section['vault_size_mb'] is None
    assert section['last_write_iso'] is None
    assert section['obsidian_app_reachable'] is None
    assert section['backup_count'] is None
    assert section['newest_backup_iso'] is None


def test_obsidian_server_mounted_mode_preserves_legacy_behavior(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """T-KH-T7 — OH_OBSIDIAN_MODE=server_mounted reproduces today's v1 shape
    plus a `mode` discriminator (PRD §1.3, §3.A.3)."""
    vault = tmp_path / 'vault'
    backup = tmp_path / 'backups'
    vault.mkdir()
    (vault / 'note.md').write_text('hello\n')
    backup.mkdir()
    (backup / '2026-05-27.zip').write_bytes(b'x' * 2048)

    monkeypatch.setenv('OH_OBSIDIAN_MODE', 'server_mounted')
    monkeypatch.setenv('OH_OBSIDIAN_VAULT_PATH', str(vault))
    monkeypatch.setenv('OH_OBSIDIAN_BACKUP_DIR', str(backup))
    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: True
    )

    section = router_module._gather_obsidian()
    assert section['mode'] == 'server_mounted'
    # All v1 keys present with real (non-None) values.
    assert section['vault_path'] == str(vault)
    assert section['vault_size_mb'] >= 0.0
    assert section['last_write_iso'] is not None
    assert section['obsidian_app_reachable'] is True
    assert section['backup_count'] == 1
    assert section['newest_backup_iso'] is not None


def test_legacy_vault_path_implies_server_mounted(
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """T-KH-T10 — OH_OBSIDIAN_VAULT_PATH set with no OH_OBSIDIAN_MODE resolves
    to server_mounted and logs a one-time WARNING (PRD §8.6 migration path)."""
    import logging

    monkeypatch.delenv('OH_OBSIDIAN_MODE', raising=False)
    monkeypatch.setenv('OH_OBSIDIAN_VAULT_PATH', '/tmp/oh-test-vault-nonexistent')
    # Reset the one-time guard so the WARNING fires regardless of earlier calls
    # in the same process (monkeypatch restores the original value after).
    monkeypatch.setattr(router_module, '_legacy_vault_mode_warned', False)

    with caplog.at_level(logging.WARNING, logger=router_module.logger.name):
        mode = router_module._obsidian_mode()

    assert mode == 'server_mounted'
    assert any(
        'server_mounted config detected' in rec.message for rec in caplog.records
    )


# --------------------------------------------------------------------------- #
# T-KH-S3 — schema_version + 503 graceful-degradation wrapper (PRD §1.4,       #
# §3.A.5, §8.9)                                                                #
# --------------------------------------------------------------------------- #


def test_schema_version_present_on_success(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """The happy-path response carries `schema_version: 2` at the top level
    (PRD §1.4, §3.A.5)."""
    _, _, db, _ = _patch_paths(monkeypatch, tmp_path)
    _seed_mempalace_db(db, last_added=router_module._iso(time.time() - 3600))
    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: True
    )

    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['schema_version'] == router_module.KNOWLEDGE_HEALTH_RESPONSE_SCHEMA_VERSION
    assert body['schema_version'] == 2


def test_route_handler_503_on_unexpected_exception(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """T-KH-T9 — an unexpected (non-HTTPException) error in a gather helper
    degrades to a 503 with the documented payload, never a 500 (PRD §3.A.5,
    §8.9)."""
    _patch_paths(monkeypatch, tmp_path)
    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: True
    )

    def _boom(*args: Any, **kwargs: Any) -> dict[str, Any]:
        raise RuntimeError('synthetic mempalace failure')

    monkeypatch.setattr(router_module, '_gather_mempalace', _boom)

    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 503, resp.text
    body = resp.json()
    assert body['schema_version'] == 2
    assert body['error'] == 'knowledge_health_unavailable'
    assert 'synthetic mempalace failure' in body['detail']


def test_unexpected_exception_does_not_leak_as_401_or_500(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """A NotImplementedError from the obsidian arm (e.g. mac_tailscale_probe)
    is caught by the wrapper and returned as 503, not 500 (PRD §3.A.5)."""
    _patch_paths(monkeypatch, tmp_path)

    def _not_impl(*args: Any, **kwargs: Any) -> dict[str, Any]:
        raise NotImplementedError('mac_tailscale_probe reserved for a future PRD')

    monkeypatch.setattr(router_module, '_gather_obsidian', _not_impl)

    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 503, resp.text
    body = resp.json()
    assert body['error'] == 'knowledge_health_unavailable'
    assert 'mac_tailscale_probe' in body['detail']


def test_missing_db_warning_lists_candidate_filenames(
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
) -> None:
    """When no MemPalace DB is on disk (schema 'unknown'), the warning lists
    the candidate filenames the auto-detect looks for (PRD §3.A.5). Prefix
    stays `very stale:` so the existing freshness contract holds."""
    _patch_paths(monkeypatch, tmp_path)
    monkeypatch.setattr(
        router_module, '_check_obsidian_reachable', lambda *a, **kw: True
    )

    resp = client.get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 200, resp.text
    warning = resp.json()['mempalace']['mining_warning']
    assert warning is not None
    assert warning.startswith('very stale:')
    for name in router_module.MEMPALACE_DB_CANDIDATES:
        assert name in warning


# --------------------------------------------------------------------------- #
# T-KH-S6.5 — _gather_mempalace() wired onto _resolve_mempalace_db() (PRD       #
# §3.A.4, §1.1, §1.2). Chroma branch emits the v2 keys + v1 aliases.           #
# --------------------------------------------------------------------------- #


def _seed_chroma_db_with_rows(path: Path, n_embeddings: int) -> None:
    """A Chroma-shaped sqlite3 file with `n_embeddings` rows in `embeddings`."""
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(path))
    try:
        conn.execute(
            'CREATE TABLE embeddings (id INTEGER PRIMARY KEY, embedding BLOB)'
        )
        conn.execute('CREATE TABLE collections (id TEXT PRIMARY KEY, name TEXT)')
        for _ in range(n_embeddings):
            conn.execute('INSERT INTO embeddings (embedding) VALUES (?)', (b'x',))
        conn.commit()
    finally:
        conn.close()


def test_gather_mempalace_chroma_emits_v2_keys(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """T-KH-S6.5 — auto-detecting a chroma.sqlite3 makes `_gather_mempalace()`
    emit `schema_detected="chroma"`, `drawer_count>0` (embeddings + per-wing
    snapshot dirs), `wing_count`, and keep `total_drawers` as an alias of
    `drawer_count` so the v1 contract (PRD §1.4) holds."""
    palace = tmp_path / 'palace'
    palace.mkdir()
    _seed_chroma_db_with_rows(palace / 'chroma.sqlite3', n_embeddings=3)
    # One per-wing snapshot dir (UUID-named) → wing_count == 1.
    (palace / '11111111-1111-1111-1111-111111111111').mkdir()

    monkeypatch.delenv('OH_MEMPALACE_DB_PATH', raising=False)
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace))
    _clear_resolve_cache()

    mp = router_module._gather_mempalace()
    assert mp['schema_detected'] == 'chroma'
    assert mp['db_path'].endswith('chroma.sqlite3')
    assert mp['wing_count'] == 1
    # 3 embeddings + 1 wing dir = 4.
    assert mp['drawer_count'] == 4
    assert mp['drawer_count'] > 0
    # v1 alias mirrors the canonical count (back-compat, PRD §1.4).
    assert mp['total_drawers'] == mp['drawer_count']
    # last_added falls to the wing-dir mtime ladder (no embedding_metadata),
    # so it resolves and the freshly-created wing keeps the chip green.
    assert mp['last_added_iso'] is not None
    assert mp['last_drawer_added_iso'] == mp['last_added_iso']
    assert mp['age_hours'] is not None
    assert mp['last_mine_age_hours'] == mp['age_hours']
    assert mp['warning'] is None
    assert mp['mining_warning'] == mp['warning']
