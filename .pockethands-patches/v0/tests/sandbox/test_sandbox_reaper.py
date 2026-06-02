"""Tests for the TTL/idle-based sandbox reaper — PRD *Idle-Sandbox Reaper*.

T1 scope: the idle-age helper ``sandbox_idle_age_seconds`` and the §4.2
precedence resolver ``resolve_idle_reference``. These cover all three precedence
branches (conversation last-event ts → docker container state ts → created_at)
with injected timestamps, so no real Docker / no real clock is needed.

``sandbox_reaper`` is import-safe (stdlib only), so unlike the image-only
``test_idle_sandbox_reaper.py`` this suite also runs on the Mac:

    pytest tests/sandbox/test_sandbox_reaper.py -q
"""

from datetime import datetime, timedelta, timezone

from enum import Enum

from openhands.app_server.sandbox.sandbox_reaper import (
    DOCKER_STATE_TS_ATTR,
    IdleAgeSource,
    IdleReference,
    resolve_idle_reference,
    sandbox_idle_age_seconds,
    should_reap,
)


class _FakeSandbox:
    """Duck-typed stand-in for SandboxInfo (only the fields the helper reads)."""

    def __init__(self, *, created_at=None, docker_state_ts=None):
        if created_at is not None:
            self.created_at = created_at
        # Only set the docker-state attr when provided, so getattr(...) returns
        # None for the bare-SandboxInfo case (which has no such field).
        if docker_state_ts is not None:
            setattr(self, DOCKER_STATE_TS_ATTR, docker_state_ts)


_NOW = datetime(2026, 6, 2, 12, 0, 0, tzinfo=timezone.utc)


# --- §4.2 precedence: branch 1 — conversation last-event timestamp ----------


def test_event_branch_wins_and_computes_age():
    # created_at + docker_state_ts present, but the injected event ts wins.
    sb = _FakeSandbox(
        created_at=_NOW - timedelta(hours=10),
        docker_state_ts=_NOW - timedelta(hours=5),
    )
    last_event_ts = _NOW - timedelta(minutes=20)

    ref = resolve_idle_reference(sb, last_event_ts=last_event_ts)
    assert ref == IdleReference(last_event_ts, IdleAgeSource.EVENT)

    age = sandbox_idle_age_seconds(sb, last_event_ts=last_event_ts, now=_NOW)
    assert age == 20 * 60


# --- §4.2 precedence: branch 2 — docker container state timestamp -----------


def test_docker_state_branch_when_no_event():
    state_ts = _NOW - timedelta(minutes=45)
    sb = _FakeSandbox(
        created_at=_NOW - timedelta(hours=10),
        docker_state_ts=state_ts,
    )

    ref = resolve_idle_reference(sb)  # no last_event_ts
    assert ref == IdleReference(state_ts, IdleAgeSource.DOCKER_STATE)

    age = sandbox_idle_age_seconds(sb, now=_NOW)
    assert age == 45 * 60


# --- §4.2 precedence: branch 3 — created_at (last resort) -------------------


def test_created_at_branch_when_no_event_or_docker_state():
    created = _NOW - timedelta(minutes=90)
    sb = _FakeSandbox(created_at=created)  # no event, no docker_state_ts

    ref = resolve_idle_reference(sb)
    assert ref == IdleReference(created, IdleAgeSource.CREATED_AT)

    age = sandbox_idle_age_seconds(sb, now=_NOW)
    assert age == 90 * 60


# --- precedence ordering as a whole ----------------------------------------


def test_precedence_event_over_docker_over_created():
    event = _NOW - timedelta(minutes=1)
    state = _NOW - timedelta(minutes=2)
    created = _NOW - timedelta(minutes=3)
    sb = _FakeSandbox(created_at=created, docker_state_ts=state)

    # All three present → event.
    assert resolve_idle_reference(sb, last_event_ts=event).source == IdleAgeSource.EVENT
    # Drop event → docker_state.
    assert resolve_idle_reference(sb).source == IdleAgeSource.DOCKER_STATE
    # Drop docker_state → created_at.
    sb_created_only = _FakeSandbox(created_at=created)
    assert resolve_idle_reference(sb_created_only).source == IdleAgeSource.CREATED_AT


# --- unresolvable → None (fail safe: caller must not reap) ------------------


def test_unresolvable_returns_none():
    sb = _FakeSandbox()  # no timestamps at all
    assert resolve_idle_reference(sb) is None
    assert sandbox_idle_age_seconds(sb, now=_NOW) is None


# --- naive datetimes are treated as UTC ------------------------------------


def test_naive_timestamps_assumed_utc():
    naive_now = datetime(2026, 6, 2, 12, 0, 0)  # no tzinfo
    naive_event = datetime(2026, 6, 2, 11, 30, 0)  # 30 min earlier
    sb = _FakeSandbox(created_at=naive_now - timedelta(days=1))

    age = sandbox_idle_age_seconds(sb, last_event_ts=naive_event, now=naive_now)
    assert age == 30 * 60


