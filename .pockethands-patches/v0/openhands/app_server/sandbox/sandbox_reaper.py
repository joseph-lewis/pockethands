"""TTL / idle-based sandbox reaper — PRD: *Idle-Sandbox Reaper (TTL cleanup,
history-preserving)*.

This is the dedicated, correctly-scoped reaper described in that PRD's §4. It is
SERVICE-based (it enumerates sandboxes via the sandbox service's
``search_sandboxes`` page-iterator and removes them via ``delete_sandbox`` —
which also drops the per-sandbox ``openhands-workspace-<id>`` volume) and
TTL/idle-based (a sandbox is reaped once its *idle age* exceeds a configurable
TTL — §4.2). Reaping a sandbox NEVER touches the conversation or its chat
history, which live outside the workspace volume (§4.4).

It is intentionally SEPARATE from ``idle_sandbox_reaper.py`` — the earlier,
docker-status-based side-reaper shipped (dark-by-default) for the
OPENHANDS_AGENT_WEDGE PRD. That module is deployed and is left untouched here;
per this PRD §8 it becomes redundant once this reaper ships.

Build order (one Ralph task per piece):
  * T1: the idle-age helper + the §4.2 precedence resolver.
  * T2: ``should_reap`` decision function (§4.2/§4.3).
  * T3 (added): the periodic reaper loop task (enumerate → decide → delete → log).
  * T4: config wiring (``OPENHANDS_SANDBOX_REAPER_*`` env) + lifespan start.

The reaper loop (§4.1) is injected with the sandbox service, an optional clock,
an optional async activity probe (the §4.2 #1 last-event / §4.3 execution-status
source), and an optional ``sleep`` — so the whole enumerate→decide→delete→log
pass is unit-testable with a fake service and no real Docker, events store, or
wall-clock. The real probe (events-store read) is wired by a later task.

Idle-age precedence (§4.2), first available wins:
  1. Conversation last-event timestamp  — most accurate (real activity).
  2. Docker container state timestamp    — ``State.FinishedAt`` / ``StartedAt``.
  3. ``SandboxInfo.created_at``          — last resort (only field on the model).

This module is deliberately free of ``openhands`` / ``docker`` imports so the
idle-age logic is unit-testable with injected timestamps and no real Docker.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
import os
from dataclasses import dataclass, field
from datetime import datetime, timezone
from enum import Enum

_logger = logging.getLogger(__name__)

# Attribute name the reaper may set on a sandbox after a ``docker inspect`` to
# carry the §4.2 #2 container state timestamp. Kept as a plain duck-typed
# attribute so this module needs no Docker/openhands import and the resolver
# stays unit-testable.
DOCKER_STATE_TS_ATTR = 'docker_state_ts'


class IdleAgeSource(str, Enum):
    """Which §4.2 precedence branch produced the idle reference timestamp."""

    EVENT = 'event'  # conversation last-event timestamp (most accurate)
    DOCKER_STATE = 'docker_state'  # container State.FinishedAt / StartedAt
    CREATED_AT = 'created_at'  # SandboxInfo.created_at (last resort)


@dataclass(frozen=True)
class IdleReference:
    """The resolved 'last active' timestamp plus the source that produced it."""

    timestamp: datetime
    source: IdleAgeSource


def _as_aware_utc(ts: datetime) -> datetime:
    """Normalise a datetime to tz-aware UTC so subtraction never raises.

    A naive datetime is assumed to already be UTC (matching the codebase's
    ``utc_now()`` convention); an aware one is converted to UTC.
    """
    if ts.tzinfo is None:
        return ts.replace(tzinfo=timezone.utc)
    return ts.astimezone(timezone.utc)


def resolve_idle_reference(
    sandbox,
    *,
    last_event_ts: datetime | None = None,
) -> IdleReference | None:
    """Resolve the §4.2 idle reference timestamp by precedence.

    Precedence (first available wins):
      1. ``last_event_ts`` — injected; the conversation's latest persisted event
         timestamp (the most accurate idle signal).
      2. ``sandbox.docker_state_ts`` — a container state timestamp the reaper
         attaches after a ``docker inspect`` (``State.FinishedAt`` for
         paused/exited, else ``State.StartedAt``); absent on a bare
         ``SandboxInfo``.
      3. ``sandbox.created_at`` — the only timestamp the ``SandboxInfo`` model
         carries today.

    Returns ``None`` when no timestamp is available from any source; the caller
    MUST treat that as 'idle age unknown → do not reap' (fail safe).
    """
    if last_event_ts is not None:
        return IdleReference(_as_aware_utc(last_event_ts), IdleAgeSource.EVENT)

    state_ts = getattr(sandbox, DOCKER_STATE_TS_ATTR, None)
    if state_ts is not None:
        return IdleReference(_as_aware_utc(state_ts), IdleAgeSource.DOCKER_STATE)

    created_at = getattr(sandbox, 'created_at', None)
    if created_at is not None:
        return IdleReference(_as_aware_utc(created_at), IdleAgeSource.CREATED_AT)

    return None


def sandbox_idle_age_seconds(
    sandbox,
    *,
    last_event_ts: datetime | None = None,
    now: datetime | None = None,
) -> float | None:
    """Idle age of ``sandbox`` in seconds, per the §4.2 precedence.

    ``last_event_ts`` and ``now`` are injectable so the reaper logic is testable
    with no real Docker and no real clock. ``now`` defaults to the current UTC
    time. Returns ``None`` when no reference timestamp can be resolved — the
    reaper must NOT reap a sandbox whose idle age is unknown.

    A negative computed age (reference timestamp in the future, e.g. clock skew)
    is clamped to ``0.0`` so a skewed sandbox reads as 'just active', never
    'infinitely idle'.
    """
    reference = resolve_idle_reference(sandbox, last_event_ts=last_event_ts)
    if reference is None:
        return None

    current = _as_aware_utc(now) if now is not None else datetime.now(timezone.utc)
    age = (current - reference.timestamp).total_seconds()
    return age if age > 0.0 else 0.0


# Canonical wire kind for an in-flight agent turn (§4.3). The conversation's
# ``execution_status`` may surface as the ``ConversationExecutionStatus`` enum,
# a dotted enum repr (``"ConversationExecutionStatus.RUNNING"``), or a bare
# string — all normalise to this token.
RUNNING_EXECUTION_STATUS = 'running'


def _is_actively_executing(execution_status) -> bool:
    """§4.3: is the conversation mid-turn (so its sandbox must NOT be reaped)?

    ``execution_status`` shapes vary across OpenHands surfaces — the
    ``ConversationExecutionStatus`` enum, its ``.value``, a dotted enum repr, or
    a bare string. Normalise like ``push.hooks._canonical_kind`` (prefer
    ``.value``, strip any dotted enum prefix, lowercase) and match
    ``"running"``. Anything unrecognised — ``None`` / idle / paused / finished /
    error — is treated as NOT executing (those are reapable when idle).
    """
    if execution_status is None:
        return False
    text = getattr(execution_status, 'value', None)
    if not isinstance(text, str):
        text = str(execution_status)
    text = text.strip()
    if not text:
        return False
    if '.' in text:
        text = text.rsplit('.', 1)[-1]
    return text.replace('-', '_').lower() == RUNNING_EXECUTION_STATUS


def should_reap(
    sandbox,
    idle_age: float | None,
    *,
    ttl: float,
    execution_status=None,
) -> bool:
    """Decide whether ``sandbox`` should be reaped, encoding §4.2/§4.3.

    Reap **iff** the sandbox has been idle for at least ``ttl`` seconds AND it is
    not actively executing an agent turn. The function is fail-safe: every
    ambiguous or guarded case returns ``False`` (keep), so the only path to
    ``True`` is an unambiguously idle, non-executing sandbox.

    Keep (return ``False``) when:
      * ``ttl <= 0`` — reaping disabled / misconfigured (§4.5); never reap.
      * ``idle_age is None`` — idle age could not be resolved (§4.2 fail-safe);
        an unknowable sandbox is never reaped.
      * actively executing (``execution_status`` is ``running``, §4.3) —
        regardless of age; guards a slow-but-still-working build.
      * ``idle_age < ttl`` — not idle long enough yet.

    Args:
      sandbox: the ``SandboxInfo`` (accepted for symmetry with the rest of the
        reaper API and for future per-sandbox guards; the v1 decision needs only
        the scalar inputs).
      idle_age: seconds since last activity, as returned by
        ``sandbox_idle_age_seconds`` (``None`` when unresolvable).
      ttl: idle-age threshold in seconds (``OPENHANDS_SANDBOX_REAPER_IDLE_TTL_SEC``).
      execution_status: the conversation's current execution status (§4.3).
    """
    if ttl <= 0:
        return False
    if idle_age is None:
        return False
    if _is_actively_executing(execution_status):
        return False
    return idle_age >= ttl


# ===========================================================================
# T3 — the periodic reaper loop task (§4.1: enumerate → decide → delete → log)
# ===========================================================================

# How many sandboxes to pull per ``search_sandboxes`` page. The service caps the
# page anyway; this just bounds memory per request and drives the page-iterator.
DEFAULT_REAPER_PAGE_LIMIT = 100


@dataclass(frozen=True)
class SandboxActivity:
    """The §4.2 #1 / §4.3 per-sandbox activity signals an ``activity_probe``
    resolves for one sandbox (from the conversation events store + execution
    status). Both default to ``None`` so the reaper falls back to the §4.2 #2/#3
    timestamps carried on the sandbox and treats an unknown status as 'not
    executing' (reapable when idle).
    """

    last_event_ts: datetime | None = None
    execution_status: object | None = None


@dataclass
class ReaperTickSummary:
    """Counts for one reaper pass; also the source of the greppable tick log.

    ``idle`` is every sandbox seen to be idle past the TTL (the §4.2 threshold),
    BEFORE the §4.3 active guard. Each such sandbox then ends up in exactly one
    of: ``reaped`` (``delete_sandbox`` succeeded), ``kept_active`` (skipped — a
    turn is in flight), or ``errors`` (``delete_sandbox`` raised). A
    ``delete_sandbox`` returning ``False`` (already gone / NotFound, §4.6) is
    benign and counts as none of those. ``errors`` also absorbs an
    ``activity_probe`` that raised — one bad probe must not abort the tick.
    """

    scanned: int = 0
    idle: int = 0
    reaped: int = 0
    kept_active: int = 0
    errors: int = 0
    reaped_ids: list = field(default_factory=list)
    error_ids: list = field(default_factory=list)

    def format(self) -> str:
        """The one-line tick summary, mirroring ``reconciler_tick_summary``."""
        return (
            f'reaper_tick: scanned={self.scanned} idle={self.idle} '
            f'reaped={self.reaped} kept_active={self.kept_active} '
            f'errors={self.errors}'
        )


def _sandbox_id(sandbox) -> str | None:
    """The id ``delete_sandbox`` expects — ``SandboxInfo.id`` (the container
    name), with a ``sandbox_id`` fallback for duck-typed stand-ins."""
    sid = getattr(sandbox, 'id', None)
    if sid is None:
        sid = getattr(sandbox, 'sandbox_id', None)
    return sid


async def _default_activity_probe(sandbox) -> SandboxActivity:
    """No-op probe: no events-store read, no execution status. The reaper then
    relies on the §4.2 #2/#3 timestamps on the sandbox. Replaced by a real probe
    (events-store last-event ts + conversation execution status) in a later task.
    """
    return SandboxActivity()


async def _iter_sandboxes(service, *, page_limit: int):
    """Async-iterate every sandbox via the service's ``search_sandboxes``
    page-iterator (§4.1 #1), following ``next_page_id`` to exhaustion. Stops if
    ``next_page_id`` is falsy or fails to advance, so a misbehaving service can
    never spin this forever.
    """
    page_id = None
    while True:
        page = await service.search_sandboxes(page_id=page_id, limit=page_limit)
        for sandbox in getattr(page, 'items', None) or []:
            yield sandbox
        next_page_id = getattr(page, 'next_page_id', None)
        if not next_page_id or next_page_id == page_id:
            return
        page_id = next_page_id


async def reaper_tick(
    service,
    *,
    ttl: float,
    now: datetime | None = None,
    activity_probe=None,
    ttl_resolver=None,
    page_limit: int = DEFAULT_REAPER_PAGE_LIMIT,
    logger: logging.Logger | None = None,
) -> ReaperTickSummary:
    """Run ONE reaper pass (§4.1): enumerate sandboxes, decide via ``should_reap``,
    ``delete_sandbox`` the winners, and return/log the tick summary.

    Everything external is injected so this is unit-testable with no Docker, no
    events store, and no real clock: ``service`` (async ``search_sandboxes`` /
    ``delete_sandbox``), ``now`` (passed through to ``sandbox_idle_age_seconds``;
    ``None`` → current UTC), and ``activity_probe`` (async ``sandbox ->
    SandboxActivity``; ``None`` → the no-op probe).

    ``ttl_resolver`` (Commercial PRD §4 T-C7 — tier-aware idle→hibernate) is an
    optional ``sandbox -> float`` that returns the idle TTL to apply to THAT
    sandbox, overriding the scalar ``ttl``. With it the reaper hibernates each
    sandbox on its owner's tier window (Free 10 min / Pro 30 min / Power
    always-warm = ``0.0`` → never reaped). ``None`` (the default) keeps the
    original flat-``ttl`` behavior, so existing callers are unaffected. A resolver
    that raises for a sandbox is treated as an error for that sandbox (no-raise)
    and the tick moves on.

    No-raise per sandbox: a probe or ``delete_sandbox`` that raises is counted as
    an error and the tick moves on — one bad sandbox never aborts the sweep.
    """
    log = logger or _logger
    probe = activity_probe or _default_activity_probe
    summary = ReaperTickSummary()

    async for sandbox in _iter_sandboxes(service, page_limit=page_limit):
        summary.scanned += 1
        sid = _sandbox_id(sandbox)

        try:
            activity = await probe(sandbox)
        except Exception as exc:  # noqa: BLE001 — a bad probe must not abort the tick
            summary.errors += 1
            summary.error_ids.append(sid)
            log.warning('reaper_tick: activity probe failed for %s: %r', sid, exc)
            continue

        if ttl_resolver is not None:
            try:
                effective_ttl = ttl_resolver(sandbox)
            except Exception as exc:  # noqa: BLE001 — a bad resolver must not abort the tick
                summary.errors += 1
                summary.error_ids.append(sid)
                log.warning(
                    'reaper_tick: ttl_resolver failed for %s: %r', sid, exc
                )
                continue
        else:
            effective_ttl = ttl

        idle_age = sandbox_idle_age_seconds(
            sandbox, last_event_ts=activity.last_event_ts, now=now
        )
        past_ttl = (
            effective_ttl > 0 and idle_age is not None and idle_age >= effective_ttl
        )
        if past_ttl:
            summary.idle += 1

        if should_reap(
            sandbox,
            idle_age,
            ttl=effective_ttl,
            execution_status=activity.execution_status,
        ):
            try:
                deleted = await service.delete_sandbox(sid)
            except Exception as exc:  # noqa: BLE001 — one bad delete must not abort the tick
                summary.errors += 1
                summary.error_ids.append(sid)
                log.warning('reaper_tick: delete_sandbox(%s) raised: %r', sid, exc)
                continue
            if deleted:
                summary.reaped += 1
                summary.reaped_ids.append(sid)
            else:
                # Already gone / NotFound / not prefix-owned (§4.6) — benign.
                log.debug(
                    'reaper_tick: delete_sandbox(%s) returned False (already gone)',
                    sid,
                )
        elif past_ttl:
            # Idle past the TTL but kept — the §4.3 active-execution guard fired.
            summary.kept_active += 1

    log.info(summary.format())
    return summary


async def reaper_loop(
    service,
    *,
    ttl: float,
    interval: float,
    activity_probe=None,
    ttl_resolver=None,
    now_fn=None,
    sleep=None,
    page_limit: int = DEFAULT_REAPER_PAGE_LIMIT,
    logger: logging.Logger | None = None,
) -> None:
    """``while True: reaper_tick(); sleep(interval)`` — the §4.1 background task.

    ``sleep`` (default ``asyncio.sleep``) and ``now_fn`` (default → current UTC
    inside the tick) are injectable so a test can run a bounded number of ticks
    and stop deterministically. ``ttl_resolver`` is passed straight through to
    ``reaper_tick`` (Commercial PRD §4 T-C7 tier-aware idle→hibernate). No-raise:
    a ``reaper_tick`` that somehow raises is logged and the loop continues — one
    bad tick (service hiccup) must never crash the server's event loop, mirroring
    the per-user reconciler. Cancellation unwinds cleanly.
    """
    log = logger or _logger
    sleeper = sleep or asyncio.sleep
    log.info(
        'idle sandbox reaper (TTL) loop started (interval=%ss ttl=%ss)',
        interval,
        ttl,
    )
    try:
        while True:
            now = now_fn() if now_fn is not None else None
            try:
                await reaper_tick(
                    service,
                    ttl=ttl,
                    now=now,
                    activity_probe=activity_probe,
                    ttl_resolver=ttl_resolver,
                    page_limit=page_limit,
                    logger=log,
                )
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001 — a bad tick must not kill the loop
                log.warning('reaper_tick raised, continuing: %r', exc)
            await sleeper(interval)
    except asyncio.CancelledError:
        log.info('idle sandbox reaper (TTL) loop cancelled')
        raise


# ===========================================================================
# T4 — config wiring (§4.5 env vars) + app-server lifespan start
# ===========================================================================
#
# Reads the three §4.5 env vars ONCE at startup and starts the §4.1 reaper task
# only when it is enabled AND the idle TTL is positive. A misconfigured TTL
# (<= 0) disables reaping with a warning rather than reaping everything (§4.5).
# The env names are intentionally DISTINCT from the older docker-status
# side-reaper (``idle_sandbox_reaper.py``'s ``OH_SANDBOX_REAPER_*``) so the two
# coexist without clashing config.
#
# The config resolvers + the start decision (``maybe_start_reaper_task``) are
# pure / injectable so this is unit-testable with no asyncio loop, no Docker,
# and no real service — only the thin ``reaper_lifespan`` glue touches openhands
# internals, and it does so via LAZY imports so the module stays stdlib-only and
# importable on the Mac for the test suite.

# §4.5 env var names.
ENABLED_ENV = 'OPENHANDS_SANDBOX_REAPER_ENABLED'
IDLE_TTL_ENV = 'OPENHANDS_SANDBOX_REAPER_IDLE_TTL_SEC'
INTERVAL_ENV = 'OPENHANDS_SANDBOX_REAPER_INTERVAL_SEC'

# §4.5 defaults.
DEFAULT_REAPER_ENABLED = True  # master on/off, default on (§4.5)
DEFAULT_REAPER_IDLE_TTL_SEC = 1800.0  # 30 min idle TTL
DEFAULT_REAPER_INTERVAL_SEC = 300.0  # 5 min sweep period

# asyncio task name + the app.state attr a shutdown hook cancels by.
REAPER_TASK_NAME = 'oh-idle-sandbox-reaper-ttl'
REAPER_TASK_KEY = '_oh_sandbox_reaper_ttl_task'

_TRUTHY = frozenset({'1', 'true', 'yes', 'on'})
_FALSY = frozenset({'0', 'false', 'no', 'off'})


def resolve_reaper_enabled() -> bool:
    """Resolve ``OPENHANDS_SANDBOX_REAPER_ENABLED`` (§4.5). Unset/blank →
    default (on); unrecognised value → default with a warning."""
    raw = os.getenv(ENABLED_ENV)
    if raw is None or not raw.strip():
        return DEFAULT_REAPER_ENABLED
    token = raw.strip().lower()
    if token in _TRUTHY:
        return True
    if token in _FALSY:
        return False
    _logger.warning(
        'idle sandbox reaper (TTL): unrecognised %s=%r; using default %s',
        ENABLED_ENV,
        raw,
        DEFAULT_REAPER_ENABLED,
    )
    return DEFAULT_REAPER_ENABLED


def _resolve_float_env(name: str, default: float) -> float:
    """Parse a float env var; unset/blank or non-numeric → ``default`` (the
    latter with a warning). The value is returned AS-IS otherwise — the caller
    decides what a non-positive value means."""
    raw = os.getenv(name)
    if raw is None or not raw.strip():
        return default
    try:
        return float(raw)
    except (TypeError, ValueError):
        _logger.warning(
            'idle sandbox reaper (TTL): invalid %s=%r; using default %s',
            name,
            raw,
            default,
        )
        return default


def resolve_reaper_idle_ttl_sec() -> float:
    """Resolve ``OPENHANDS_SANDBOX_REAPER_IDLE_TTL_SEC`` (§4.5).

    A non-positive value is passed through verbatim (NOT replaced by the
    default) so ``should_start_reaper`` can disable the reaper with a warning —
    a misconfigured TTL must DISABLE reaping, never reap everything (§4.5).
    """
    return _resolve_float_env(IDLE_TTL_ENV, DEFAULT_REAPER_IDLE_TTL_SEC)


def resolve_reaper_interval_sec() -> float:
    """Resolve ``OPENHANDS_SANDBOX_REAPER_INTERVAL_SEC`` (§4.5). A non-positive
    interval is meaningless for the loop's ``sleep`` so it falls back to the
    default with a warning."""
    value = _resolve_float_env(INTERVAL_ENV, DEFAULT_REAPER_INTERVAL_SEC)
    if value <= 0:
        _logger.warning(
            'idle sandbox reaper (TTL): non-positive %s=%s; using default %s',
            INTERVAL_ENV,
            value,
            DEFAULT_REAPER_INTERVAL_SEC,
        )
        return DEFAULT_REAPER_INTERVAL_SEC
    return value


@dataclass(frozen=True)
class ReaperConfig:
    """The §4.5 reaper config resolved once at startup."""

    enabled: bool
    idle_ttl_sec: float
    interval_sec: float


def resolve_reaper_config() -> ReaperConfig:
    """Resolve all three §4.5 env vars into a ``ReaperConfig`` (read once)."""
    return ReaperConfig(
        enabled=resolve_reaper_enabled(),
        idle_ttl_sec=resolve_reaper_idle_ttl_sec(),
        interval_sec=resolve_reaper_interval_sec(),
    )


def should_start_reaper(
    config: ReaperConfig, *, logger: logging.Logger | None = None
) -> bool:
    """Whether the reaper task should be started: enabled AND ``ttl > 0`` (§4.5).

    Logs an info note when disabled and a WARNING when enabled-but-misconfigured
    (``ttl <= 0``) — the latter is the §4.5 'disable rather than reap everything'
    safety case.
    """
    log = logger or _logger
    if not config.enabled:
        log.info(
            'idle sandbox reaper (TTL) disabled via %s; not starting', ENABLED_ENV
        )
        return False
    if config.idle_ttl_sec <= 0:
        log.warning(
            'idle sandbox reaper (TTL): %s=%s is non-positive; reaper NOT '
            'started (set a positive TTL to enable)',
            IDLE_TTL_ENV,
            config.idle_ttl_sec,
        )
        return False
    return True


def maybe_start_reaper_task(
    *,
    config: ReaperConfig,
    service,
    activity_probe=None,
    ttl_resolver=None,
    now_fn=None,
    sleep=None,
    page_limit: int = DEFAULT_REAPER_PAGE_LIMIT,
    create_task=None,
    loop_coro_factory=None,
    logger: logging.Logger | None = None,
):
    """Start the §4.1 reaper loop as a task when ``should_start_reaper`` (§4.5).

    Returns the created task, or ``None`` when the reaper is disabled / TTL is
    non-positive. ``create_task`` (default ``asyncio.create_task``) and
    ``loop_coro_factory`` (default ``reaper_loop``) are injectable so the start
    decision — and that the configured TTL/interval are passed through — can be
    asserted in a unit test with no real asyncio loop and no real service.
    """
    log = logger or _logger
    if not should_start_reaper(config, logger=log):
        return None
    spawn = create_task or asyncio.create_task
    make_loop = loop_coro_factory or reaper_loop
    coro = make_loop(
        service,
        ttl=config.idle_ttl_sec,
        interval=config.interval_sec,
        activity_probe=activity_probe,
        ttl_resolver=ttl_resolver,
        now_fn=now_fn,
        sleep=sleep,
        page_limit=page_limit,
        logger=log,
    )
    task = spawn(coro, name=REAPER_TASK_NAME)
    log.info(
        'idle sandbox reaper (TTL) task spawned (name=%s ttl=%ss interval=%ss)',
        REAPER_TASK_NAME,
        config.idle_ttl_sec,
        config.interval_sec,
    )
    return task


def _default_sandbox_service_cm():
    """Admin-scoped sandbox service async-context-manager for the background
    reaper (§4.1). Lazy openhands imports keep this module stdlib-only so the
    unit tests run on the Mac. A bare ``InjectorState()`` (no per-request user
    context) yields the admin/internal service — the same no-user path the
    docker service's ``inject`` documents — so the host-health reaper enumerates
    every idle sandbox, consistent with the existing docker-status side-reaper.
    """
    from openhands.app_server.config import get_sandbox_service
    from openhands.app_server.services.injector import InjectorState

    return get_sandbox_service(InjectorState())


@contextlib.asynccontextmanager
async def reaper_lifespan(app, *, service_acquirer=None):
    """FastAPI lifespan that starts the §4.1 TTL reaper when enabled (§4.5).

    Wired into the app-server lifespan list next to the other background tasks
    (reconciler / automine / docker-status side-reaper). Self-gating: when
    disabled or the TTL is non-positive it yields without spawning anything
    (byte-for-byte current behavior — §7 rollback). FAIL-SAFE: any error while
    acquiring the service / spawning the task is logged and swallowed so a wiring
    fault can never crash server boot (mirrors the FCM lifespan); the reaper is
    a best-effort host-health task, never a boot blocker. The task (and the
    service CM) are cancelled / closed on shutdown.

    ``service_acquirer`` (default ``_default_sandbox_service_cm``) returns the
    async-CM that yields the sandbox service — injectable for tests.
    """
    config = resolve_reaper_config()
    if not should_start_reaper(config):
        yield
        return

    task = None
    service_cm = None
    try:
        acquire = service_acquirer or _default_sandbox_service_cm
        service_cm = acquire()
        service = await service_cm.__aenter__()
        task = maybe_start_reaper_task(config=config, service=service)
        if task is not None:
            setattr(app.state, REAPER_TASK_KEY, task)
    except Exception:  # noqa: BLE001 — boot must NEVER crash on reaper wiring
        _logger.exception(
            'idle sandbox reaper (TTL) failed to start; continuing without it '
            '(server boot unaffected)'
        )
        if service_cm is not None:
            with contextlib.suppress(Exception):
                await service_cm.__aexit__(None, None, None)
            service_cm = None
        task = None

    try:
        yield
    finally:
        if task is not None:
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
            setattr(app.state, REAPER_TASK_KEY, None)
            _logger.info('idle sandbox reaper (TTL) task cancelled')
        if service_cm is not None:
            with contextlib.suppress(Exception):
                await service_cm.__aexit__(None, None, None)
