"""Idle agent-server sandbox reaper (PRD §7.2 — multi-user scaling blocker).

OpenHands pauses idle agent-server sandboxes (Docker ``pause``) but NEVER
removes them, so paused/exited ``oh-agent-server-*`` containers accumulate for
days — the defect that let 40 stale containers pile up and exhaust host memory
(PRD §2.1: 557 MiB free of 30 GiB before a manual cleanup recovered 19 GiB).
Without a reaper, multi-user is not safe (≈0.5–1 GiB per container → a ~20–30
ACTIVE-sandbox ceiling on a 30 GiB host). This module adds the missing reaper:
a periodic background task that ``docker rm -f``s agent-server containers that
have been continuously NON-running (paused / exited / created / dead) for
longer than a configurable idle window.

Safety:
  * A container is reaped ONLY after THIS process has observed it continuously
    non-running for >= the idle threshold (an in-memory first-seen-idle clock).
    A ``running`` container is NEVER a reap candidate and immediately clears any
    idle clock it had — an actively-serving sandbox is never touched. Across a
    server restart the clock resets, which is deliberately conservative: a
    paused container gets a fresh full idle window rather than being reaped on
    the first post-restart tick.
  * No-raise contract: a periodic task on a timer must never let an exception
    escape into the event loop — one bad tick (docker hiccup, daemon restart)
    must not crash the server. Every tick body is wrapped; docker errors are
    captured on the report and logged, never propagated. This mirrors the
    no-raise contract of the per-user background reconciler.
  * DARK BY DEFAULT: the ``app.py`` caller is gated on the
    ``OH_SANDBOX_REAPER_ENABLED`` kill-switch (default ``"0"``); this module
    spawns no task and removes no container until the deploy flips it to ``"1"``
    — exactly like the ``OH_PER_USER_RECONCILER_ENABLED`` /
    ``OH_MEMPALACE_AUTOMINE_ENABLED`` background loops.

Configuration (all optional, env-resolved):
  * ``OH_SANDBOX_REAPER_ENABLED``          kill-switch, default ``"0"`` (off).
  * ``OH_SANDBOX_REAPER_IDLE_SECONDS``     idle window before reap, default 1800.
  * ``OH_SANDBOX_REAPER_INTERVAL_SECONDS`` sweep period, default 300.
"""

from __future__ import annotations

import asyncio
import logging
import os
import time
from dataclasses import dataclass, field

from openhands.app_server.sandbox.docker_sandbox_spec_service import (
    get_docker_client,
)

_logger = logging.getLogger(__name__)

# Matches DockerSandboxService.container_name_prefix — the reaper scopes itself
# to agent-server sandboxes ONLY and never touches any other container.
CONTAINER_NAME_PREFIX = 'oh-agent-server-'

DEFAULT_REAPER_IDLE_SECONDS = 1800.0  # 30 min
DEFAULT_REAPER_INTERVAL_SECONDS = 300.0  # 5 min sweep

ENABLED_ENV = 'OH_SANDBOX_REAPER_ENABLED'
IDLE_ENV = 'OH_SANDBOX_REAPER_IDLE_SECONDS'
INTERVAL_ENV = 'OH_SANDBOX_REAPER_INTERVAL_SECONDS'

# Stashed on app.state so a shutdown hook can cancel exactly this task.
REAPER_TASK_KEY = '_oh_idle_sandbox_reaper_task'

# Docker statuses that mean "not actively serving" → reap-eligible after the
# idle window. Anything else (notably 'running' and 'restarting') is treated as
# live and is never reaped.
NON_RUNNING_STATUSES = frozenset(
    {'paused', 'exited', 'created', 'dead', 'removing'}
)


def _resolve_positive_float_env(name: str, default: float) -> float:
    raw = os.getenv(name)
    if not raw:
        return default
    try:
        value = float(raw)
    except (TypeError, ValueError):
        _logger.warning(
            'idle sandbox reaper: invalid %s=%r, using default %s',
            name,
            raw,
            default,
        )
        return default
    if value <= 0:
        _logger.warning(
            'idle sandbox reaper: non-positive %s=%r, using default %s',
            name,
            raw,
            default,
        )
        return default
    return value


