"""Integration tests for T-AP2-MAR4 — category-C container hibernation.

Headline exit criterion from `.ralph/tracker.md`:
    "Hibernation loop in reconciler: idle detection (last-MCP-call timestamp
     per container), snapshot+stop after 10 min, wake-on-call via reverse
     proxy. Exit: integration test with fake clock advances time, asserts
     hibernation; second call wakes and serves."

Test plan:
  1. Register a synthetic per-user Marionette container as ACTIVE, with a
     FAKE CLOCK the test advances by hand.
  2. Advance the clock to 9 minutes idle → `run_idle_sweep()` does NOTHING
     (under the 10-minute Marionette window, PRD §9.5).
  3. Advance to 11 minutes idle → `run_idle_sweep()` HIBERNATES it: emulator
     snapshot + stop on the windows-bridge, then `docker stop`; state flips
     to HIBERNATED.
  4. The "second call" → `wake()` brings it back: `docker start` + emulator
     restart; state flips to ACTIVE — the container serves again.

Additional scoped tests cover:
  - Playwright's 15-minute window and its no-emulator path (PRD §4.5),
  - `note_call` resetting the idle timer,
  - a second idle sweep being a no-op (idempotency — a HIBERNATED container
    is not re-hibernated),
  - wake of an already-ACTIVE container (benign race) and of an unknown one,
  - `docker stop` failure keeping the container ACTIVE for retry,
  - `docker start` failure keeping the container HIBERNATED for retry,
  - an injected runner / bridge that THROWS converted to a failure record
    (the reconciler-no-raise contract),
  - emulator snapshot/start failures recorded but non-fatal,
  - adversarial `user_safe_id` rejected by `register` (T-AP-E5 guard),
  - deterministic ordering across a multi-container fleet.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest

from openhands.server.mcp_catalog.hibernation import (
    HibernationActionKind,
    HibernationManager,
    HibernationState,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── Fakes ───────────────────────────────────────────────────────────────────


@dataclass
class FakeDocker:
    """Records every `docker stop` / `docker start` shell-out.

    Return codes are independently settable; `stop_raises` / `start_raises`
    force the runner itself to throw — exercising the no-raise contract.
    """

    calls: list[list[str]] = field(default_factory=list)
    stop_returncode: int = 0
    stop_stderr: str = ''
    start_returncode: int = 0
    start_stderr: str = ''
    stop_raises: BaseException | None = None
    start_raises: BaseException | None = None

    def __call__(
        self,
        argv: list[str],
        *,
        cwd: Path | None = None,
        timeout: Any = None,
    ) -> CompletedRun:
        self.calls.append(list(argv))
        sub = argv[1] if len(argv) > 1 else ''
        if sub == 'stop':
            if self.stop_raises is not None:
                raise self.stop_raises
            return CompletedRun(self.stop_returncode, stderr=self.stop_stderr)
        if sub == 'start':
            if self.start_raises is not None:
                raise self.start_raises
            return CompletedRun(self.start_returncode, stderr=self.start_stderr)
        return CompletedRun(0)

    def stops(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'stop']

    def starts(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'start']


@dataclass
class FakeEmulatorBridge:
    """Records per-AVD emulator snapshot/stop/start calls (Marionette path)."""

    snapshotted: list[str] = field(default_factory=list)
    stopped: list[str] = field(default_factory=list)
    started: list[tuple[str, int]] = field(default_factory=list)
    snapshot_raises: BaseException | None = None
    stop_raises: BaseException | None = None
    start_raises: BaseException | None = None

    def snapshot_emulator(self, avd_name: str) -> None:
        self.snapshotted.append(avd_name)
        if self.snapshot_raises is not None:
            raise self.snapshot_raises

    def stop_emulator(self, avd_name: str) -> None:
        self.stopped.append(avd_name)
        if self.stop_raises is not None:
            raise self.stop_raises

    def start_emulator(self, avd_name: str, adb_port: int) -> None:
        self.started.append((avd_name, adb_port))
        if self.start_raises is not None:
            raise self.start_raises


class FakeClock:
    """A hand-advanced monotonic-seconds clock — '10 minutes' is exact."""

    def __init__(self, start: float = 0.0) -> None:
        self._now = float(start)

    def __call__(self) -> float:
        return self._now

    def advance(self, seconds: float) -> None:
        self._now += float(seconds)


# ─── Helpers ─────────────────────────────────────────────────────────────────


MAR_CONTAINER = 'oh-mcp-marionette-joseph-lewis'
MAR_AVD = 'AVD_joseph-lewis_Pixel6API34'
MAR_ADB_PORT = 5554
PW_CONTAINER = 'oh-mcp-playwright-joseph-lewis'

MINUTE = 60.0


def _register_marionette(mgr: HibernationManager) -> None:
    assert mgr.register(
        container_name=MAR_CONTAINER,
        mcp_name='marionette',
        user_safe_id='joseph-lewis',
        avd_name=MAR_AVD,
        adb_port=MAR_ADB_PORT,
    ) is None


def _register_playwright(mgr: HibernationManager) -> None:
    assert mgr.register(
        container_name=PW_CONTAINER,
        mcp_name='playwright',
        user_safe_id='joseph-lewis',
    ) is None


# ─── Headline test — the MAR4 exit criterion ─────────────────────────────────


def test_hibernate_after_idle_window_then_wake_serves() -> None:
    """The MAR4 exit criterion, end to end, on a fake clock.

    9 min idle → no hibernation. 11 min idle → emulator snapshot+stop +
    `docker stop` → HIBERNATED. `wake()` → `docker start` + emulator restart →
    ACTIVE; the container serves again and is not immediately re-hibernated.
    """
    clock = FakeClock(start=0.0)
    docker = FakeDocker()
    bridge = FakeEmulatorBridge()
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=bridge, clock=clock,
    )
    _register_marionette(mgr)
    assert mgr.snapshot() == {MAR_CONTAINER: HibernationState.ACTIVE}

    # 9 minutes idle — under the 10-minute Marionette window: nothing happens.
    clock.advance(9 * MINUTE)
    assert mgr.run_idle_sweep() == []
    assert docker.calls == []
    assert bridge.snapshotted == []
    assert mgr.get(MAR_CONTAINER).state is HibernationState.ACTIVE

    # 11 minutes idle — past the window: hibernate.
    clock.advance(2 * MINUTE)
    actions = mgr.run_idle_sweep()
    assert len(actions) == 1
    a = actions[0]
    assert a.kind is HibernationActionKind.HIBERNATE
    assert a.container_name == MAR_CONTAINER
    assert a.mcp_name == 'marionette'
    assert a.success is True
    assert a.idle_seconds == pytest.approx(11 * MINUTE)
    # Emulator snapshotted + stopped, THEN the container stopped.
    assert bridge.snapshotted == [MAR_AVD]
    assert bridge.stopped == [MAR_AVD]
    assert docker.stops() == [['docker', 'stop', MAR_CONTAINER]]
    assert mgr.get(MAR_CONTAINER).state is HibernationState.HIBERNATED

    # The "second call" — wake the container so the request can be served.
    clock.advance(30.0)
    wake = mgr.wake(MAR_CONTAINER)
    assert wake.kind is HibernationActionKind.WAKE
    assert wake.success is True
    assert docker.starts() == [['docker', 'start', MAR_CONTAINER]]
    assert bridge.started == [(MAR_AVD, MAR_ADB_PORT)]
    assert mgr.get(MAR_CONTAINER).state is HibernationState.ACTIVE

    # It serves: an idle sweep right after the wake does NOT re-hibernate it
    # (the wake refreshed the last-call timestamp).
    assert mgr.run_idle_sweep() == []
    assert mgr.get(MAR_CONTAINER).state is HibernationState.ACTIVE


# ─── Playwright path — 15-minute window, no emulator ─────────────────────────


def test_playwright_uses_15_minute_window_and_no_emulator() -> None:
    """Playwright hibernates at 15 min (PRD §4.5) and never touches the
    emulator bridge — it has no emulator."""
    clock = FakeClock()
    docker = FakeDocker()
    bridge = FakeEmulatorBridge()
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=bridge, clock=clock,
    )
    _register_playwright(mgr)

    # 11 minutes — past Marionette's window but under Playwright's 15 min.
    clock.advance(11 * MINUTE)
    assert mgr.run_idle_sweep() == []
    assert mgr.get(PW_CONTAINER).state is HibernationState.ACTIVE

    # 16 minutes idle — past the 15-minute window.
    clock.advance(5 * MINUTE)
    actions = mgr.run_idle_sweep()
    assert len(actions) == 1
    assert actions[0].success is True
    assert docker.stops() == [['docker', 'stop', PW_CONTAINER]]
    # No emulator involvement at all.
    assert bridge.snapshotted == []
    assert bridge.stopped == []
    assert mgr.get(PW_CONTAINER).state is HibernationState.HIBERNATED

    # Wake — `docker start` only, still no emulator.
    wake = mgr.wake(PW_CONTAINER)
    assert wake.success is True
    assert docker.starts() == [['docker', 'start', PW_CONTAINER]]
    assert bridge.started == []
    assert mgr.get(PW_CONTAINER).state is HibernationState.ACTIVE


# ─── Idle-timer reset ────────────────────────────────────────────────────────


def test_note_call_resets_idle_timer() -> None:
    """An MCP call (`note_call`) measured from a fresh `clock()` resets the
    idle window — a container called within the window is not hibernated."""
    clock = FakeClock()
    docker = FakeDocker()
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=FakeEmulatorBridge(), clock=clock,
    )
    _register_marionette(mgr)

    clock.advance(9 * MINUTE)
    assert mgr.note_call(MAR_CONTAINER) is True   # call at the 9-minute mark

    # 9 more minutes — but only 9 since the last call: still under the window.
    clock.advance(9 * MINUTE)
    assert mgr.run_idle_sweep() == []
    assert mgr.get(MAR_CONTAINER).state is HibernationState.ACTIVE

    # 11 minutes since the last call — now it hibernates.
    clock.advance(2 * MINUTE)
    actions = mgr.run_idle_sweep()
    assert len(actions) == 1 and actions[0].success is True
    assert mgr.get(MAR_CONTAINER).state is HibernationState.HIBERNATED


def test_note_call_for_unknown_container_returns_false() -> None:
    mgr = HibernationManager(
        docker_runner=FakeDocker(), emulator_bridge=FakeEmulatorBridge(),
        clock=FakeClock(),
    )
    assert mgr.note_call('oh-mcp-marionette-nobody') is False


# ─── Idempotency ─────────────────────────────────────────────────────────────


def test_second_idle_sweep_is_a_no_op() -> None:
    """A HIBERNATED container is skipped — the 60 s timer must not re-stop it."""
    clock = FakeClock()
    docker = FakeDocker()
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=FakeEmulatorBridge(), clock=clock,
    )
    _register_marionette(mgr)

    clock.advance(11 * MINUTE)
    assert len(mgr.run_idle_sweep()) == 1
    docker.calls.clear()

    # Second sweep, more time elapsed — the container is already hibernated.
    clock.advance(60 * MINUTE)
    assert mgr.run_idle_sweep() == []
    assert docker.calls == []
    assert mgr.get(MAR_CONTAINER).state is HibernationState.HIBERNATED


# ─── Wake edge cases ─────────────────────────────────────────────────────────


def test_wake_already_active_is_a_skip_that_still_serves() -> None:
    """A wake racing with a still-ACTIVE container is a benign no-op skip —
    `success=True` (it serves) — and it refreshes the idle timer."""
    clock = FakeClock()
    docker = FakeDocker()
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=FakeEmulatorBridge(), clock=clock,
    )
    _register_marionette(mgr)
    clock.advance(5 * MINUTE)

    action = mgr.wake(MAR_CONTAINER)
    assert action.kind is HibernationActionKind.SKIP_ALREADY_ACTIVE
    assert action.success is True
    assert docker.calls == []
    # The idle timer was refreshed by the wake.
    assert mgr.idle_seconds(MAR_CONTAINER) == pytest.approx(0.0)


def test_wake_unknown_container_is_a_skip() -> None:
    mgr = HibernationManager(
        docker_runner=FakeDocker(), emulator_bridge=FakeEmulatorBridge(),
        clock=FakeClock(),
    )
    action = mgr.wake('oh-mcp-marionette-ghost')
    assert action.kind is HibernationActionKind.SKIP_UNKNOWN_CONTAINER
    assert action.success is False


# ─── Failure handling — docker ───────────────────────────────────────────────


def test_docker_stop_failure_keeps_container_active_for_retry() -> None:
    """A container that will not stop is still live on its port — it stays
    ACTIVE so the next sweep retries it."""
    clock = FakeClock()
    docker = FakeDocker(stop_returncode=1, stop_stderr='container busy')
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=FakeEmulatorBridge(), clock=clock,
    )
    _register_marionette(mgr)

    clock.advance(11 * MINUTE)
    actions = mgr.run_idle_sweep()
    assert len(actions) == 1
    assert actions[0].kind is HibernationActionKind.HIBERNATE
    assert actions[0].success is False
    assert 'container busy' in (actions[0].error or '')
    assert mgr.get(MAR_CONTAINER).state is HibernationState.ACTIVE

    # The next sweep retries — still ACTIVE, still tries to hibernate.
    docker.stop_returncode = 0
    retry = mgr.run_idle_sweep()
    assert len(retry) == 1 and retry[0].success is True
    assert mgr.get(MAR_CONTAINER).state is HibernationState.HIBERNATED


def test_docker_start_failure_keeps_container_hibernated_for_retry() -> None:
    """A container that will not start stays HIBERNATED so a later call
    retries the wake."""
    clock = FakeClock()
    docker = FakeDocker()
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=FakeEmulatorBridge(), clock=clock,
    )
    _register_marionette(mgr)
    clock.advance(11 * MINUTE)
    mgr.run_idle_sweep()

    docker.start_returncode = 1
    docker.start_stderr = 'no such image layer'
    action = mgr.wake(MAR_CONTAINER)
    assert action.kind is HibernationActionKind.WAKE
    assert action.success is False
    assert 'no such image layer' in (action.error or '')
    assert mgr.get(MAR_CONTAINER).state is HibernationState.HIBERNATED

    # Retry — start succeeds this time.
    docker.start_returncode = 0
    retry = mgr.wake(MAR_CONTAINER)
    assert retry.success is True
    assert mgr.get(MAR_CONTAINER).state is HibernationState.ACTIVE


def test_runner_that_throws_is_converted_to_failure() -> None:
    """The reconciler-no-raise contract — a throwing runner becomes a
    `success=False` action, never an unhandled exception."""
    clock = FakeClock()
    docker = FakeDocker(stop_raises=RuntimeError('docker daemon unreachable'))
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=FakeEmulatorBridge(), clock=clock,
    )
    _register_marionette(mgr)

    clock.advance(11 * MINUTE)
    actions = mgr.run_idle_sweep()
    assert len(actions) == 1
    assert actions[0].success is False
    assert 'docker daemon unreachable' in (actions[0].error or '')
    assert mgr.get(MAR_CONTAINER).state is HibernationState.ACTIVE

    # And on the wake side.
    docker.stop_raises = None
    mgr.run_idle_sweep()  # hibernate cleanly
    docker.start_raises = RuntimeError('daemon gone again')
    wake = mgr.wake(MAR_CONTAINER)
    assert wake.success is False
    assert 'daemon gone again' in (wake.error or '')
    assert mgr.get(MAR_CONTAINER).state is HibernationState.HIBERNATED


# ─── Failure handling — emulator (non-fatal) ─────────────────────────────────


def test_emulator_snapshot_failure_is_non_fatal_but_recorded() -> None:
    """A failed emulator snapshot only means a colder wake — the RAM is still
    worth reclaiming, so the container is still HIBERNATED, with `success=False`
    so the failure is visible in logs."""
    clock = FakeClock()
    docker = FakeDocker()
    bridge = FakeEmulatorBridge(snapshot_raises=RuntimeError('bridge offline'))
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=bridge, clock=clock,
    )
    _register_marionette(mgr)

    clock.advance(11 * MINUTE)
    actions = mgr.run_idle_sweep()
    assert len(actions) == 1
    assert actions[0].success is False
    assert 'emulator snapshot failed' in (actions[0].error or '')
    # docker stop STILL happened — the container is hibernated.
    assert docker.stops() == [['docker', 'stop', MAR_CONTAINER]]
    assert mgr.get(MAR_CONTAINER).state is HibernationState.HIBERNATED


def test_emulator_start_failure_on_wake_is_non_fatal_but_recorded() -> None:
    """A failed emulator restart leaves the container up (ACTIVE) — a later
    call can retry the emulator — but the wake records `success=False`."""
    clock = FakeClock()
    docker = FakeDocker()
    bridge = FakeEmulatorBridge(start_raises=RuntimeError('avd locked'))
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=bridge, clock=clock,
    )
    _register_marionette(mgr)
    clock.advance(11 * MINUTE)
    mgr.run_idle_sweep()

    wake = mgr.wake(MAR_CONTAINER)
    assert wake.kind is HibernationActionKind.WAKE
    assert wake.success is False
    assert 'emulator start failed' in (wake.error or '')
    assert docker.starts() == [['docker', 'start', MAR_CONTAINER]]
    assert mgr.get(MAR_CONTAINER).state is HibernationState.ACTIVE


def test_default_noop_emulator_bridge_makes_marionette_hibernate_fail() -> None:
    """With no emulator bridge wired, a Marionette hibernate fails loudly
    (snapshot raises) — never a silent no-op — but `docker stop` still runs."""
    clock = FakeClock()
    docker = FakeDocker()
    mgr = HibernationManager(docker_runner=docker, clock=clock)  # default bridge
    _register_marionette(mgr)

    clock.advance(11 * MINUTE)
    actions = mgr.run_idle_sweep()
    assert len(actions) == 1
    assert actions[0].success is False
    assert 'EmulatorBridge not configured' in (actions[0].error or '')
    assert docker.stops() == [['docker', 'stop', MAR_CONTAINER]]


# ─── Registration hardening ──────────────────────────────────────────────────


@pytest.mark.parametrize(
    'bad_id',
    ['.', '..', '../etc', 'a/b', 'a\\b', '', '-leading', 'with space',
     'under_score', 'x' * 33],
)
def test_register_rejects_adversarial_user_safe_id(bad_id: str) -> None:
    """A malformed identity must never enter the hibernation registry
    (defence-in-depth, T-AP-E5)."""
    mgr = HibernationManager(
        docker_runner=FakeDocker(), emulator_bridge=FakeEmulatorBridge(),
        clock=FakeClock(),
    )
    action = mgr.register(
        container_name=f'oh-mcp-marionette-{bad_id}',
        mcp_name='marionette',
        user_safe_id=bad_id,
    )
    assert action is not None
    assert action.kind is HibernationActionKind.SKIP_INVALID_USER_SAFE_ID
    assert action.success is False
    assert mgr.snapshot() == {}


def test_register_is_idempotent_and_refreshes_timer() -> None:
    """Re-registering a known container refreshes its idle timer without
    resetting state or creating a duplicate entry."""
    clock = FakeClock()
    mgr = HibernationManager(
        docker_runner=FakeDocker(), emulator_bridge=FakeEmulatorBridge(),
        clock=clock,
    )
    _register_marionette(mgr)
    clock.advance(8 * MINUTE)
    # Re-register — refreshes last_call_at to now.
    _register_marionette(mgr)
    assert len(mgr.snapshot()) == 1
    assert mgr.idle_seconds(MAR_CONTAINER) == pytest.approx(0.0)


def test_deregister_drops_the_container() -> None:
    mgr = HibernationManager(
        docker_runner=FakeDocker(), emulator_bridge=FakeEmulatorBridge(),
        clock=FakeClock(),
    )
    _register_marionette(mgr)
    assert mgr.deregister(MAR_CONTAINER) is True
    assert mgr.snapshot() == {}
    # Idempotent — a second deregister is a harmless False.
    assert mgr.deregister(MAR_CONTAINER) is False


# ─── Multi-container fleet ───────────────────────────────────────────────────


def test_idle_sweep_is_deterministic_and_only_idle_containers_hibernate() -> None:
    """A mixed fleet: only containers past their window hibernate, and the
    actions come back sorted by container name."""
    clock = FakeClock()
    docker = FakeDocker()
    bridge = FakeEmulatorBridge()
    mgr = HibernationManager(
        docker_runner=docker, emulator_bridge=bridge, clock=clock,
    )
    # Three containers registered at t=0.
    assert mgr.register(
        container_name='oh-mcp-marionette-brother', mcp_name='marionette',
        user_safe_id='brother', avd_name='AVD_brother_Pixel6API34',
        adb_port=5556,
    ) is None
    _register_marionette(mgr)        # oh-mcp-marionette-joseph-lewis
    _register_playwright(mgr)        # oh-mcp-playwright-joseph-lewis

    # 11 minutes idle for all — but joseph's Marionette gets a call at +10 min.
    clock.advance(10 * MINUTE)
    mgr.note_call(MAR_CONTAINER)
    clock.advance(1 * MINUTE)

    actions = mgr.run_idle_sweep()
    # brother's Marionette (11 min idle) hibernates; joseph's Marionette
    # (1 min idle) does not; joseph's Playwright (11 min, under 15) does not.
    assert [a.container_name for a in actions] == ['oh-mcp-marionette-brother']
    assert actions[0].success is True
    assert mgr.snapshot() == {
        'oh-mcp-marionette-brother': HibernationState.HIBERNATED,
        MAR_CONTAINER: HibernationState.ACTIVE,
        PW_CONTAINER: HibernationState.ACTIVE,
    }


def test_idle_seconds_unknown_container_is_none() -> None:
    mgr = HibernationManager(
        docker_runner=FakeDocker(), emulator_bridge=FakeEmulatorBridge(),
        clock=FakeClock(),
    )
    assert mgr.idle_seconds('oh-mcp-playwright-nobody') is None
