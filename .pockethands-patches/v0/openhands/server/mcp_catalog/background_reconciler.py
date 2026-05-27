"""Background per-user reconciler tick (T-MP-25, PRD §7.1 / AC-PU-1).

This module is the keystone that wires the dormant per-user pieces into ONE
periodic pass. Each tick does, in order:

  1. **Drain** the file-backed opt-in queue (`opt_in_queue.drain_queue`). The
     jobs are advisory wake hints — the reconcile itself is level-triggered
     off the per-user settings files, so draining only stops the queue file
     growing without bound; it never loses reconcile work.
  2. **Build desired state** (`per_user_desired_state.build_desired_state`) —
     the READ-ONLY scan of every user's settings × the catalog.
  3. **Apply** the category-C actions (`apply_category_c_actions`) for the
     `PerUserContainerEntry` items. After the 2026-05-27 A→C promotion every
     MCP is category C, so the legacy category-A/B/D action modules are
     deliberately NOT invoked here.
  4. Return a structured `ReconcilerTickReport` (jobs drained, desired count,
     the ordered `ActionRecord` list, and any top-level error).

**No-raise contract.** A periodic task on a 60s timer must NEVER let an
exception escape into the event loop — one bad tick (corrupt queue, docker
hiccup, malformed catalog YAML) must not crash the server. The entire body is
wrapped in `try/except Exception`: any unexpected error is logged with
`logger.exception` and captured on the report's `error` field instead of
propagating. This mirrors the no-raise contract of the underlying
`apply_category_c_actions` (RC3c) and `build_desired_state` (RC1).

T-MP-25 is the scaffold + happy-path unit test only. T-MP-26 spawns the
`while True: tick; sleep(60)` task and T-MP-27 wires it into `app.py` behind
the `OH_PER_USER_RECONCILER_ENABLED` kill-switch (default `0`).
"""
from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass, field
from pathlib import Path

from .opt_in_queue import drain_queue
from .per_user_category_c_actions import (
    ActionRecord,
    CategoryCRuntime,
    apply_category_c_actions,
    inspect_existing_state,
)
from .per_user_desired_state import PerUserContainerEntry, build_desired_state

logger = logging.getLogger(__name__)

__all__ = [
    'ReconcilerTickReport',
    'reconciler_tick',
]


@dataclass
class ReconcilerTickReport:
    """Structured outcome of one reconciler tick.

    `error` is `None` on a clean tick. It is set (and the actions list is
    whatever had been collected before the failure) when the top-level
    `try/except` caught an unexpected exception — e.g. a corrupt queue file.
    Individual category-C action failures do NOT populate `error`; they are
    captured as `success=False` records inside `actions` (the RC3c no-raise
    contract), so a single bad MCP never marks the whole tick as errored.
    """

    jobs_processed: int = 0
    desired_containers: int = 0
    actions: list[ActionRecord] = field(default_factory=list)
    error: str | None = None

    @property
    def ok(self) -> bool:
        """True iff the tick completed without a top-level exception."""
        return self.error is None

    def succeeded(self) -> list[ActionRecord]:
        return [a for a in self.actions if a.success]

    def failed(self) -> list[ActionRecord]:
        return [a for a in self.actions if not a.success]


def _tick_body(
    settings_dir: Path,
    catalog_dir: Path,
    runtime: CategoryCRuntime,
    queue_path: Path | None,
) -> ReconcilerTickReport:
    """Synchronous core of one tick. May raise — the caller wraps it.

    Runs off the event loop (the async entrypoint dispatches it via
    `asyncio.to_thread`) because `build_desired_state` / `inspect_existing_state`
    / `apply_category_c_actions` all do blocking file + subprocess I/O.
    """
    report = ReconcilerTickReport()

    # 1. Drain the advisory job queue (read-and-clear under one flock).
    jobs = drain_queue(queue_path)
    report.jobs_processed = len(jobs)

    # 2. Build the desired per-user state from settings × catalog.
    desired = build_desired_state(settings_dir=settings_dir, catalog_dir=catalog_dir)
    c_entries = [e for e in desired.entries if isinstance(e, PerUserContainerEntry)]
    report.desired_containers = len(c_entries)

    # 3. Apply category-C actions. inspect_existing_state + apply both honour
    #    the no-raise contract internally; failures land as success=False
    #    records inside the returned list.
    state = inspect_existing_state(docker_runner=runtime.docker_runner)
    report.actions = apply_category_c_actions(c_entries, state, runtime)

    return report


async def reconciler_tick(
    *,
    settings_dir: Path,
    catalog_dir: Path,
    runtime: CategoryCRuntime,
    queue_path: Path | None = None,
) -> ReconcilerTickReport:
    """Run ONE reconciler pass. Never raises — see module docstring.

    Args:
        settings_dir: dir of per-user `*.json` settings files.
        catalog_dir: dir of MCP catalog `*.yml` files.
        runtime: the category-C DI seam (docker runner, windows bridge, per-MCP
            configs, port allocators). Tests inject fakes here.
        queue_path: opt-in queue file. Defaults to `opt_in_queue.queue_path()`
            (env-overridable via `OH_RECONCILER_QUEUE_PATH`).

    Returns:
        A `ReconcilerTickReport`. On a clean pass `report.ok` is True and
        `report.error` is None. On an unexpected top-level failure (e.g. a
        corrupt queue file) `report.error` carries the exception string and the
        report is returned rather than raised.
    """
    report = ReconcilerTickReport()
    try:
        report = await asyncio.to_thread(
            _tick_body, settings_dir, catalog_dir, runtime, queue_path
        )
    except Exception as exc:  # noqa: BLE001 — 60s timer must never see a raise
        logger.exception('reconciler_tick failed: %s', exc)
        report.error = f'{type(exc).__name__}: {exc}'[:300]

    failed = report.failed()
    logger.info(
        'reconciler_tick_summary jobs_processed=%d desired_containers=%d '
        'actions=%d failed=%d error=%s',
        report.jobs_processed,
        report.desired_containers,
        len(report.actions),
        len(failed),
        report.error,
    )
    return report