def test_mixed_naive_and_aware_do_not_raise():
    # naive reference + aware now (and vice-versa) must subtract cleanly.
    naive_event = datetime(2026, 6, 2, 11, 0, 0)
    sb = _FakeSandbox(created_at=_NOW - timedelta(days=1))
    age = sandbox_idle_age_seconds(sb, last_event_ts=naive_event, now=_NOW)
    assert age == 60 * 60


# --- clock skew (future reference ts) is clamped to 0 ------------------------


def test_future_timestamp_clamped_to_zero():
    future_event = _NOW + timedelta(minutes=5)
    sb = _FakeSandbox(created_at=_NOW - timedelta(days=1))
    age = sandbox_idle_age_seconds(sb, last_event_ts=future_event, now=_NOW)
    assert age == 0.0


# --- now defaults to current UTC -------------------------------------------


def test_now_defaults_to_current_utc():
    # An event ~10 min ago, no explicit now → age is ~600s (allow scheduling slop).
    recent = datetime.now(timezone.utc) - timedelta(minutes=10)
    sb = _FakeSandbox(created_at=datetime.now(timezone.utc) - timedelta(days=1))
    age = sandbox_idle_age_seconds(sb, last_event_ts=recent)
    assert age is not None
    assert 590 <= age <= 615


# ===========================================================================
# T2 — should_reap decision function (§4.2 / §4.3)
# ===========================================================================

_TTL = 1800.0  # 30 min, the §4.5 default idle TTL


class _ExecStatus(str, Enum):
    """Stand-in for ConversationExecutionStatus (a str-enum in the SDK)."""

    RUNNING = 'running'
    IDLE = 'idle'
    PAUSED = 'paused'
    FINISHED = 'finished'


# --- idle past TTL → reap ---------------------------------------------------


def test_reap_when_idle_past_ttl():
    sb = _FakeSandbox()
    assert should_reap(sb, _TTL + 1, ttl=_TTL) is True


def test_reap_when_idle_exactly_at_ttl():
    # Boundary: idle_age == ttl is "at least ttl" → reap (>= semantics, §4.1).
    sb = _FakeSandbox()
    assert should_reap(sb, _TTL, ttl=_TTL) is True


# --- idle under TTL → keep --------------------------------------------------


def test_keep_when_idle_under_ttl():
    sb = _FakeSandbox()
    assert should_reap(sb, _TTL - 1, ttl=_TTL) is False


# --- execution_status running → keep regardless of age (§4.3) ---------------


def test_keep_when_running_even_if_idle_past_ttl():
    sb = _FakeSandbox()
    # Hugely idle, but a turn is in flight → never reap.
    assert should_reap(sb, _TTL * 100, ttl=_TTL, execution_status=_ExecStatus.RUNNING) is False


def test_keep_when_running_as_bare_string():
    sb = _FakeSandbox()
    assert should_reap(sb, _TTL * 100, ttl=_TTL, execution_status='running') is False


def test_keep_when_running_as_dotted_enum_repr():
    # Some surfaces stringify as "ConversationExecutionStatus.RUNNING".
    sb = _FakeSandbox()
    assert (
        should_reap(
            sb, _TTL * 100, ttl=_TTL, execution_status='ConversationExecutionStatus.RUNNING'
        )
        is False
    )


def test_reap_when_status_is_idle_and_past_ttl():
    # A non-running status does not block reaping of a long-idle sandbox.
    sb = _FakeSandbox()
    assert should_reap(sb, _TTL + 1, ttl=_TTL, execution_status=_ExecStatus.IDLE) is True


def test_reap_when_status_none_and_past_ttl():
    sb = _FakeSandbox()
    assert should_reap(sb, _TTL + 1, ttl=_TTL, execution_status=None) is True


# --- ttl <= 0 → never reap (§4.5 misconfig disables reaping) ----------------


def test_never_reap_when_ttl_zero():
    sb = _FakeSandbox()
    assert should_reap(sb, _TTL * 1000, ttl=0) is False


def test_never_reap_when_ttl_negative():
    sb = _FakeSandbox()
    assert should_reap(sb, _TTL * 1000, ttl=-5) is False


# --- unresolvable idle_age (None) → never reap (§4.2 fail-safe) -------------


def test_never_reap_when_idle_age_unknown():
    sb = _FakeSandbox()
    assert should_reap(sb, None, ttl=_TTL) is False


def test_never_reap_when_idle_age_unknown_even_if_running_status_absent():
    sb = _FakeSandbox()
    assert should_reap(sb, None, ttl=_TTL, execution_status='idle') is False
