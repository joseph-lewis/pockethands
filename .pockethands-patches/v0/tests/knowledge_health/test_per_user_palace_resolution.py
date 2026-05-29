"""T-7v follow-up — per-user palace resolution AT REQUEST TIME.

The new-user isolation tests (`test_new_user_isolation.py`) proved the *data*
is isolated (each user's MemPalace lives in its own docker named volume) but
they re-pointed `OH_MEMPALACE_PALACE_PATH` by hand before each probe. That left
a diagnostic-reporting gap: the endpoint itself resolved a single process-level
path, so under one server config every caller saw whatever path the deploy
configured — NOT their own per-user volume.

This module proves the gap is closed: with ONE server config
(`OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` set, env NOT re-pointed between calls)
two different authenticated users resolve to their OWN disjoint palace dirs
purely from their JWT identity. It also proves:
  - the template substitution is path-traversal-safe (a hostile id can't escape
    the template root),
  - an empty/degenerate id falls back to the single-path probe,
  - single-tenant behavior is preserved byte-for-byte when no template is set,
  - the safe-id derivation matches the named-volume convention.

Like the sibling smoke tests, this module skips cleanly when FastAPI is absent
from the host Python (local Ralph shell). The deployed image has FastAPI.
"""
from __future__ import annotations

import sqlite3
import time
from pathlib import Path

import pytest

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.knowledge_health import router as router_module  # noqa: E402

TEMPLATE_ENV = 'OH_MEMPALACE_PER_USER_PALACE_TEMPLATE'


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.knowledge_health_router)
    return app


