"""Unit tests for T-MP-25 — the background reconciler tick scaffold.

`reconciler_tick` composes the dormant per-user pieces into one pass:
    drain queue → build_desired_state → apply_category_c_actions → report.

The headline (happy-path) test stands up a one-user, one-MCP synthetic
fixture (user `alice` opted into Playwright, a category-C MCP) with a fake
docker runner, drops one job on the opt-in queue, runs a single tick, and
asserts the whole chain fired: the queue was drained, the desired-state scan
found one per-user container, and one `docker run` create action succeeded —
all with `report.ok` True.

Two guard tests pin the scaffold's core contract: an empty queue + empty
settings dir ticks cleanly with zero actions, and a CORRUPT queue file is
captured as `report.error` rather than raised (the 60s-timer no-raise
contract).

Most tick tests are driven with `asyncio.run(...)` so they need no
`pytest-asyncio` dependency. T-MP-28 adds one `@pytest.mark.asyncio` test
(`test_reconciler_ticks_three_times_under_one_second`) that uses pytest-asyncio
proper, per the PRD §7.1 directive. A fallback shim at the bottom of this file
rewires async tests through `asyncio.run` on hosts where `pytest-asyncio` is not
installed (the Mac dev host), so the suite stays green everywhere while still
honouring the marker on the container (where pytest-asyncio IS installed).
"""
from __future__ import annotations

import asyncio
import json
import time
from dataclasses import dataclass, field
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
import yaml

from openhands.server.mcp_catalog import background_reconciler as bgr
from openhands.server.mcp_catalog.background_reconciler import (
    ReconcilerTickReport,
    reconciler_tick,
)
from openhands.server.mcp_catalog.opt_in_queue import (
    JOB_PROVISION,
    enqueue_job,
)
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    ActionKind,
    CategoryCRuntime,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── Minimal fake docker runner (run/ps only — Playwright needs no bridge) ───


@dataclass
class FakeDocker:
    """Records every docker shell-out; answers per subcommand.

    `ps` returns no existing containers (cold boot); `run` succeeds.
    """

    calls: list[list[str]] = field(default_factory=list)
    run_returncode: int = 0
    ps_stdout: str = ''

    def __call__(
        self,
        argv: list[str],
        *,
        cwd: Path | None = None,
        timeout: Any = None,
    ) -> CompletedRun:
        self.calls.append(list(argv))
        sub = argv[1] if len(argv) > 1 else ''
        if sub == 'run':
            return CompletedRun(self.run_returncode)
        if sub == 'ps':
            return CompletedRun(0, stdout=self.ps_stdout)
        return CompletedRun(0)

    def runs(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'run']


# ─── Fixture helpers ─────────────────────────────────────────────────────────


def _write_catalog_yaml(catalog_dir: Path, name: str, category: str, rtype: str) -> None:
    body: dict[str, Any] = {
        'name': name,
        'image': f'pockethands-mcp-{name}:test',
        'port': 9000,
        'description': f'fixture entry for {name}',
        'isolation': {
            'category': category,
            'per_user_resource': {'type': rtype, 'template': '${user_safe_id}/'},
        },
    }
    (catalog_dir / f'{name}.yml').write_text(yaml.safe_dump(body))


def _write_settings_json(settings_dir: Path, user_safe_id: str, opt_ins: list[str]) -> None:
    (settings_dir / f'{user_safe_id}.json').write_text(json.dumps({
        'user_id': user_safe_id,
        'agent_settings': {
            'mcp_opt_ins': opt_ins,
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))


def _runtime(tmp_path: Path, docker: FakeDocker) -> CategoryCRuntime:
    return CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
        ),
        docker_runner=docker,
    )


# ─── Happy path ──────────────────────────────────────────────────────────────


def test_reconciler_tick_happy_path_provisions_one_container(tmp_path: Path) -> None:
    """One user opts into Playwright → one tick → one container created.

    Exercises the full chain: drain queue (1 job) → build_desired_state
    (1 per-user container) → apply_category_c_actions (1 `docker run`).
    """
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'playwright', 'C', 'container_per_user')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, 'alice', ['playwright'])

    queue_path = tmp_path / 'reconciler-queue.json'
    enqueue_job(JOB_PROVISION, 'alice', 'playwright', path=queue_path)

    docker = FakeDocker()
    report = asyncio.run(reconciler_tick(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=_runtime(tmp_path, docker),
        queue_path=queue_path,
    ))

    assert isinstance(report, ReconcilerTickReport)
    assert report.ok
    assert report.error is None
    # Queue was drained.
    assert report.jobs_processed == 1
    # build_desired_state found exactly one category-C container entry.
    assert report.desired_containers == 1
    # Exactly one create action, and it succeeded.
    assert len(report.actions) == 1
    create = report.actions[0]
    assert create.kind is ActionKind.CREATE_C_CONTAINER
    assert create.success
    assert create.container_name == 'oh-mcp-playwright-alice'
    assert create.port is not None and 6000 <= create.port <= 6099
    assert report.succeeded() == [create]
    assert report.failed() == []
    # The container was actually launched via `docker run`.
    assert len(docker.runs()) == 1

    # Queue is now empty — a second drain would process zero jobs.
    assert json.loads(queue_path.read_text())['jobs'] == []


