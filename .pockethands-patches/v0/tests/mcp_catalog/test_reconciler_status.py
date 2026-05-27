"""Tests for T-MP-38 — admin-only reconciler status + its ring buffer.

Two halves:

  1. `ReconcilerStatusBuffer` unit tests — the in-memory ring that the
     background loop feeds: capacity cap (keeps the last N), oldest-first
     ordering, the compact JSON-serialisable summary shape (counts only — no
     unbounded `ActionRecord` list, no secrets), and that the production loop
     (`_reconciler_loop`) actually records one summary per tick.

  2. `GET /api/v1/admin/reconciler/status` router tests — admin sees the
     summaries, a non-admin gets 403 (unlike the catalog `GET /` which serves
     every authenticated user a stripped row, reconciler internals are
     operator-only), and an anonymous caller gets 401.

Self-contained (own FakeDocker + auth fixtures) per the sibling-test pattern;
async ticks are driven with `asyncio.run` so no `pytest-asyncio` is needed.
"""
from __future__ import annotations

import asyncio
import contextlib
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from openhands.server.mcp_catalog import background_reconciler as bgr
from openhands.server.mcp_catalog import router as router_module
from openhands.server.mcp_catalog.background_reconciler import (
    ReconcilerStatusBuffer,
    ReconcilerTickReport,
    reconciler_status_buffer,
)
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    CategoryCRuntime,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── Helpers ─────────────────────────────────────────────────────────────────


def _report(
    *,
    ok: bool = True,
    jobs: int = 0,
    desired: int = 0,
    actions: list[Any] | None = None,
    error: str | None = None,
) -> ReconcilerTickReport:
    return ReconcilerTickReport(
        jobs_processed=jobs,
        desired_containers=desired,
        actions=list(actions or []),
        error=error,
    )


@dataclass
class _FakeAction:
    """Minimal stand-in for ActionRecord — only `.success` is read by record()."""

    success: bool = True


@dataclass
class _FakeDocker:
    """Records docker shell-outs; `ps` → empty, `run` → success."""

    calls: list[list[str]] = field(default_factory=list)

    def __call__(
        self, argv: list[str], *, cwd: Path | None = None, timeout: Any = None
    ) -> CompletedRun:
        self.calls.append(list(argv))
        sub = argv[1] if len(argv) > 1 else ''
        if sub == 'ps':
            return CompletedRun(0, stdout='')
        return CompletedRun(0)


def _runtime(tmp_path: Path) -> CategoryCRuntime:
    return CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
        ),
        docker_runner=_FakeDocker(),
    )


# ─── ReconcilerStatusBuffer ────────────────────────────────────────────────────


def test_buffer_keeps_only_last_capacity_oldest_first() -> None:
    buf = ReconcilerStatusBuffer(capacity=3)
    for i in range(5):
        buf.record(_report(jobs=i))
    snap = buf.snapshot()
    # Capacity cap: only the last 3 survive, in chronological (oldest-first)
    # order — so [-1] is the newest.
    assert [e['jobs_processed'] for e in snap] == [2, 3, 4]
    assert snap[-1]['jobs_processed'] == 4


def test_buffer_default_capacity_is_ten() -> None:
    buf = ReconcilerStatusBuffer()
    for i in range(15):
        buf.record(_report(jobs=i))
    snap = buf.snapshot()
    assert len(snap) == 10
    assert [e['jobs_processed'] for e in snap] == list(range(5, 15))


def test_buffer_summary_shape_is_compact_and_serialisable() -> None:
    buf = ReconcilerStatusBuffer()
    report = _report(
        ok=False,
        jobs=2,
        desired=3,
        actions=[_FakeAction(True), _FakeAction(False), _FakeAction(True)],
        error='RuntimeError: boom',
    )
    fixed = datetime(2026, 5, 28, 2, 6, 54, tzinfo=timezone.utc)
    buf.record(report, recorded_at=fixed)

    entry = buf.snapshot()[0]
    # Exactly the summary keys — no raw `actions` list, no per-user paths.
    assert set(entry) == {
        'recorded_at',
        'ok',
        'jobs_processed',
        'desired_containers',
        'actions_total',
        'actions_succeeded',
        'actions_failed',
        'error',
    }
    assert entry['recorded_at'] == '2026-05-28T02:06:54+00:00'
    assert entry['ok'] is False
    assert entry['jobs_processed'] == 2
    assert entry['desired_containers'] == 3
    assert entry['actions_total'] == 3
    assert entry['actions_succeeded'] == 2
    assert entry['actions_failed'] == 1
    assert entry['error'] == 'RuntimeError: boom'
    # JSON-serialisable end to end.
    import json

    assert json.loads(json.dumps(entry)) == entry


