"""90-day TTL reaper + per-site teardown for the GoCode "Install → Web" pipeline
(PRD §2.4, T-W9).

This is the web sibling of ``app_server/sandbox/sandbox_reaper.py``: the background
sweep that enforces the operator's "only host 90 days" rule. For every published
site whose ``expiresAt`` is in the past it:

  1. deletes the published bundle on disk (``publishDir``),
  2. stops + removes the per-app container (``containerId``) — only relevant for
     the container-mode kinds a later task ships; a static-mode record has none,
  3. drops the per-user registry record.

Once the record is gone, the PUBLIC ``/web/tls-ask`` gate (T-W6) returns 404 for
the slug, so Caddy on-demand-TLS auto-forgets it and the host router (T-W5) serves
a friendly 404 — no Caddyfile edit per teardown (PRD §2.4).

The SAME ``teardown_site`` powers the owner-only ``DELETE /api/v1/web/sites/:slug``
early-teardown route (the router resolves the caller's OWN record first, so user A
can never tear down user B's site — PRD §5). A re-deploy resets the 90-day clock
because each READY deploy re-stamps ``createdAt``/``expiresAt`` and overwrites the
record (``web_deploy._persist_site_record``).

This module is FastAPI-free and holds NO ``docker`` import at module scope (the
default container-stop shells out lazily), so the decision logic + the
enumerate→decide→teardown tick unit-test on the Mac with a temp registry and
injected file/container seams — mirroring how ``sandbox_reaper`` stays
unit-testable with a fake service.
"""
from __future__ import annotations

import asyncio
import contextlib
import logging
import os
import shutil
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Optional

from openhands.server.routes.web_registry import WebRegistry, WebSiteRecord

_logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# The §2.4 reap decision (pure — expired vs not).
# --------------------------------------------------------------------------


def should_reap_site(record: WebSiteRecord, now: float) -> bool:
    """Decide whether ``record`` is past its 90-day TTL and should be reaped.

    Reap **iff** the record carries an ``expires_at`` AND ``now`` has reached or
    passed it. Fail-safe: a record with no ``expires_at`` (an older/partial record
    that never got the TTL stamp) is NEVER reaped — an unknowable expiry must keep
    the site, never silently delete it. ``now`` is a wall-clock timestamp
    (``time.time()``) so it compares against the stored ``expires_at``.
    """
    if record.expires_at is None:
        return False
    return now >= record.expires_at


# --------------------------------------------------------------------------
# Teardown seams (injected so the tick unit-tests with no real FS/docker).
# --------------------------------------------------------------------------


def _default_delete_files(publish_dir: Optional[str]) -> None:
    """Recursively delete a published bundle dir (best-effort, never raises)."""
    if not publish_dir:
        return
    shutil.rmtree(Path(publish_dir), ignore_errors=True)


def _default_stop_container(container_id: Optional[str]) -> None:
    """Stop + remove a per-app container by id/name (best-effort, never raises).

    Lazy ``subprocess`` shell-out so this module imports cleanly on a host with no
    Docker (the Mac test box). ``docker rm -f`` both stops and removes; a missing
    container exits non-zero, which is benign (already gone). Static-mode sites
    have no container, so this is a no-op for them.
    """
    if not container_id:
        return
    import subprocess  # local import — keeps the module docker/stdlib-clean

    with contextlib.suppress(Exception):
        subprocess.run(  # noqa: S603,S607 — fixed argv, no shell
            ['docker', 'rm', '-f', container_id],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=30,
        )


@dataclass
class WebTeardownDeps:
    """The injected teardown seams. Production wires the FS + docker defaults;
    tests pass fakes so the tick exercises no real disk or container."""

    delete_files: Callable[[Optional[str]], None] = _default_delete_files
    stop_container: Callable[[Optional[str]], None] = _default_stop_container


def teardown_site(
    record: WebSiteRecord,
    registry: WebRegistry,
    *,
    deps: Optional[WebTeardownDeps] = None,
    logger: Optional[logging.Logger] = None,
) -> bool:
    """Tear one site fully down: files → container → registry record (PRD §2.4).

    Order matters only for crash-safety — we delete the published files and stop
    the container FIRST, then drop the registry record LAST, so a crash mid-way
    leaves a still-registered (re-reapable) record rather than an orphaned bundle
    with no record. Each step is best-effort and isolated: a file-delete or
    container-stop failure is logged and does NOT prevent dropping the record (the
    operator's intent is "this site is gone"). Returns whether the registry record
    was dropped (``registry.delete`` is owner-scoped on ``record.user_id``).

    Used by BOTH the background reaper (TTL-expired records) and the owner-only
    ``DELETE`` route (the caller's own record, resolved before this call).
    """
    log = logger or _logger
    d = deps or WebTeardownDeps()
    try:
        d.delete_files(record.publish_dir)
    except Exception as exc:  # noqa: BLE001 — never abort teardown on one bad delete
        log.warning('web reaper: delete_files(%s) failed: %r', record.slug, exc)
    try:
        d.stop_container(record.container_id)
    except Exception as exc:  # noqa: BLE001 — never abort teardown on one bad stop
        log.warning('web reaper: stop_container(%s) failed: %r', record.slug, exc)
    dropped = registry.delete(record.user_id, record.slug)
    return dropped


