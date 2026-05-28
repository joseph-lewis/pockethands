"""Unit tests for T-MP-39 — reconciler tick metrics.

`reconciler_metrics.ReconcilerMetrics` records three metrics per tick:
  * `per_user_resources_provisioned_total{category}` — successful creates.
  * `reconciler_tick_errors_total` — ticks with a top-level error.
  * `reconciler_tick_duration_seconds` — per-tick wall-clock histogram.

The deploy image has no Prometheus exporter today, so the live (and locally
testable) backend is the structured-JSON log; these tests pin the JSON backend
via `force_json=True` and assert on `snapshot()` + the emitted log line. The
Prometheus branch is environment-dependent (`prometheus_client` is absent on the
dev host), so it is `# pragma: no cover` in the module and not unit-tested here.

The final test wires the recorder into the REAL `reconciler_tick` over a
one-user Playwright fixture (mirroring `test_background_reconciler.py`) to prove
the metric actually fires from production code, not just a direct call.
"""
from __future__ import annotations

import asyncio
import json
import logging
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest
import yaml

from openhands.server.mcp_catalog.background_reconciler import (
    ReconcilerTickReport,
    reconciler_tick,
)
from openhands.server.mcp_catalog.opt_in_queue import JOB_PROVISION, enqueue_job
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    ActionKind,
    ActionRecord,
    CategoryCRuntime,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun
from openhands.server.mcp_catalog.reconciler_metrics import (
    METRIC_PROVISIONED_TOTAL,
    METRIC_TICK_DURATION_SECONDS,
    METRIC_TICK_ERRORS_TOTAL,
    ReconcilerMetrics,
    reconciler_metrics,
)

pytestmark = pytest.mark.integration


# ─── Report builders ─────────────────────────────────────────────────────────


def _create(success: bool = True, mcp: str = 'playwright', user: str = 'alice') -> ActionRecord:
    return ActionRecord(
        kind=ActionKind.CREATE_C_CONTAINER,
        mcp_name=mcp,
        user_safe_id=user,
        container_name=f'oh-mcp-{mcp}-{user}',
        success=success,
    )


def _remove(mcp: str = 'playwright', user: str = 'alice') -> ActionRecord:
    return ActionRecord(
        kind=ActionKind.REMOVE_C_CONTAINER,
        mcp_name=mcp,
        user_safe_id=user,
        container_name=f'oh-mcp-{mcp}-{user}',
        success=True,
    )


# ─── provisioned_total counts ONLY successful creates, under category C ──────


def test_provisioned_total_counts_only_successful_creates() -> None:
    metrics = ReconcilerMetrics(force_json=True)
    report = ReconcilerTickReport(
        actions=[
            _create(success=True, mcp='playwright'),
            _create(success=True, mcp='sentinel'),
            _create(success=False, mcp='marionette'),  # failed → not counted
            _remove(mcp='obsidian'),                    # remove → not counted
        ]
    )

    metrics.record_tick(report, 0.5)

    snap = metrics.snapshot()
    assert snap['backend'] == 'json'
    # Two successful creates, both category C (the A→C-promotion invariant).
    assert snap[METRIC_PROVISIONED_TOTAL] == {'C': 2}
    assert snap[METRIC_TICK_ERRORS_TOTAL] == 0


def test_provisioned_total_accumulates_across_ticks() -> None:
    metrics = ReconcilerMetrics(force_json=True)
    metrics.record_tick(ReconcilerTickReport(actions=[_create()]), 0.1)
    metrics.record_tick(ReconcilerTickReport(actions=[_create(), _create(mcp='dbmcp')]), 0.1)

    assert metrics.snapshot()[METRIC_PROVISIONED_TOTAL] == {'C': 3}
    assert metrics.snapshot()['reconciler_tick_count'] == 2


def test_idle_tick_adds_no_provisioned_series() -> None:
    """A tick with zero creates must not introduce a 'C': 0 series."""
    metrics = ReconcilerMetrics(force_json=True)
    metrics.record_tick(ReconcilerTickReport(), 0.0)
    assert metrics.snapshot()[METRIC_PROVISIONED_TOTAL] == {}


# ─── tick_errors_total increments ONLY on a top-level error ──────────────────


def test_tick_errors_increment_only_on_top_level_error() -> None:
    metrics = ReconcilerMetrics(force_json=True)

    # Clean tick — no error.
    metrics.record_tick(ReconcilerTickReport(), 0.1)
    assert metrics.snapshot()[METRIC_TICK_ERRORS_TOTAL] == 0

    # A per-action failure is NOT a tick error.
    metrics.record_tick(ReconcilerTickReport(actions=[_create(success=False)]), 0.1)
    assert metrics.snapshot()[METRIC_TICK_ERRORS_TOTAL] == 0

    # A top-level error IS counted.
    metrics.record_tick(ReconcilerTickReport(error='OptInQueueCorruptError: boom'), 0.1)
    assert metrics.snapshot()[METRIC_TICK_ERRORS_TOTAL] == 1


# ─── duration is summed; negatives are clamped to 0 ──────────────────────────