# ─── Guard: empty inputs tick cleanly ────────────────────────────────────────


def test_reconciler_tick_empty_inputs_no_actions(tmp_path: Path) -> None:
    """Empty queue + empty settings dir → clean tick, zero actions."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    queue_path = tmp_path / 'reconciler-queue.json'  # missing == empty

    docker = FakeDocker()
    report = asyncio.run(reconciler_tick(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=_runtime(tmp_path, docker),
        queue_path=queue_path,
    ))

    assert report.ok
    assert report.jobs_processed == 0
    assert report.desired_containers == 0
    assert report.actions == []
    assert docker.runs() == []


# ─── Guard: corrupt queue is captured, never raised ──────────────────────────


def test_reconciler_tick_corrupt_queue_is_captured_not_raised(tmp_path: Path) -> None:
    """A corrupt queue file → report.error set, no exception escapes."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    queue_path = tmp_path / 'reconciler-queue.json'
    queue_path.write_text('{ this is not valid json')

    docker = FakeDocker()
    report = asyncio.run(reconciler_tick(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=_runtime(tmp_path, docker),
        queue_path=queue_path,
    ))

    assert not report.ok
    assert report.error is not None
    assert 'OptInQueueCorruptError' in report.error
    # No reconcile happened — the drain failed first.
    assert report.actions == []
    # Corrupt file is left intact, not wiped.
    assert queue_path.read_text() == '{ this is not valid json'


# ─── T-MP-28: three back-to-back ticks complete cleanly under one second ─────


@pytest.mark.asyncio
async def test_reconciler_ticks_three_times_under_one_second(tmp_path: Path) -> None:
    """Three back-to-back ticks over empty inputs finish clean in <1s (AC-PU-5).

    The 60s background loop runs `reconciler_tick` repeatedly; this pins that a
    burst of ticks against an empty queue + empty settings dir is fast and
    side-effect-free — every tick is `ok`, processes zero jobs, finds zero
    desired containers, takes zero actions, and launches zero `docker run`s.
    The whole burst must complete well under a second (the empty-input path is
    pure file-stat + an empty `docker ps` stub — no real I/O), guarding against
    a regression that makes an idle tick block or do work it shouldn't.

    This is the PRD's `pytest-asyncio` test (§7.1 / T-MP-28): it is an
    `async def` driven by the `@pytest.mark.asyncio` marker on the container,
    and by the asyncio-runner fallback shim (bottom of file) on the Mac.
    """
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    settings_dir = tmp_path / 'settings'  # created empty — no per-user JSON files
    settings_dir.mkdir()
    queue_path = tmp_path / 'reconciler-queue.json'  # missing == empty queue

    docker = FakeDocker()
    runtime = _runtime(tmp_path, docker)

    start = time.perf_counter()
    reports = []
    for _ in range(3):
        reports.append(await reconciler_tick(
            settings_dir=settings_dir,
            catalog_dir=catalog_dir,
            runtime=runtime,
            queue_path=queue_path,
        ))
    elapsed = time.perf_counter() - start

    # Three clean, no-op ticks.
    assert len(reports) == 3
    for report in reports:
        assert report.ok
        assert report.error is None
        assert report.jobs_processed == 0
        assert report.desired_containers == 0
        assert report.actions == []
    # Nothing was ever launched across the whole burst.
    assert docker.runs() == []
    # The whole three-tick burst is fast.
    assert elapsed < 1.0, f'three ticks took {elapsed:.3f}s, expected <1s'


# ─── T-MP-26: start/stop lifecycle hooks ─────────────────────────────────────


class _FakeApp:
    """Minimal FastAPI stand-in: collects `on_event` handlers + has `.state`.

    `start_/stop_background_reconciler` only touch `app.on_event(...)` and
    `app.state`, so this is enough to drive the lifecycle without importing or
    standing up a real FastAPI app.
    """

    def __init__(self) -> None:
        self.state = SimpleNamespace()
        self._handlers: dict[str, list[Any]] = {'startup': [], 'shutdown': []}

    def on_event(self, event: str) -> Any:
        def _register(fn: Any) -> Any:
            self._handlers[event].append(fn)
            return fn

        return _register

    async def fire(self, event: str) -> None:
        for fn in self._handlers[event]:
            await fn()


def test_start_then_stop_spawns_and_cancels_loop(tmp_path: Path, monkeypatch: Any) -> None:
    """Startup hook spawns a ticking loop; shutdown hook cancels + clears it."""
    ticks = 0

    async def _counting_tick(**_kwargs: Any) -> ReconcilerTickReport:
        nonlocal ticks
        ticks += 1
        return ReconcilerTickReport()

    monkeypatch.setattr(bgr, 'reconciler_tick', _counting_tick)

    app = _FakeApp()
    bgr.start_background_reconciler(
        app,
        settings_dir=tmp_path,
        catalog_dir=tmp_path,
        runtime=_runtime(tmp_path, FakeDocker()),
        queue_path=tmp_path / 'reconciler-queue.json',
        interval_seconds=0.001,
    )
    bgr.stop_background_reconciler(app)

    async def _drive() -> None:
        await app.fire('startup')
        task = getattr(app.state, bgr._RECONCILER_TASK_KEY)
        assert task is not None and not task.done()
        # Let the loop tick a few times at the tiny interval.
        await asyncio.sleep(0.05)
        await app.fire('shutdown')
        # Shutdown awaited the cancellation → task finished + slot cleared.
        assert task.done()
        assert getattr(app.state, bgr._RECONCILER_TASK_KEY) is None

    asyncio.run(_drive())
    assert ticks >= 1


