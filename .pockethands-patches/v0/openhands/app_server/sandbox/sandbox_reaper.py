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
  * T1 (this module so far): the idle-age helper + the §4.2 precedence resolver.
  * T2: ``should_reap`` decision function (§4.2/§4.3).
  * T3: the periodic reaper loop task (enumerate → decide → delete → log).
  * T4: config wiring (``OPENHANDS_SANDBOX_REAPER_*`` env) + lifespan start.

Idle-age precedence (§4.2), first available wins:
  1. Conversation last-event timestamp  — most accurate (real activity).
  2. Docker container state timestamp    — ``State.FinishedAt`` / ``StartedAt``.
  3. ``SandboxInfo.created_at``          — last resort (only field on the model).

This module is deliberately free of ``openhands`` / ``docker`` imports so the
idle-age logic is unit-testable with injected timestamps and no real Docker.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
from enum import Enum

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