# --------------------------------------------------------------------------
# The periodic reaper tick (§2.4: enumerate → decide → teardown → log).
# --------------------------------------------------------------------------


@dataclass
class WebReaperTickSummary:
    """Counts for one reaper pass + the source of the greppable tick log.

    ``expired`` is every record seen past its TTL; each ends up in ``reaped``
    (record dropped) or ``errors`` (the teardown raised — one bad site never
    aborts the sweep). A record whose ``registry.delete`` returns ``False`` (the
    file was already gone, or a race dropped it) counts as neither.
    """

    scanned: int = 0
    expired: int = 0
    reaped: int = 0
    errors: int = 0
    reaped_slugs: list = field(default_factory=list)
    error_slugs: list = field(default_factory=list)

    def format(self) -> str:
        return (
            f'web_reaper_tick: scanned={self.scanned} expired={self.expired} '
            f'reaped={self.reaped} errors={self.errors}'
        )


def web_reaper_tick(
    registry: WebRegistry,
    *,
    now: float,
    deps: Optional[WebTeardownDeps] = None,
    logger: Optional[logging.Logger] = None,
) -> WebReaperTickSummary:
    """Run ONE reaper pass (§2.4): enumerate every site, tear down the expired.

    Everything external is injected (``registry`` over a temp root, ``now`` a
    passed-in wall clock, ``deps`` faking the FS/container seams) so this is fully
    unit-testable with no real disk or Docker. No-raise per site: a teardown that
    raises is counted as an error and the sweep moves on. NEVER raises out of the
    tick — even a registry enumeration error degrades to an empty pass.
    """
    log = logger or _logger
    summary = WebReaperTickSummary()
    try:
        records = registry.all_records()
    except Exception as exc:  # noqa: BLE001 — a bad enumeration must not crash the loop
        log.warning('web_reaper_tick: registry enumeration failed: %r', exc)
        return summary

    for record in records:
        summary.scanned += 1
        if not should_reap_site(record, now):
            continue
        summary.expired += 1
        try:
            dropped = teardown_site(record, registry, deps=deps, logger=log)
        except Exception as exc:  # noqa: BLE001 — one bad teardown must not abort the tick
            summary.errors += 1
            summary.error_slugs.append(record.slug)
            log.warning(
                'web_reaper_tick: teardown(%s) raised: %r', record.slug, exc
            )
            continue
        if dropped:
            summary.reaped += 1
            summary.reaped_slugs.append(record.slug)
        else:
            log.debug(
                'web_reaper_tick: record %s already gone (delete returned False)',
                record.slug,
            )

    log.info(summary.format())
    return summary


# --------------------------------------------------------------------------
# Config wiring (§2.4 env) + the background loop / app-server lifespan.
# --------------------------------------------------------------------------

ENABLED_ENV = 'POCKETHANDS_WEB_REAPER_ENABLED'
INTERVAL_ENV = 'POCKETHANDS_WEB_REAPER_INTERVAL_SEC'

DEFAULT_WEB_REAPER_ENABLED = True
DEFAULT_WEB_REAPER_INTERVAL_SEC = 3600.0  # hourly sweep (TTL is 90d — coarse is fine)

WEB_REAPER_TASK_NAME = 'gocode-web-ttl-reaper'
WEB_REAPER_TASK_KEY = '_gocode_web_reaper_task'

_TRUTHY = frozenset({'1', 'true', 'yes', 'on'})
_FALSY = frozenset({'0', 'false', 'no', 'off'})


def resolve_web_reaper_enabled() -> bool:
    """Resolve ``POCKETHANDS_WEB_REAPER_ENABLED`` (§2.4). Unset/blank → default
    (on); unrecognised value → default with a warning."""
    raw = os.getenv(ENABLED_ENV)
    if raw is None or not raw.strip():
        return DEFAULT_WEB_REAPER_ENABLED
    token = raw.strip().lower()
    if token in _TRUTHY:
        return True
    if token in _FALSY:
        return False
    _logger.warning(
        'web TTL reaper: unrecognised %s=%r; using default %s',
        ENABLED_ENV, raw, DEFAULT_WEB_REAPER_ENABLED,
    )
    return DEFAULT_WEB_REAPER_ENABLED