def resolve_idle_seconds() -> float:
    return _resolve_positive_float_env(IDLE_ENV, DEFAULT_REAPER_IDLE_SECONDS)


def resolve_interval_seconds() -> float:
    return _resolve_positive_float_env(
        INTERVAL_ENV, DEFAULT_REAPER_INTERVAL_SECONDS
    )


@dataclass
class ReaperTickReport:
    """Structured result of one reaper pass (for logging + tests)."""

    scanned: int = 0  # agent-server containers seen this tick
    idle_pending: int = 0  # non-running but not yet past the idle window
    reaped: list[str] = field(default_factory=list)  # names removed this tick
    errors: list[str] = field(default_factory=list)  # per-container failures
    error: str | None = None  # top-level failure (e.g. containers.list raised)


def reap_idle_sandboxes(
    docker_client,
    *,
    idle_seconds: float,
    now: float,
    first_seen: dict,
) -> ReaperTickReport:
    """Run ONE reaper pass. No-raise; mutates ``first_seen`` in place.

    ``now`` is a monotonic-clock reading (seconds) and ``first_seen`` maps a
    container id -> the monotonic time it was first observed non-running. Both
    are injected so tests can drive the idle window deterministically without
    sleeping. ``idle_seconds`` is the continuous-non-running duration required
    before a container is removed.
    """
    report = ReaperTickReport()
    try:
        containers = docker_client.containers.list(all=True)
    except Exception as exc:  # noqa: BLE001 — no-raise contract
        report.error = f'containers.list failed: {exc!r}'
        _logger.warning('idle sandbox reaper: %s', report.error)
        return report

    seen_ids: set = set()
    for container in containers:
        name = getattr(container, 'name', None)
        if not name or not name.startswith(CONTAINER_NAME_PREFIX):
            continue
        report.scanned += 1
        cid = getattr(container, 'id', None) or name
        status = (getattr(container, 'status', '') or '').lower()

        if status not in NON_RUNNING_STATUSES:
            # Running (or any live/transient state) — actively serving, never
            # reaped. Reset its idle clock so a resumed sandbox starts fresh.
            first_seen.pop(cid, None)
            continue

        seen_ids.add(cid)
        first = first_seen.setdefault(cid, now)
        if now - first < idle_seconds:
            report.idle_pending += 1
            continue

        try:
            container.remove(force=True)
        except Exception as exc:  # noqa: BLE001 — no-raise contract
            report.errors.append(f'{name}: {exc!r}')
            _logger.warning(
                'idle sandbox reaper: remove %s failed: %r', name, exc
            )
            continue
        report.reaped.append(name)
        first_seen.pop(cid, None)

    # Forget containers that no longer exist so first_seen cannot grow unbounded.
    for stale in [cid for cid in first_seen if cid not in seen_ids]:
        first_seen.pop(stale, None)

    return report


async def _reaper_loop(
    *,
    interval_seconds: float,
    idle_seconds: float,
    docker_client=None,
) -> None:
    """``while True: reap; sleep`` — never raises; cancellation unwinds clean."""
    if docker_client is None:
        docker_client = get_docker_client()
    first_seen: dict = {}
    _logger.info(
        'idle sandbox reaper loop started (interval=%ss idle=%ss prefix=%r)',
        interval_seconds,
        idle_seconds,
        CONTAINER_NAME_PREFIX,
    )
    try:
        while True:
            report = reap_idle_sandboxes(
                docker_client,
                idle_seconds=idle_seconds,
                now=time.monotonic(),
                first_seen=first_seen,
            )
            if report.reaped:
                _logger.info(
                    'idle sandbox reaper: removed %d idle sandbox(es): %s',
                    len(report.reaped),
                    ', '.join(report.reaped),
                )
            elif not report.error and not report.errors:
                _logger.debug(
                    'idle sandbox reaper tick: scanned=%d idle_pending=%d',
                    report.scanned,
                    report.idle_pending,
                )
            await asyncio.sleep(interval_seconds)
    except asyncio.CancelledError:
        _logger.info('idle sandbox reaper loop cancelled')
        raise
