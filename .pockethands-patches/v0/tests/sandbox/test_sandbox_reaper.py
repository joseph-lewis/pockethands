"""Tests for the TTL/idle-based sandbox reaper — PRD *Idle-Sandbox Reaper*.

T1 scope: the idle-age helper ``sandbox_idle_age_seconds`` and the §4.2
precedence resolver ``resolve_idle_reference``. These cover all three precedence
branches (conversation last-event ts → docker container state ts → created_at)
with injected timestamps, so no real Docker / no real clock is needed.

``sandbox_reaper`` is import-safe (stdlib only), so unlike the image-only
``test_idle_sandbox_reaper.py`` this suite also runs on the Mac:

    pytest tests/sandbox/test_sandbox_reaper.py -q
"""

import asyncio
from datetime import datetime, timedelta, timezone

from enum import Enum

import logging

from openhands.app_server.sandbox.sandbox_reaper import (
    DEFAULT_REAPER_ENABLED,
    DEFAULT_REAPER_IDLE_TTL_SEC,
    DEFAULT_REAPER_INTERVAL_SEC,
    DOCKER_STATE_TS_ATTR,
    ENABLED_ENV,
    IDLE_TTL_ENV,
    INTERVAL_ENV,
    REAPER_TASK_NAME,
    IdleAgeSource,
    IdleReference,
    ReaperConfig,
    ReaperTickSummary,
    SandboxActivity,
    maybe_start_reaper_task,
    reaper_loop,
    reaper_tick,
    resolve_idle_reference,
    resolve_reaper_config,
    resolve_reaper_enabled,
    resolve_reaper_idle_ttl_sec,
    resolve_reaper_interval_sec,
    sandbox_idle_age_seconds,
    should_reap,
    should_start_reaper,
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


# ===========================================================================
# T3 — the periodic reaper loop task (§4.1: enumerate → decide → delete → log)
# ===========================================================================
#
# Drive the async loop/tick with asyncio.run() inside sync test functions so no
# pytest-asyncio plugin is required (the rest of the suite is plain-sync too).


class _FakePage:
    """Stand-in for SandboxPage (only ``items`` + ``next_page_id``)."""

    def __init__(self, items, next_page_id=None):
        self.items = items
        self.next_page_id = next_page_id


class _IdSandbox(_FakeSandbox):
    """A _FakeSandbox that also carries an ``id`` (== container name)."""

    def __init__(self, sandbox_id, **kwargs):
        super().__init__(**kwargs)
        self.id = sandbox_id


class _FakeService:
    """Fake sandbox service: serves fixed pages and records delete calls.

    ``pages`` is a list of (items, next_page_id); ``search_sandboxes`` maps the
    integer ``page_id`` to an index. ``deleter`` (optional) overrides the delete
    result per id (return a bool, or raise to simulate a docker error).
    """

    def __init__(self, pages, *, deleter=None):
        self._pages = pages
        self._deleter = deleter
        self.deleted = []
        self.search_calls = 0

    async def search_sandboxes(self, page_id=None, limit=100):
        self.search_calls += 1
        idx = 0 if page_id is None else int(page_id)
        items, next_page_id = self._pages[idx]
        return _FakePage(items, next_page_id)

    async def delete_sandbox(self, sandbox_id):
        if self._deleter is not None:
            result = self._deleter(sandbox_id)  # may raise
            if result:
                self.deleted.append(sandbox_id)
            return result
        self.deleted.append(sandbox_id)
        return True


def _probe_from(status_by_id=None, event_ts_by_id=None):
    """Build an async activity_probe backed by per-id dicts."""
    status_by_id = status_by_id or {}
    event_ts_by_id = event_ts_by_id or {}

    async def _probe(sandbox):
        return SandboxActivity(
            last_event_ts=event_ts_by_id.get(sandbox.id),
            execution_status=status_by_id.get(sandbox.id),
        )

    return _probe


# --- only idle, non-active sandboxes are reaped; counts are correct ---------


def test_tick_reaps_only_idle_nonactive_and_counts():
    fresh = _IdSandbox('oh-fresh', created_at=_NOW - timedelta(minutes=5))
    idle = _IdSandbox('oh-idle', created_at=_NOW - timedelta(minutes=60))
    active = _IdSandbox('oh-active', created_at=_NOW - timedelta(minutes=90))
    idle2 = _IdSandbox('oh-idle2', created_at=_NOW - timedelta(minutes=120))

    service = _FakeService([([fresh, idle, active, idle2], None)])
    probe = _probe_from(status_by_id={'oh-active': _ExecStatus.RUNNING})

    summary = asyncio.run(
        reaper_tick(service, ttl=_TTL, now=_NOW, activity_probe=probe)
    )

    # Only the two genuinely-idle, non-active sandboxes are deleted.
    assert service.deleted == ['oh-idle', 'oh-idle2']
    assert summary.scanned == 4
    assert summary.idle == 3  # idle, active, idle2 are all past the TTL
    assert summary.reaped == 2
    assert summary.kept_active == 1  # active is past TTL but running → kept
    assert summary.errors == 0
    assert summary.reaped_ids == ['oh-idle', 'oh-idle2']


# --- a delete that raises is counted as an error WITHOUT aborting the tick --


def test_tick_delete_error_is_counted_and_tick_continues():
    idle_a = _IdSandbox('oh-a', created_at=_NOW - timedelta(minutes=60))
    idle_b = _IdSandbox('oh-b', created_at=_NOW - timedelta(minutes=60))

    def deleter(sandbox_id):
        if sandbox_id == 'oh-a':
            raise RuntimeError('docker daemon hiccup')
        return True

    service = _FakeService([([idle_a, idle_b], None)], deleter=deleter)

    summary = asyncio.run(reaper_tick(service, ttl=_TTL, now=_NOW))

    # oh-a raised, but the tick still went on to delete oh-b.
    assert service.deleted == ['oh-b']
    assert summary.scanned == 2
    assert summary.idle == 2
    assert summary.reaped == 1
    assert summary.errors == 1
    assert summary.error_ids == ['oh-a']


# --- delete returning False (already gone, §4.6) is benign, not an error -----


def test_tick_delete_returns_false_is_not_an_error():
    idle = _IdSandbox('oh-gone', created_at=_NOW - timedelta(minutes=60))
    service = _FakeService([([idle], None)], deleter=lambda _id: False)

    summary = asyncio.run(reaper_tick(service, ttl=_TTL, now=_NOW))

    assert service.deleted == []  # nothing recorded — delete reported gone
    assert summary.idle == 1
    assert summary.reaped == 0
    assert summary.errors == 0


# --- the page-iterator is followed to exhaustion via next_page_id -----------


def test_tick_follows_pagination():
    p0 = _IdSandbox('oh-p0', created_at=_NOW - timedelta(minutes=60))
    p1 = _IdSandbox('oh-p1', created_at=_NOW - timedelta(minutes=60))
    # Page 0 → next_page_id '1'; page 1 → terminal.
    service = _FakeService([([p0], '1'), ([p1], None)])

    summary = asyncio.run(reaper_tick(service, ttl=_TTL, now=_NOW))

    assert service.search_calls == 2
    assert summary.scanned == 2
    assert service.deleted == ['oh-p0', 'oh-p1']


# --- ttl <= 0 disables reaping entirely (§4.5) ------------------------------


def test_tick_ttl_zero_reaps_nothing():
    idle = _IdSandbox('oh-x', created_at=_NOW - timedelta(hours=10))
    service = _FakeService([([idle], None)])

    summary = asyncio.run(reaper_tick(service, ttl=0, now=_NOW))

    assert service.deleted == []
    assert summary.idle == 0
    assert summary.reaped == 0


# --- a probe that raises is counted as an error, tick continues -------------


def test_tick_probe_error_counted_and_tick_continues():
    a = _IdSandbox('oh-pa', created_at=_NOW - timedelta(minutes=60))
    b = _IdSandbox('oh-pb', created_at=_NOW - timedelta(minutes=60))
    service = _FakeService([([a, b], None)])

    async def probe(sandbox):
        if sandbox.id == 'oh-pa':
            raise RuntimeError('events store unreachable')
        return SandboxActivity()

    summary = asyncio.run(
        reaper_tick(service, ttl=_TTL, now=_NOW, activity_probe=probe)
    )

    assert summary.scanned == 2
    assert summary.errors == 1
    assert summary.error_ids == ['oh-pa']
    assert service.deleted == ['oh-pb']  # the good one still reaped


# --- summary formats to the greppable §4.1 tick line ------------------------


def test_summary_format_line():
    summary = ReaperTickSummary(
        scanned=7, idle=3, reaped=2, kept_active=1, errors=1
    )
    assert (
        summary.format()
        == 'reaper_tick: scanned=7 idle=3 reaped=2 kept_active=1 errors=1'
    )


# --- the loop runs ticks then sleeps; cancellation unwinds clean ------------


class _StopLoop(Exception):
    """Sentinel raised by the injected sleep to end a bounded test loop."""


def test_loop_runs_ticks_then_sleeps_until_stopped():
    idle = _IdSandbox('oh-loop', created_at=_NOW - timedelta(minutes=60))
    service = _FakeService([([idle], None)])
    sleeps = []

    async def fake_sleep(interval):
        sleeps.append(interval)
        if len(sleeps) >= 2:  # let exactly two ticks run, then stop
            raise _StopLoop

    async def run():
        try:
            await reaper_loop(
                service,
                ttl=_TTL,
                interval=300,
                now_fn=lambda: _NOW,
                sleep=fake_sleep,
            )
        except _StopLoop:
            pass

    asyncio.run(run())

    assert sleeps == [300, 300]
    # Two ticks each reaped the one idle sandbox (stateless fake → re-deleted).
    assert service.deleted == ['oh-loop', 'oh-loop']


def test_loop_continues_after_a_tick_raises():
    idle = _IdSandbox('oh-resilient', created_at=_NOW - timedelta(minutes=60))
    state = {'calls': 0}

    class _FlakyService(_FakeService):
        async def search_sandboxes(self, page_id=None, limit=100):
            state['calls'] += 1
            if state['calls'] == 1:
                raise RuntimeError('service down this tick')
            return await super().search_sandboxes(page_id=page_id, limit=limit)

    service = _FlakyService([([idle], None)])
    sleeps = []

    async def fake_sleep(interval):
        sleeps.append(interval)
        if len(sleeps) >= 2:  # tick1 (raised) + tick2 (ok), then stop
            raise _StopLoop

    async def run():
        try:
            await reaper_loop(
                service,
                ttl=_TTL,
                interval=60,
                now_fn=lambda: _NOW,
                sleep=fake_sleep,
            )
        except _StopLoop:
            pass

    asyncio.run(run())

    # First tick raised but the loop survived and the second tick reaped.
    assert len(sleeps) == 2
    assert service.deleted == ['oh-resilient']


def test_loop_cancellation_propagates():
    service = _FakeService([([], None)])

    async def run():
        task = asyncio.ensure_future(
            reaper_loop(service, ttl=_TTL, interval=300, now_fn=lambda: _NOW)
        )
        await asyncio.sleep(0)  # let the loop start + run its first tick
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            return 'cancelled'
        return 'not-cancelled'

    assert asyncio.run(run()) == 'cancelled'


# ===========================================================================
# T4 — config wiring (§4.5 env) + lifespan start decision
# ===========================================================================


class _SpawnRecorder:
    """Fake ``create_task``: records the coroutine + name, returns a sentinel."""

    def __init__(self):
        self.coro = None
        self.name = None
        self.task = object()

    def create_task(self, coro, name=None):
        self.coro = coro
        self.name = name
        return self.task


def _capture_loop_factory():
    """Fake ``loop_coro_factory`` capturing the args ``maybe_start_reaper_task``
    would hand ``reaper_loop`` — so no real coroutine is ever created."""
    captured = {}

    def factory(service, **kwargs):
        captured['service'] = service
        captured.update(kwargs)
        return 'LOOP_CORO'

    return captured, factory


# --- enabled + valid ttl → task started, ttl/interval honored ---------------


def test_maybe_start_when_enabled_and_valid_ttl():
    rec = _SpawnRecorder()
    captured, factory = _capture_loop_factory()
    cfg = ReaperConfig(enabled=True, idle_ttl_sec=1800.0, interval_sec=300.0)

    task = maybe_start_reaper_task(
        config=cfg,
        service='SVC',
        create_task=rec.create_task,
        loop_coro_factory=factory,
    )

    assert task is rec.task
    assert rec.coro == 'LOOP_CORO'
    assert rec.name == REAPER_TASK_NAME
    assert captured['service'] == 'SVC'
    # The configured TTL + interval are passed straight through to the loop.
    assert captured['ttl'] == 1800.0
    assert captured['interval'] == 300.0


# --- disabled → task NOT started --------------------------------------------


def test_maybe_start_not_started_when_disabled():
    rec = _SpawnRecorder()
    captured, factory = _capture_loop_factory()
    cfg = ReaperConfig(enabled=False, idle_ttl_sec=1800.0, interval_sec=300.0)

    task = maybe_start_reaper_task(
        config=cfg,
        service='SVC',
        create_task=rec.create_task,
        loop_coro_factory=factory,
    )

    assert task is None
    assert rec.coro is None
    assert captured == {}


# --- ttl <= 0 → task NOT started, with a warning (§4.5) ---------------------


def test_maybe_start_not_started_when_ttl_zero_warns(caplog):
    rec = _SpawnRecorder()
    captured, factory = _capture_loop_factory()
    cfg = ReaperConfig(enabled=True, idle_ttl_sec=0.0, interval_sec=300.0)

    with caplog.at_level(logging.WARNING):
        task = maybe_start_reaper_task(
            config=cfg,
            service='SVC',
            create_task=rec.create_task,
            loop_coro_factory=factory,
        )

    assert task is None
    assert rec.coro is None
    assert any(IDLE_TTL_ENV in r.getMessage() for r in caplog.records)


def test_maybe_start_not_started_when_ttl_negative():
    cfg = ReaperConfig(enabled=True, idle_ttl_sec=-5.0, interval_sec=300.0)
    assert (
        maybe_start_reaper_task(
            config=cfg, service='SVC', create_task=lambda *a, **k: 'T'
        )
        is None
    )


# --- should_start_reaper truth table ----------------------------------------


def test_should_start_reaper_truth_table():
    assert should_start_reaper(ReaperConfig(True, 1800.0, 300.0)) is True
    assert should_start_reaper(ReaperConfig(False, 1800.0, 300.0)) is False
    assert should_start_reaper(ReaperConfig(True, 0.0, 300.0)) is False
    assert should_start_reaper(ReaperConfig(True, -1.0, 300.0)) is False


# --- §4.5 config resolution from env ----------------------------------------


def test_resolve_config_defaults_when_env_absent(monkeypatch):
    for name in (ENABLED_ENV, IDLE_TTL_ENV, INTERVAL_ENV):
        monkeypatch.delenv(name, raising=False)
    cfg = resolve_reaper_config()
    assert cfg == ReaperConfig(
        DEFAULT_REAPER_ENABLED,
        DEFAULT_REAPER_IDLE_TTL_SEC,
        DEFAULT_REAPER_INTERVAL_SEC,
    )
    # PRD §4.5: the reaper is ON by default.
    assert cfg.enabled is True
    assert cfg.idle_ttl_sec == 1800.0
    assert cfg.interval_sec == 300.0


def test_resolve_config_reads_env(monkeypatch):
    monkeypatch.setenv(ENABLED_ENV, 'false')
    monkeypatch.setenv(IDLE_TTL_ENV, '60')
    monkeypatch.setenv(INTERVAL_ENV, '15')
    assert resolve_reaper_config() == ReaperConfig(False, 60.0, 15.0)


def test_resolve_enabled_truthy_and_falsy(monkeypatch):
    for v in ('1', 'true', 'TRUE', 'yes', 'on'):
        monkeypatch.setenv(ENABLED_ENV, v)
        assert resolve_reaper_enabled() is True
    for v in ('0', 'false', 'no', 'off'):
        monkeypatch.setenv(ENABLED_ENV, v)
        assert resolve_reaper_enabled() is False


def test_resolve_enabled_unrecognised_falls_back(monkeypatch):
    monkeypatch.setenv(ENABLED_ENV, 'maybe')
    assert resolve_reaper_enabled() is DEFAULT_REAPER_ENABLED


def test_resolve_ttl_invalid_falls_back_to_default(monkeypatch):
    monkeypatch.setenv(IDLE_TTL_ENV, 'not-a-number')
    assert resolve_reaper_idle_ttl_sec() == DEFAULT_REAPER_IDLE_TTL_SEC


def test_resolve_ttl_nonpositive_passed_through(monkeypatch):
    # A <= 0 TTL is passed through verbatim so should_start_reaper disables the
    # reaper with a warning rather than reaping everything (§4.5).
    monkeypatch.setenv(IDLE_TTL_ENV, '0')
    assert resolve_reaper_idle_ttl_sec() == 0.0
    monkeypatch.setenv(IDLE_TTL_ENV, '-30')
    assert resolve_reaper_idle_ttl_sec() == -30.0


def test_resolve_interval_nonpositive_falls_back(monkeypatch):
    # A non-positive sweep interval is meaningless → default with a warning.
    monkeypatch.setenv(INTERVAL_ENV, '0')
    assert resolve_reaper_interval_sec() == DEFAULT_REAPER_INTERVAL_SEC


def test_resolve_interval_invalid_falls_back(monkeypatch):
    monkeypatch.setenv(INTERVAL_ENV, 'soon')
    assert resolve_reaper_interval_sec() == DEFAULT_REAPER_INTERVAL_SEC
