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

T-MP-25 was the scaffold + happy-path unit test for `reconciler_tick`. T-MP-26
(this iter) adds `start_background_reconciler` / `stop_background_reconciler`:
the startup hook spawns a `while True: tick; sleep(60)` asyncio task and the
shutdown hook cancels it. T-MP-27 wires `start_background_reconciler(app)` into
`app.py` behind the `OH_PER_USER_RECONCILER_ENABLED` kill-switch (default `0`).
"""
from __future__ import annotations

import asyncio
import contextlib
import logging
import os
import threading
import time
from collections import deque
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import TYPE_CHECKING

from .opt_in_queue import drain_queue
from .per_user_category_c_actions import (
    ActionRecord,
    CategoryCRuntime,
    apply_category_c_actions,
    default_category_c_configs,
    inspect_existing_state,
)
from .per_user_desired_state import PerUserContainerEntry, build_desired_state
from .reconciler_metrics import reconciler_metrics

if TYPE_CHECKING:  # pragma: no cover - typing only, avoids a hard FastAPI import
    from fastapi import FastAPI

logger = logging.getLogger(__name__)

# Default cadence of the background loop (PRD §7.1 / AC-PU-1: every 60s).
DEFAULT_RECONCILER_INTERVAL_SECONDS = 60.0

# `app.state` attribute the running loop task is stashed under, so the shutdown
# hook can find and cancel exactly the task the startup hook spawned.
_RECONCILER_TASK_KEY = 'oh_per_user_reconciler_task'

# How many recent tick summaries the in-memory status ring buffer keeps
# (T-MP-38, PRD §7.4: "the last 10 tick reports"). The admin
# `GET /api/v1/admin/reconciler/status` endpoint reads this buffer.
_STATUS_RING_CAPACITY = 10

# Env vars + defaults MIRROR the catalog router (`OH_MCP_CATALOG_REPO_PATH`) and
# the opt-in router (`OH_USER_SETTINGS_DIR`) so the background loop reconciles
# the SAME dirs the HTTP API reads/writes. Kept as local constants (not imported
# from those routers) to avoid importing their heavy FastAPI deps into a module
# that must stay unit-testable without a running app.
_SETTINGS_DIR_ENV = 'OH_USER_SETTINGS_DIR'
# Secondary resolvers (PRD §3.2(b)): when the explicit override is unset, fall
# back to the deployment's per-user dir so the reconciler is correct-by-default
# without anyone remembering to set OH_USER_SETTINGS_DIR. Prod exports
# OPENHANDS_USERS_DIR=/.openhands/users and FILE_STORE_PATH=/.openhands.
_USERS_DIR_ENV = 'OPENHANDS_USERS_DIR'
_FILE_STORE_PATH_ENV = 'FILE_STORE_PATH'
_DEFAULT_SETTINGS_DIR = Path('/data/openhands/settings')
_CATALOG_DIR_ENV = 'OH_MCP_CATALOG_REPO_PATH'
_DEFAULT_CATALOG_DIR = Path('/workspace/pockethands/mcp-catalog')

__all__ = [
    'DEFAULT_RECONCILER_INTERVAL_SECONDS',
    'ReconcilerStatusBuffer',
    'ReconcilerTickReport',
    'reconciler_status_buffer',
    'reconciler_tick',
    'start_background_reconciler',
    'stop_background_reconciler',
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


class ReconcilerStatusBuffer:
    """Bounded in-memory ring buffer of the most recent reconciler ticks.

    Backs the admin `GET /api/v1/admin/reconciler/status` endpoint (T-MP-38,
    PRD §7.4) so Joseph can see what the background loop has been doing without
    grepping logs. Holds at most `capacity` (default 10) **summaries** — not the
    full `ReconcilerTickReport` (which carries unbounded `ActionRecord` lists);
    only the counts + a UTC timestamp are kept, so the buffer is small, JSON-
    serialisable, and free of any per-user secret/path detail.

    In-memory only: a process restart starts it empty (the PRD calls this out —
    it is a live-debugging aid, not durable history). Thread-safe because
    `reconciler_tick` runs its body off the event loop via `asyncio.to_thread`;
    the lock keeps `record` (called from the loop coroutine) and `snapshot`
    (called from a request handler) from racing on the deque.
    """

    def __init__(self, capacity: int = _STATUS_RING_CAPACITY) -> None:
        self._records: deque[dict] = deque(maxlen=capacity)
        self._lock = threading.Lock()

    def record(
        self,
        report: 'ReconcilerTickReport',
        *,
        recorded_at: datetime | None = None,
    ) -> None:
        """Append a compact summary of one tick. Never raises.

        `recorded_at` is injectable for deterministic tests; production passes
        nothing and the current UTC time is stamped.
        """
        ts = (recorded_at or datetime.now(timezone.utc)).astimezone(timezone.utc)
        entry = {
            'recorded_at': ts.isoformat(),
            'ok': report.ok,
            'jobs_processed': report.jobs_processed,
            'desired_containers': report.desired_containers,
            'actions_total': len(report.actions),
            'actions_succeeded': len(report.succeeded()),
            'actions_failed': len(report.failed()),
            'error': report.error,
        }
        with self._lock:
            self._records.append(entry)

    def snapshot(self) -> list[dict]:
        """Recorded tick summaries, oldest first (so `[-1]` is the newest)."""
        with self._lock:
            return list(self._records)

    def clear(self) -> None:
        """Drop all recorded ticks (used by tests for isolation)."""
        with self._lock:
            self._records.clear()


# Process-wide singleton the loop records into and the status endpoint reads.
_STATUS_BUFFER = ReconcilerStatusBuffer()


def reconciler_status_buffer() -> ReconcilerStatusBuffer:
    """Return the process-wide reconciler status ring buffer (T-MP-38)."""
    return _STATUS_BUFFER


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
    start = time.perf_counter()
    try:
        report = await asyncio.to_thread(
            _tick_body, settings_dir, catalog_dir, runtime, queue_path
        )
    except Exception as exc:  # noqa: BLE001 — 60s timer must never see a raise
        logger.exception('reconciler_tick failed: %s', exc)
        report.error = f'{type(exc).__name__}: {exc}'[:300]
    elapsed = time.perf_counter() - start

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
    # Feed the tick metrics (T-MP-39). record_tick honours its own no-raise
    # contract; the extra suppress guards the singleton accessor itself so a
    # metrics fault can never break the 60s loop.
    with contextlib.suppress(Exception):
        reconciler_metrics().record_tick(report, elapsed)
    return report


# ─── T-MP-26: the periodic loop + FastAPI lifecycle hooks ─────────────────────


def _resolve_settings_dir() -> Path:
    """Per-user settings dir, resolved by precedence (PRD §3.2(b)).

    First set (non-empty) wins:
      1. ``OH_USER_SETTINGS_DIR`` — explicit override (matches the opt-in router).
      2. ``OPENHANDS_USERS_DIR`` — the deployment's per-user dir (prod sets this
         to ``/.openhands/users``), making the reconciler correct-by-default
         without an extra env var.
      3. ``FILE_STORE_PATH`` + ``/users`` — derived from the file-store root.
      4. ``_DEFAULT_SETTINGS_DIR`` (``/data/openhands/settings``) — final fallback.
    """
    explicit = os.environ.get(_SETTINGS_DIR_ENV)
    if explicit:
        return Path(explicit)
    users_dir = os.environ.get(_USERS_DIR_ENV)
    if users_dir:
        return Path(users_dir)
    file_store = os.environ.get(_FILE_STORE_PATH_ENV)
    if file_store:
        return Path(file_store) / 'users'
    return _DEFAULT_SETTINGS_DIR


def _resolve_catalog_dir() -> Path:
    """Catalog YAML dir, env-overridable via `OH_MCP_CATALOG_REPO_PATH`."""
    return Path(os.environ.get(_CATALOG_DIR_ENV, str(_DEFAULT_CATALOG_DIR)))


def _default_runtime() -> CategoryCRuntime:
    """The production category-C runtime: real docker runner + default configs.

    `CategoryCRuntime`/`default_category_c_configs` already carry production
    defaults (the real `docker` shell-out runner, a no-op Windows bridge, the
    `/data/{playwright,marionette}` data roots), so this is just the explicit
    construction the startup hook uses when no runtime is injected by a test.
    """
    return CategoryCRuntime(mcp_configs=default_category_c_configs())


async def _reconciler_loop(
    *,
    settings_dir: Path,
    catalog_dir: Path,
    runtime: CategoryCRuntime,
    queue_path: Path | None,
    interval_seconds: float,
) -> None:
    """Run `reconciler_tick` forever, sleeping `interval_seconds` between passes.

    `reconciler_tick` honours its own no-raise contract, so the only way this
    loop terminates is cancellation by `stop_background_reconciler` at shutdown.
    We let `CancelledError` propagate (after logging) so the awaiting canceller
    observes a clean finish.
    """
    logger.info(
        'background reconciler loop starting interval=%ss settings_dir=%s '
        'catalog_dir=%s',
        interval_seconds,
        settings_dir,
        catalog_dir,
    )
    try:
        while True:
            report = await reconciler_tick(
                settings_dir=settings_dir,
                catalog_dir=catalog_dir,
                runtime=runtime,
                queue_path=queue_path,
            )
            # Feed the in-memory status ring buffer (T-MP-38). Recording must
            # never break the loop, so any unexpected failure here is swallowed
            # — the buffer is a debugging aid, not load-bearing.
            with contextlib.suppress(Exception):
                _STATUS_BUFFER.record(report)
            await asyncio.sleep(interval_seconds)
    except asyncio.CancelledError:
        logger.info('background reconciler loop cancelled — exiting')
        raise


def start_background_reconciler(
    app: 'FastAPI',
    *,
    settings_dir: Path | None = None,
    catalog_dir: Path | None = None,
    runtime: CategoryCRuntime | None = None,
    queue_path: Path | None = None,
    interval_seconds: float = DEFAULT_RECONCILER_INTERVAL_SECONDS,
) -> None:
    """Register a startup hook that spawns the periodic reconciler loop.

    On `app.on_event("startup")` an asyncio task running
    `while True: await reconciler_tick(...); await asyncio.sleep(interval)` is
    created and stashed on `app.state.<_RECONCILER_TASK_KEY>` so
    `stop_background_reconciler` can cancel exactly that task at shutdown.

    Every tick input defaults to its production env-resolved value (the SAME
    dirs the catalog + opt-in routers use) but is injectable so tests can drive
    the loop against a synthetic fixture with a tiny `interval_seconds`. The
    `OH_PER_USER_RECONCILER_ENABLED` kill-switch lives in the `app.py` caller
    (T-MP-27), not here — this function unconditionally registers the hook.
    """

    @app.on_event('startup')
    async def _spawn_reconciler() -> None:
        resolved_settings = settings_dir if settings_dir is not None else _resolve_settings_dir()
        resolved_catalog = catalog_dir if catalog_dir is not None else _resolve_catalog_dir()
        resolved_runtime = runtime if runtime is not None else _default_runtime()
        task = asyncio.create_task(
            _reconciler_loop(
                settings_dir=resolved_settings,
                catalog_dir=resolved_catalog,
                runtime=resolved_runtime,
                queue_path=queue_path,
                interval_seconds=interval_seconds,
            ),
            name='oh-per-user-reconciler',
        )
        setattr(app.state, _RECONCILER_TASK_KEY, task)
        logger.info('background reconciler task spawned (name=%s)', task.get_name())


def stop_background_reconciler(app: 'FastAPI') -> None:
    """Register a shutdown hook that cancels the reconciler loop task.

    Idempotent: if no task was ever spawned (or it already stopped) the hook is
    a no-op. After cancelling it awaits the task — swallowing the expected
    `CancelledError` — so shutdown blocks until the loop has actually unwound,
    then clears the `app.state` slot.
    """

    @app.on_event('shutdown')
    async def _cancel_reconciler() -> None:
        task = getattr(app.state, _RECONCILER_TASK_KEY, None)
        if task is None:
            return
        task.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await task
        setattr(app.state, _RECONCILER_TASK_KEY, None)
        logger.info('background reconciler task cancelled')
