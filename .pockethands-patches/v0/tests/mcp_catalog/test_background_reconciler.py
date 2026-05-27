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

The tick is `async`; we drive it with `asyncio.run(...)` so the suite needs no
`pytest-asyncio` dependency (T-MP-28 introduces that for the 3-tick test).
"""
from __future__ import annotations

import asyncio
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest
import yaml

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