def _patch_user(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


def _enable_per_user(monkeypatch: pytest.MonkeyPatch, root: Path) -> None:
    """Configure the server for per-user palace resolution — set ONCE, never
    re-pointed between callers (that's the whole point)."""
    template = str(root / 'oh-mcp-mempalace-{user_safe_id}-data')
    monkeypatch.setenv(TEMPLATE_ENV, template)
    monkeypatch.delenv('OH_MEMPALACE_DB_PATH', raising=False)
    monkeypatch.delenv('OH_MEMPALACE_PALACE_PATH', raising=False)
    monkeypatch.setenv('OH_OBSIDIAN_MODE', 'local_only')
    router_module._resolve_mempalace_db.cache_clear()


def _seed_legacy_drawers(palace: Path, count: int) -> None:
    palace.mkdir(parents=True, exist_ok=True)
    db = palace / 'knowledge_graph.sqlite3'
    conn = sqlite3.connect(str(db))
    try:
        conn.execute('CREATE TABLE drawers (id INTEGER PRIMARY KEY, added_at TEXT)')
        now_iso = router_module._iso(time.time())
        for _ in range(count):
            conn.execute('INSERT INTO drawers (added_at) VALUES (?)', (now_iso,))
        conn.commit()
    finally:
        conn.close()


# --------------------------------------------------------------------------- #
# safe-id derivation                                                          #
# --------------------------------------------------------------------------- #


def test_safe_id_maps_colon_to_dash() -> None:
    assert router_module._mempalace_user_safe_id('github:42229769') == (
        'github-42229769'
    )
    assert router_module._mempalace_user_safe_id('gitlab:13') == 'gitlab-13'


def test_safe_id_collapses_unsafe_runs_and_strips() -> None:
    # Path-traversal attempt collapses to a single safe segment, no `..` / `/`.
    safe = router_module._mempalace_user_safe_id('github:../../etc/passwd')
    assert safe is not None
    assert '..' not in safe
    assert '/' not in safe
    assert safe.strip('-') == safe  # no leading/trailing dashes


def test_safe_id_degenerate_id_returns_none() -> None:
    assert router_module._mempalace_user_safe_id('::') is None
    assert router_module._mempalace_user_safe_id('') is None


# --------------------------------------------------------------------------- #
# per-user resolution helper                                                  #
# --------------------------------------------------------------------------- #


def test_per_user_path_none_without_template(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.delenv(TEMPLATE_ENV, raising=False)
    assert router_module._per_user_palace_path('github:42229769') is None


def test_per_user_path_none_when_template_missing_placeholder(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setenv(TEMPLATE_ENV, str(tmp_path / 'no-placeholder'))
    assert router_module._per_user_palace_path('github:42229769') is None


def test_per_user_path_none_for_anonymous(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setenv(
        TEMPLATE_ENV, str(tmp_path / 'oh-mcp-mempalace-{user_safe_id}-data')
    )
    assert router_module._per_user_palace_path(None) is None
    assert router_module._per_user_palace_path('::') is None


def test_per_user_path_substitutes_and_stays_under_root(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setenv(
        TEMPLATE_ENV, str(tmp_path / 'oh-mcp-mempalace-{user_safe_id}-data')
    )
    resolved = router_module._per_user_palace_path('github:42229769')
    assert resolved == tmp_path / 'oh-mcp-mempalace-github-42229769-data'
    # Hostile id cannot escape the template root.
    hostile = router_module._per_user_palace_path('github:../../../../etc')
    assert hostile is not None
    assert tmp_path in hostile.parents or hostile.parent == tmp_path
    assert '..' not in hostile.parts


# --------------------------------------------------------------------------- #
# endpoint: per-user keying at request time (the core deliverable)            #
# --------------------------------------------------------------------------- #


def test_two_users_one_server_config_resolve_own_palace(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """ONE server config, env NOT re-pointed between calls: the endpoint keys
    the palace off the AUTHENTICATED caller's id. User A (seeded) sees 3; brand
    new user B (no dir) sees 0 — driven purely by identity."""
    _enable_per_user(monkeypatch, tmp_path)

    # Seed user A's own per-user volume dir (matches the template substitution).
    _seed_legacy_drawers(tmp_path / 'oh-mcp-mempalace-github-42229769-data', 3)
    # User B's dir does not exist at all — a fresh never-provisioned user.

    client = TestClient(_make_app())

    _patch_user(monkeypatch, 'github:42229769')  # Joseph
    a = client.get('/api/v1/admin/knowledge-health').json()
    assert a['mempalace']['drawer_count'] == 3
    assert str(tmp_path / 'oh-mcp-mempalace-github-42229769-data') in (
        a['mempalace']['palace_path']
    )

    # NO env change — only the identity differs.
    _patch_user(monkeypatch, 'github:99999999')  # brand-new user
    b = client.get('/api/v1/admin/knowledge-health').json()
    assert b['mempalace']['drawer_count'] == 0
    assert b['mempalace']['total_drawers'] == 0
    assert str(tmp_path / 'oh-mcp-mempalace-github-99999999-data') in (
        b['mempalace']['palace_path']
    )
    # And B's reported path is NOT A's — no cross-user bleed in the report.
    assert a['mempalace']['palace_path'] != b['mempalace']['palace_path']


def test_anonymous_still_401_with_template_set(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    _enable_per_user(monkeypatch, tmp_path)
    _patch_user(monkeypatch, None)
    resp = TestClient(_make_app()).get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 401


def test_no_template_preserves_single_path_behavior(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """With no template set, the endpoint reads the single process-level palace
    regardless of which user calls — byte-for-byte the prior behavior."""
    monkeypatch.delenv(TEMPLATE_ENV, raising=False)
    monkeypatch.delenv('OH_MEMPALACE_DB_PATH', raising=False)
    monkeypatch.setenv('OH_OBSIDIAN_MODE', 'local_only')

    shared = tmp_path / 'shared-palace'
    _seed_legacy_drawers(shared, 5)
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(shared))
    router_module._resolve_mempalace_db.cache_clear()

    client = TestClient(_make_app())

    _patch_user(monkeypatch, 'github:42229769')
    a = client.get('/api/v1/admin/knowledge-health').json()
    _patch_user(monkeypatch, 'github:99999999')
    b = client.get('/api/v1/admin/knowledge-health').json()

    # Both see the SAME single configured palace (no per-user keying).
    assert a['mempalace']['drawer_count'] == 5
    assert b['mempalace']['drawer_count'] == 5
    assert a['mempalace']['palace_path'] == b['mempalace']['palace_path']
    assert str(shared) in a['mempalace']['palace_path']