def resolve_web_reaper_interval_sec() -> float:
    """Resolve ``POCKETHANDS_WEB_REAPER_INTERVAL_SEC`` (§2.4). A non-positive or
    non-numeric interval falls back to the default with a warning (a zero sleep
    would spin the loop)."""
    raw = os.getenv(INTERVAL_ENV)
    if raw is None or not raw.strip():
        return DEFAULT_WEB_REAPER_INTERVAL_SEC
    try:
        value = float(raw)
    except (TypeError, ValueError):
        _logger.warning(
            'web TTL reaper: invalid %s=%r; using default %s',
            INTERVAL_ENV, raw, DEFAULT_WEB_REAPER_INTERVAL_SEC,
        )
        return DEFAULT_WEB_REAPER_INTERVAL_SEC
    if value <= 0:
        _logger.warning(
            'web TTL reaper: non-positive %s=%s; using default %s',
            INTERVAL_ENV, value, DEFAULT_WEB_REAPER_INTERVAL_SEC,
        )
        return DEFAULT_WEB_REAPER_INTERVAL_SEC
    return value


async def web_reaper_loop(
    registry: WebRegistry,
    *,
    interval: float,
    deps: Optional[WebTeardownDeps] = None,
    now_fn: Optional[Callable[[], float]] = None,
    sleep: Optional[Callable[[float], object]] = None,
    logger: Optional[logging.Logger] = None,
) -> None:
    """``while True: web_reaper_tick(); sleep(interval)`` — the §2.4 background task.

    ``now_fn`` (default ``time.time``) and ``sleep`` (default ``asyncio.sleep``)
    are injectable so a test runs a bounded number of ticks deterministically.
    No-raise: a tick that somehow raises is logged and the loop continues — one
    bad sweep must never crash the server's event loop (mirrors the sandbox
    reaper). Cancellation unwinds cleanly.
    """
    import time

    log = logger or _logger
    sleeper = sleep or asyncio.sleep
    clock = now_fn or time.time
    log.info('gocode web TTL reaper loop started (interval=%ss)', interval)
    try:
        while True:
            try:
                await asyncio.to_thread(
                    web_reaper_tick, registry, now=clock(), deps=deps, logger=log
                )
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001 — a bad tick must not kill the loop
                log.warning('web_reaper_tick raised, continuing: %r', exc)
            await sleeper(interval)
    except asyncio.CancelledError:
        log.info('gocode web TTL reaper loop cancelled')
        raise


@contextlib.asynccontextmanager
async def web_reaper_lifespan(app, *, registry: Optional[WebRegistry] = None):
    """FastAPI lifespan that starts the §2.4 web TTL reaper when enabled.

    Wired into the app-server lifespan list next to the sandbox reapers. Self-
    gating: when disabled it yields without spawning anything (byte-for-byte
    current behavior — §7 rollback). FAIL-SAFE: any error while spawning is logged
    and swallowed so a wiring fault can never crash server boot; the reaper is a
    best-effort host-health task, never a boot blocker. The task is cancelled on
    shutdown. ``registry`` is injectable for tests; production uses a default
    :class:`WebRegistry` over the on-disk state dir.
    """
    if not resolve_web_reaper_enabled():
        _logger.info('gocode web TTL reaper disabled via %s; not starting', ENABLED_ENV)
        yield
        return

    task = None
    try:
        reg = registry if registry is not None else WebRegistry()
        interval = resolve_web_reaper_interval_sec()
        task = asyncio.create_task(
            web_reaper_loop(reg, interval=interval), name=WEB_REAPER_TASK_NAME
        )
        setattr(app.state, WEB_REAPER_TASK_KEY, task)
        _logger.info(
            'gocode web TTL reaper task spawned (name=%s interval=%ss)',
            WEB_REAPER_TASK_NAME, interval,
        )
    except Exception:  # noqa: BLE001 — boot must NEVER crash on reaper wiring
        _logger.exception(
            'gocode web TTL reaper failed to start; continuing without it '
            '(server boot unaffected)'
        )
        task = None

    try:
        yield
    finally:
        if task is not None:
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
            setattr(app.state, WEB_REAPER_TASK_KEY, None)
            _logger.info('gocode web TTL reaper task cancelled')


__all__ = [
    'should_reap_site',
    'teardown_site',
    'WebTeardownDeps',
    'WebReaperTickSummary',
    'web_reaper_tick',
    'web_reaper_loop',
    'web_reaper_lifespan',
    'resolve_web_reaper_enabled',
    'resolve_web_reaper_interval_sec',
    'WEB_REAPER_TASK_NAME',
    'WEB_REAPER_TASK_KEY',
]
