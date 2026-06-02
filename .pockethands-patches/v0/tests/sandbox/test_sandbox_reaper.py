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

from openhands.app_server.sandbox.sandbox_reaper import (
    DOCKER_STATE_TS_ATTR,
    IdleAgeSource,
    IdleReference,
    resolve_idle_reference,
    sandbox_idle_age_seconds,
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