def test_stop_is_noop_when_nothing_spawned() -> None:
    """A shutdown hook with no spawned task must not raise."""
    app = _FakeApp()
    bgr.stop_background_reconciler(app)
    asyncio.run(app.fire('shutdown'))  # no task on app.state → clean no-op


def test_resolvers_honour_env(monkeypatch: Any) -> None:
    """Dir resolvers read the same env vars the catalog + opt-in routers use."""
    monkeypatch.setenv('OH_USER_SETTINGS_DIR', '/custom/settings')
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', '/custom/catalog')
    assert bgr._resolve_settings_dir() == Path('/custom/settings')
    assert bgr._resolve_catalog_dir() == Path('/custom/catalog')

    # With every settings-dir env var cleared, the resolver returns the default.
    monkeypatch.delenv('OH_USER_SETTINGS_DIR')
    monkeypatch.delenv('OH_MCP_CATALOG_REPO_PATH')
    monkeypatch.delenv('OPENHANDS_USERS_DIR', raising=False)
    monkeypatch.delenv('FILE_STORE_PATH', raising=False)
    assert bgr._resolve_settings_dir() == bgr._DEFAULT_SETTINGS_DIR
    assert bgr._resolve_catalog_dir() == bgr._DEFAULT_CATALOG_DIR


def test_resolve_settings_dir_precedence(monkeypatch: Any) -> None:
    """Settings-dir precedence (AC-3 / PRD §3.2(b)): OH_USER_SETTINGS_DIR >
    OPENHANDS_USERS_DIR > FILE_STORE_PATH/users > default."""
    # Start from a clean slate so nothing leaks from the host env.
    for var in (
        'OH_USER_SETTINGS_DIR',
        'OPENHANDS_USERS_DIR',
        'FILE_STORE_PATH',
    ):
        monkeypatch.delenv(var, raising=False)

    # 4. Nothing set → final fallback.
    assert bgr._resolve_settings_dir() == bgr._DEFAULT_SETTINGS_DIR

    # 3. FILE_STORE_PATH set → <FILE_STORE_PATH>/users.
    monkeypatch.setenv('FILE_STORE_PATH', '/file/store')
    assert bgr._resolve_settings_dir() == Path('/file/store/users')

    # 2. OPENHANDS_USERS_DIR outranks FILE_STORE_PATH/users. Use a DISTINCT path
    #    so this assertion fails if rung 3 were ever preferred over rung 2.
    monkeypatch.setenv('OPENHANDS_USERS_DIR', '/.openhands/users')
    assert bgr._resolve_settings_dir() == Path('/.openhands/users')

    # 1. OH_USER_SETTINGS_DIR outranks everything (distinct from rungs 2 and 3).
    monkeypatch.setenv('OH_USER_SETTINGS_DIR', '/explicit/override')
    assert bgr._resolve_settings_dir() == Path('/explicit/override')

    # Empty-string env vars are treated as unset (fall through to next rung →
    # OPENHANDS_USERS_DIR, NOT FILE_STORE_PATH/users).
    monkeypatch.setenv('OH_USER_SETTINGS_DIR', '')
    assert bgr._resolve_settings_dir() == Path('/.openhands/users')


# ─── Asyncio runner fallback (T-MP-28) ───────────────────────────────────────
#
# The `@pytest.mark.asyncio` test above runs natively where `pytest-asyncio` is
# installed (the container). On hosts WITHOUT it (the Mac dev host) the marker
# is silently ignored and pytest would try to collect the coroutine as a sync
# test, raising a `RuntimeWarning` and failing. The shim below detects that case
# at collection time and rewires each async `test_*` to run via `asyncio.run`
# inside a sync wrapper — so the suite passes everywhere while behaving
# identically on the container (where the marker takes precedence). Mirrors the
# established pattern in tests/gitlab_oauth/test_upstream_gitlab_service_reads_token.py.


def _wrap_async_tests_if_needed() -> None:
    try:
        import pytest_asyncio  # noqa: F401
    except ImportError:
        pass
    else:
        return

    import functools
    import inspect

    module = globals()
    for name, fn in list(module.items()):
        if not name.startswith('test_'):
            continue
        if not inspect.iscoroutinefunction(fn):
            continue

        @functools.wraps(fn)
        def sync_wrapper(*args: Any, __orig=fn, **kwargs: Any) -> None:
            asyncio.run(__orig(*args, **kwargs))

        module[name] = sync_wrapper


_wrap_async_tests_if_needed()