def test_buffer_clear_empties_it() -> None:
    buf = ReconcilerStatusBuffer()
    buf.record(_report())
    assert buf.snapshot()
    buf.clear()
    assert buf.snapshot() == []


def test_reconciler_status_buffer_is_a_process_singleton() -> None:
    assert reconciler_status_buffer() is reconciler_status_buffer()


def test_loop_records_one_summary_per_tick(tmp_path: Path) -> None:
    """`_reconciler_loop` feeds the process-wide buffer once per pass."""
    buf = reconciler_status_buffer()
    buf.clear()

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()

    async def _drive() -> list[dict]:
        task = asyncio.create_task(
            bgr._reconciler_loop(
                settings_dir=settings_dir,
                catalog_dir=catalog_dir,
                runtime=_runtime(tmp_path),
                queue_path=tmp_path / 'reconciler-queue.json',
                interval_seconds=0.0,
            )
        )
        try:
            for _ in range(5000):
                if len(buf.snapshot()) >= 3:
                    break
                await asyncio.sleep(0)
        finally:
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
        return buf.snapshot()

    recorded = asyncio.run(_drive())
    assert len(recorded) >= 3
    # Empty fixture → every tick is a clean no-op.
    for entry in recorded:
        assert entry['ok'] is True
        assert entry['jobs_processed'] == 0
        assert entry['desired_containers'] == 0
        assert entry['actions_total'] == 0
        assert entry['error'] is None
        assert 'recorded_at' in entry
    buf.clear()


# ─── GET /api/v1/admin/reconciler/status ───────────────────────────────────────


class _FakeUserAuth:
    def __init__(self, user_id: str | None) -> None:
        self._uid = user_id

    async def get_user_id(self) -> str | None:
        return self._uid


def _make_app() -> FastAPI:
    app = FastAPI()
    app.include_router(router_module.reconciler_router)
    return app


def _patch_user_auth(monkeypatch: pytest.MonkeyPatch, user_id: str | None) -> None:
    async def _fake_get_user_auth(request):  # type: ignore[no-untyped-def]
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(router_module, 'get_user_auth', _fake_get_user_auth)


@pytest.fixture(autouse=True)
def _clean_buffer() -> Any:
    """Isolate the process-wide buffer between endpoint tests."""
    reconciler_status_buffer().clear()
    yield
    reconciler_status_buffer().clear()


def test_admin_sees_recorded_ticks(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user_auth(monkeypatch, 'joseph-lewis')  # default admin
    buf = reconciler_status_buffer()
    buf.record(_report(jobs=1, desired=2))
    buf.record(_report(ok=False, error='X: y'))

    resp = TestClient(_make_app()).get('/api/v1/admin/reconciler/status')
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body['count'] == 2
    assert len(body['ticks']) == 2
    assert body['ticks'][0]['jobs_processed'] == 1
    assert body['ticks'][-1]['error'] == 'X: y'  # newest last


def test_admin_empty_buffer_returns_empty_list(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user_auth(monkeypatch, 'joseph-lewis')
    resp = TestClient(_make_app()).get('/api/v1/admin/reconciler/status')
    assert resp.status_code == 200, resp.text
    assert resp.json() == {'ticks': [], 'count': 0}


def test_non_admin_gets_403(monkeypatch: pytest.MonkeyPatch) -> None:
    # `github-99999` sanitises to itself, not in the default admin allowlist.
    _patch_user_auth(monkeypatch, 'github-99999')
    reconciler_status_buffer().record(_report())
    resp = TestClient(_make_app()).get('/api/v1/admin/reconciler/status')
    assert resp.status_code == 403, resp.text


def test_anonymous_gets_401(monkeypatch: pytest.MonkeyPatch) -> None:
    _patch_user_auth(monkeypatch, None)
    resp = TestClient(_make_app()).get('/api/v1/admin/reconciler/status')
    assert resp.status_code == 401, resp.text


def test_admin_allowlist_env_promotes_caller(monkeypatch: pytest.MonkeyPatch) -> None:
    """Re-uses the SAME OH_ADMIN_USER_SAFE_IDS allowlist as the catalog view."""
    monkeypatch.setenv('OH_ADMIN_USER_SAFE_IDS', 'joseph-lewis,github-99999')
    _patch_user_auth(monkeypatch, 'github-99999')
    reconciler_status_buffer().record(_report(jobs=7))
    resp = TestClient(_make_app()).get('/api/v1/admin/reconciler/status')
    assert resp.status_code == 200, resp.text
    assert resp.json()['ticks'][0]['jobs_processed'] == 7