def test_duration_summed_and_clamped() -> None:
    metrics = ReconcilerMetrics(force_json=True)
    metrics.record_tick(ReconcilerTickReport(), 0.25)
    metrics.record_tick(ReconcilerTickReport(), 0.75)
    metrics.record_tick(ReconcilerTickReport(), -3.0)  # impossible clock skew → 0

    snap = metrics.snapshot()
    assert snap['reconciler_tick_count'] == 3
    assert snap['reconciler_tick_duration_seconds_sum'] == pytest.approx(1.0)


# ─── JSON-log backend emits one parseable line per tick ──────────────────────


def test_json_backend_emits_structured_log_line(caplog: pytest.LogCaptureFixture) -> None:
    metrics = ReconcilerMetrics(force_json=True)
    report = ReconcilerTickReport(actions=[_create(), _create(mcp='obsidian')])

    with caplog.at_level(logging.INFO, logger='openhands.server.mcp_catalog.reconciler_metrics'):
        metrics.record_tick(report, 0.123456789)

    lines = [r.getMessage() for r in caplog.records if r.getMessage().startswith('reconciler_metrics ')]
    assert len(lines) == 1
    payload = json.loads(lines[0][len('reconciler_metrics '):])
    assert payload['metric'] == 'reconciler_tick'
    assert payload['ok'] is True
    assert payload['provisioned_this_tick'] == {'C': 2}
    assert payload[METRIC_PROVISIONED_TOTAL] == {'C': 2}
    assert payload[METRIC_TICK_ERRORS_TOTAL] == 0
    # Duration is rounded to microseconds in the log.
    assert payload[METRIC_TICK_DURATION_SECONDS] == pytest.approx(0.123457, abs=1e-6)


# ─── record_tick never raises, even on malformed input ───────────────────────


def test_record_tick_never_raises_on_bad_report() -> None:
    metrics = ReconcilerMetrics(force_json=True)

    class _Bad:
        # Accessing `.actions` raises — record_tick must swallow it.
        @property
        def actions(self) -> Any:
            raise RuntimeError('boom')

    # Must not propagate.
    metrics.record_tick(_Bad(), 0.1)  # type: ignore[arg-type]
    # The failed record left the mirror untouched (nothing was recorded).
    assert metrics.snapshot()['reconciler_tick_count'] == 0


def test_reset_clears_in_process_mirror() -> None:
    metrics = ReconcilerMetrics(force_json=True)
    metrics.record_tick(ReconcilerTickReport(actions=[_create()], error='x'), 0.5)
    metrics.reset()
    snap = metrics.snapshot()
    assert snap[METRIC_PROVISIONED_TOTAL] == {}
    assert snap[METRIC_TICK_ERRORS_TOTAL] == 0
    assert snap['reconciler_tick_count'] == 0
    assert snap['reconciler_tick_duration_seconds_sum'] == 0.0


# ─── end-to-end: the real reconciler_tick feeds the process singleton ────────


@dataclass
class FakeDocker:
    """Records docker shell-outs; cold-boot `ps`, succeeding `run`."""

    calls: list[list[str]] = field(default_factory=list)

    def __call__(self, argv: list[str], *, cwd: Path | None = None, timeout: Any = None) -> CompletedRun:
        self.calls.append(list(argv))
        sub = argv[1] if len(argv) > 1 else ''
        if sub == 'ps':
            return CompletedRun(0, stdout='')
        return CompletedRun(0)


def _runtime(tmp_path: Path, docker: FakeDocker) -> CategoryCRuntime:
    return CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
        ),
        docker_runner=docker,
    )


def test_reconciler_tick_records_into_process_singleton(tmp_path: Path) -> None:
    """A real tick that provisions one container bumps the singleton metrics."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    (catalog_dir / 'playwright.yml').write_text(
        yaml.safe_dump(
            {
                'name': 'playwright',
                'image': 'pockethands-mcp-playwright:test',
                'port': 9000,
                'description': 'fixture',
                'isolation': {
                    'category': 'C',
                    'per_user_resource': {'type': 'container_per_user', 'template': '${user_safe_id}/'},
                },
            }
        )
    )
    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    (settings_dir / 'alice.json').write_text(
        json.dumps(
            {
                'user_id': 'alice',
                'agent_settings': {'mcp_opt_ins': ['playwright'], 'mcp_resources': {}, 'mcp_opt_in_history': []},
            }
        )
    )
    queue_path = tmp_path / 'reconciler-queue.json'
    enqueue_job(JOB_PROVISION, 'alice', 'playwright', path=queue_path)

    metrics = reconciler_metrics()
    metrics.reset()  # isolate from any prior tick in the process

    report = asyncio.run(
        reconciler_tick(
            settings_dir=settings_dir,
            catalog_dir=catalog_dir,
            runtime=_runtime(tmp_path, FakeDocker()),
            queue_path=queue_path,
        )
    )

    assert report.ok
    snap = metrics.snapshot()
    assert snap[METRIC_PROVISIONED_TOTAL] == {'C': 1}
    assert snap[METRIC_TICK_ERRORS_TOTAL] == 0
    assert snap['reconciler_tick_count'] == 1
    assert snap['reconciler_tick_duration_seconds_sum'] >= 0.0

    metrics.reset()  # leave the singleton clean for any later test in the run
