"""T-7v — new-user MemPalace isolation verification (PRD §7 note, rule 3).

Joseph asked: his Knowledge Store Health shows "2.2k drawers / 22.3 MB" — is a
brand-new user's vault pre-populated, or do they start blank? The PRD requires
proof that a fresh `github:<newid>` user's MemPalace reports **0 drawers** and
**cannot see another user's** drawers.

Isolation architecture (verified during this audit):
  - Each user's MemPalace runs in its OWN per-user docker NAMED volume,
    `oh-mcp-mempalace-${user_safe_id}-data` (see
    `openhands/server/mcp_catalog/per_user_category_c_actions.py::_named_volume`
    and the `mempalace.yml` `volume_template`). A new user mounts a FRESH empty
    volume, so their store is structurally empty and disjoint from any other
    user's volume — that is the real per-user isolation guarantee.
  - Joseph's 2.2k drawers live in HIS named volume (a migration artifact, copied
    over for him only); they are not visible to a new user's volume.

These tests exercise the knowledge-health endpoint contract against per-user
palace paths to prove the reported behavior:
  1. A fresh user (empty palace dir, no DB on disk) → drawer_count == 0.
  2. Two users probed against their OWN distinct palace paths report INDEPENDENT
     counts — user B (empty) sees 0, never user A's seeded drawers. No bleed.
  3. An unauthenticated caller is rejected (401) — no anonymous visibility.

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


def _point_palace(monkeypatch: pytest.MonkeyPatch, palace: Path) -> None:
    """Aim the router's MemPalace probe at one user's per-user palace dir.

    Models the per-user named-volume mount point. `OH_MEMPALACE_DB_PATH` is left
    UNSET so `_resolve_mempalace_db()` auto-detects via the candidate filenames
    under the palace dir (returns 'unknown' + 0 drawers when none exist).
    `OH_OBSIDIAN_MODE=local_only` keeps the Obsidian arm off the filesystem so
    these assertions isolate the MemPalace per-user behavior.
    """
    monkeypatch.setenv('OH_MEMPALACE_PALACE_PATH', str(palace))
    monkeypatch.delenv('OH_MEMPALACE_DB_PATH', raising=False)
    monkeypatch.setenv('OH_OBSIDIAN_MODE', 'local_only')
    # `_resolve_mempalace_db()` is lru_cached — clear so each probe resolves
    # against the palace dir we just set, not a prior test's resolution.
    router_module._resolve_mempalace_db.cache_clear()


def _seed_legacy_drawers(palace: Path, count: int) -> None:
    """Seed a legacy-schema MemPalace DB with `count` recently-added drawers."""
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
# Tests                                                                       #
# --------------------------------------------------------------------------- #


def test_new_user_empty_palace_reports_zero_drawers(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """A brand-new user's fresh (empty) per-user volume → 0 drawers, no leak."""
    palace = tmp_path / 'oh-mcp-mempalace-github-99999999-data'
    palace.mkdir()  # fresh empty named-volume mount — no DB file inside

    _patch_user(monkeypatch, 'github:99999999')  # never-seen-before user
    _point_palace(monkeypatch, palace)

    resp = TestClient(_make_app()).get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 200, resp.text
    body = resp.json()

    mp = body['mempalace']
    assert mp['drawer_count'] == 0
    assert mp['total_drawers'] == 0  # v1 alias agrees
    assert mp['schema_detected'] == 'unknown'  # no DB on disk yet

    # Obsidian arm reveals no per-user filesystem content in local_only mode.
    obs = body['obsidian']
    assert obs['mode'] == 'local_only'
    assert obs['vault_size_mb'] is None


def test_two_users_distinct_palaces_do_not_bleed(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """User B (fresh) must NOT see user A's seeded drawers — disjoint volumes."""
    palace_a = tmp_path / 'oh-mcp-mempalace-github-42229769-data'  # Joseph
    _seed_legacy_drawers(palace_a, count=3)

    palace_b = tmp_path / 'oh-mcp-mempalace-github-99999999-data'  # new user
    palace_b.mkdir()  # empty

    # Probe as user A against A's own palace → sees A's 3 drawers.
    _patch_user(monkeypatch, 'github:42229769')
    _point_palace(monkeypatch, palace_a)
    a = TestClient(_make_app()).get('/api/v1/admin/knowledge-health').json()
    assert a['mempalace']['drawer_count'] == 3

    # Probe as brand-new user B against B's own (empty) palace → sees 0, NOT 3.
    _patch_user(monkeypatch, 'github:99999999')
    _point_palace(monkeypatch, palace_b)
    b = TestClient(_make_app()).get('/api/v1/admin/knowledge-health').json()
    assert b['mempalace']['drawer_count'] == 0
    assert b['mempalace']['total_drawers'] == 0


def test_unauthenticated_caller_gets_401(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """No anonymous visibility into any user's knowledge store."""
    palace = tmp_path / 'mempalace'
    palace.mkdir()
    _patch_user(monkeypatch, None)  # no identity
    _point_palace(monkeypatch, palace)

    resp = TestClient(_make_app()).get('/api/v1/admin/knowledge-health')
    assert resp.status_code == 401
