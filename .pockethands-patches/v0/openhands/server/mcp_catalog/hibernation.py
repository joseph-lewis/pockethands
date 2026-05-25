"""Idle hibernation for category-C per-user containers (T-AP2-MAR4, PRD §9.5).

Category-C MCPs (Playwright, Marionette) get ONE container PER OPT-IN USER
(provisioned by RC3c, `per_user_category_c_actions.py`). Those containers are
heavy — a Marionette container is bound to a ~2 GB Android emulator on the
Windows host; a Playwright container holds a headless browser at ~250 MB. An
*idle* one wastes that RAM. PRD §9.5 / §4.5 / §4.6 specify hibernation:

  - If no MCP call hits a user's container for the idle window
    (Marionette 10 min — PRD §9.5; Playwright 15 min — PRD §4.5), the
    reconciler snapshots the emulator (Marionette only), stops the emulator,
    and `docker stop`s the container. State is preserved on disk, not lost.
  - The NEXT call to that user's MCP URL is intercepted by the runtime's
    reverse proxy, which sees "user opted in but container down" and calls
    `wake()` — `docker start` the container + restart the emulator from its
    snapshot — then relays the request once warm (~8 s cold-start, PRD §9.5).

This module ships the hibernation state machine: `HibernationManager` tracks a
last-MCP-call timestamp per container, `run_idle_sweep()` is the pass the
reconciler's 60 s timer calls, and `wake()` is the function the reverse proxy
calls on a cold-call. The reverse proxy itself is OpenHands-runtime routing
infrastructure and is OUT OF SCOPE for this task (mirrors RC3c's documented
scope boundary — RC3c provisions the container, MAR4 owns its lifecycle, the
proxy that *routes* to it is runtime plumbing). MAR4 ships everything needed
to drive hibernation deterministically and proves it with a fake clock.

Side effects go through two injectable seams so the integration test needs no
live docker daemon and no live emulator:
  - `DockerRunner` (shared with `reconciler.py`) — `docker stop` / `docker
    start` of the container.
  - `EmulatorBridge` — `snapshot` / `stop` / `start` of the per-user Android
    emulator on the Windows host. Production wires the windows-bridge HTTP
    client (T-AP2-MAR2 `/emulator/snapshot`, `/emulator/stop`,
    `/emulator/start`); tests inject a recorder. Only Marionette uses this
    seam — Playwright has no emulator.

The clock is the `clock` seam — a zero-arg callable returning a monotonically
increasing float of seconds. Production passes `time.monotonic`; the
integration test passes a `FakeClock` it advances by hand, so "10 minutes
elapse" is instantaneous and exact (PRD MAR4 exit criterion: "integration test
with fake clock advances time").

NEVER raises out of `run_idle_sweep()` / `wake()` — every failure, including an
injected `DockerRunner` / `EmulatorBridge` that itself throws, becomes a
`HibernationAction` with `success=False`. This mirrors Part 1's reconciler
contract (PRD §10 T-AP-G3): the 60 s timer must never see an unhandled
exception. State transitions are conservative: a container only flips to
`HIBERNATED` once `docker stop` actually succeeded, and only flips back to
`ACTIVE` once `docker start` actually succeeded — a failed emulator
snapshot/stop is recorded but non-fatal (a missed snapshot only means a colder
wake, not a wedged container; the RAM is still worth reclaiming).

Hardening: `user_safe_id` is re-validated on `register()` (defence-in-depth,
T-AP-E5) — an id that does not match `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` is
refused so a malformed identity can never enter the hibernation registry. The
manager issues no filesystem operations itself (`docker stop`/`start` take an
opaque container name, the emulator seam takes a validated AVD name), so this
is a registry-cleanliness guard rather than a path-traversal sink.
"""
from __future__ import annotations

import logging
import time
from dataclasses import dataclass, field
from enum import Enum
from typing import Callable, Protocol

from .per_user_category_c_actions import CATEGORY_C_MCPS, SAFE_ID_RE
from .reconciler import DockerRunner, real_docker_runner

logger = logging.getLogger(__name__)


# ─── Constants ───────────────────────────────────────────────────────────────


# Per-MCP idle windows in seconds. Marionette 10 min (PRD §9.5), Playwright
# 15 min (PRD §4.5). A category-C MCP not listed here falls back to the
# Marionette window — the stricter (sooner-to-reclaim) of the two.
DEFAULT_IDLE_THRESHOLDS_SECONDS: dict[str, float] = {
    'marionette': 600.0,
    'playwright': 900.0,
}
_FALLBACK_IDLE_SECONDS = 600.0

# A zero-arg monotonic-seconds clock. Production: `time.monotonic`. Tests pass
# a hand-advanced fake so the 10-minute window elapses instantly and exactly.
Clock = Callable[[], float]


# ─── State + action vocabulary ───────────────────────────────────────────────


class HibernationState(str, Enum):
    """Lifecycle state of one tracked per-user category-C container."""

    ACTIVE = 'active'        # container running, emulator (if any) running
    HIBERNATED = 'hibernated'  # container `docker stop`ped, emulator snapshot+stopped


class HibernationActionKind(str, Enum):
    HIBERNATE = 'hibernate'
    WAKE = 'wake'
    SKIP_ALREADY_ACTIVE = 'skip_already_active'
    SKIP_UNKNOWN_CONTAINER = 'skip_unknown_container'
    SKIP_INVALID_USER_SAFE_ID = 'skip_invalid_user_safe_id'


@dataclass(frozen=True)
class HibernationAction:
    """One audited hibernate/wake operation. Tests assert ordered lists."""

    kind: HibernationActionKind
    container_name: str
    mcp_name: str
    user_safe_id: str
    idle_seconds: float | None = None
    success: bool = True
    error: str | None = None


# ─── Emulator-lifecycle seam (Marionette only) ───────────────────────────────


class EmulatorBridge(Protocol):
    """Snapshot/stop/start of a per-user Android emulator on the Windows host.

    Production wires the windows-bridge HTTP client (T-AP2-MAR2) — `snapshot`
    → `POST /emulator/snapshot`, `stop` → `POST /emulator/stop`, `start` →
    `POST /emulator/start`. Tests inject a recorder. Structural protocol: the
    same windows-bridge client object can satisfy BOTH this protocol and
    RC3c's `WindowsBridgeCaller` (clone/delete). Only Marionette containers
    call this seam — Playwright has no emulator.
    """

    def snapshot_emulator(self, avd_name: str) -> None: ...
    def stop_emulator(self, avd_name: str) -> None: ...
    def start_emulator(self, avd_name: str, adb_port: int) -> None: ...


class _NoopEmulatorBridge:
    """Default for runtimes that don't wire the windows-bridge.

    Raises on every call so a Marionette hibernate/wake with no bridge fails
    loudly (a `success=False` action), never silently no-ops. A Playwright-only
    deployment never reaches these methods.
    """

    def snapshot_emulator(self, avd_name: str) -> None:
        raise RuntimeError(
            'EmulatorBridge not configured — wire a real or fake bridge into '
            'HibernationManager.emulator_bridge before hibernating Marionette.'
        )

    def stop_emulator(self, avd_name: str) -> None:
        raise RuntimeError('EmulatorBridge not configured (stop_emulator)')

    def start_emulator(self, avd_name: str, adb_port: int) -> None:
        raise RuntimeError('EmulatorBridge not configured (start_emulator)')


# ─── Tracked container ───────────────────────────────────────────────────────


@dataclass
class ContainerActivity:
    """Liveness bookkeeping for one per-user category-C container.

    `last_call_at` is a `clock()` reading — the moment the most recent MCP
    call (or `wake`) touched the container. `run_idle_sweep` compares it
    against `clock()` to decide hibernation. `avd_name` / `adb_port` are set
    for Marionette (carried from RC3c's `AvdInfo`) and `None` for Playwright.
    """

    container_name: str
    mcp_name: str
    user_safe_id: str
    last_call_at: float
    state: HibernationState = HibernationState.ACTIVE
    avd_name: str | None = None
    adb_port: int | None = None


# ─── Manager ─────────────────────────────────────────────────────────────────


@dataclass
class HibernationManager:
    """Idle-detection + hibernate/wake state machine for category-C containers.

    Lifecycle:
      1. RC3c creates a per-user container → caller `register()`s it here
         (ACTIVE, `last_call_at = clock()`).
      2. Every MCP call routed to that container → `note_call()` refreshes
         `last_call_at`.
      3. The reconciler's 60 s timer → `run_idle_sweep()` hibernates every
         ACTIVE container idle past its MCP's window.
      4. A call arriving for a HIBERNATED container → the reverse proxy →
         `wake()` brings it back ACTIVE and the request is relayed.
      5. RC3c removes the container on opt-out → caller `deregister()`s it.

    `_registry` is mutated in place — tests run `run_idle_sweep()` twice on the
    same manager to assert idempotency (a hibernated container is not
    re-hibernated).
    """

    docker_runner: DockerRunner = real_docker_runner
    emulator_bridge: EmulatorBridge = field(default_factory=_NoopEmulatorBridge)
    clock: Clock = time.monotonic
    idle_thresholds: dict[str, float] = field(
        default_factory=lambda: dict(DEFAULT_IDLE_THRESHOLDS_SECONDS)
    )
    _registry: dict[str, ContainerActivity] = field(default_factory=dict)

    # ── Registry maintenance ────────────────────────────────────────────────

    def register(
        self,
        *,
        container_name: str,
        mcp_name: str,
        user_safe_id: str,
        avd_name: str | None = None,
        adb_port: int | None = None,
    ) -> HibernationAction | None:
        """Track a freshly-provisioned per-user container as ACTIVE.

        Returns `None` on success, or a `SKIP_INVALID_USER_SAFE_ID` action if
        `user_safe_id` is not already a safe id (defence-in-depth, T-AP-E5 — a
        malformed identity never enters the registry). Idempotent: re-register
        of a known container refreshes `last_call_at` without resetting state.
        """
        if not isinstance(user_safe_id, str) or not SAFE_ID_RE.match(user_safe_id):
            logger.warning(
                'hibernation register rejected unsafe user_safe_id=%r '
                'container=%s', user_safe_id, container_name,
            )
            return HibernationAction(
                kind=HibernationActionKind.SKIP_INVALID_USER_SAFE_ID,
                container_name=container_name,
                mcp_name=mcp_name,
                user_safe_id=str(user_safe_id),
                success=False,
                error=f'rejected user_safe_id {user_safe_id!r}',
            )
        now = self.clock()
        existing = self._registry.get(container_name)
        if existing is not None:
            existing.last_call_at = now
            return None
        self._registry[container_name] = ContainerActivity(
            container_name=container_name,
            mcp_name=mcp_name,
            user_safe_id=user_safe_id,
            last_call_at=now,
            state=HibernationState.ACTIVE,
            avd_name=avd_name,
            adb_port=adb_port,
        )
        logger.info(
            'hibernation registered container=%s mcp=%s user=%s',
            container_name, mcp_name, user_safe_id,
        )
        return None

    def deregister(self, container_name: str) -> bool:
        """Drop a container from tracking (RC3c opt-out removal).

        Returns True if the container was tracked. Idempotent.
        """
        return self._registry.pop(container_name, None) is not None

    def note_call(self, container_name: str) -> bool:
        """Record that an MCP call just touched `container_name`.

        Refreshes `last_call_at` to `clock()` so the next idle sweep measures
        from now. Returns True if the container is tracked, False otherwise.
        Does NOT change state — a call arriving for a HIBERNATED container is
        the reverse proxy's cue to call `wake()`, not this method's job.
        """
        act = self._registry.get(container_name)
        if act is None:
            return False
        act.last_call_at = self.clock()
        return True

    # ── Read-only views (admin / tests) ─────────────────────────────────────

    def get(self, container_name: str) -> ContainerActivity | None:
        return self._registry.get(container_name)

    def snapshot(self) -> dict[str, HibernationState]:
        """Container-name → current state. Used by the admin view + tests."""
        return {c: a.state for c, a in self._registry.items()}

    def idle_seconds(self, container_name: str) -> float | None:
        """Seconds since the last call for a tracked container, else None."""
        act = self._registry.get(container_name)
        if act is None:
            return None
        return self.clock() - act.last_call_at

    def _threshold_for(self, mcp_name: str) -> float:
        return self.idle_thresholds.get(mcp_name, _FALLBACK_IDLE_SECONDS)

    # ── The idle sweep (reconciler 60 s timer) ──────────────────────────────

    def run_idle_sweep(self) -> list[HibernationAction]:
        """Hibernate every ACTIVE container idle past its MCP's window.

        Called by the reconciler's 60 s timer. Returns the ordered list of
        `HIBERNATE` actions performed (containers sorted by name for
        determinism). A HIBERNATED container is skipped silently — that is what
        makes a second sweep with no new calls a no-op (idempotency). NEVER
        raises: any helper exception is captured as a `success=False` action.
        """
        now = self.clock()
        actions: list[HibernationAction] = []
        for container_name in sorted(self._registry):
            act = self._registry[container_name]
            if act.state is not HibernationState.ACTIVE:
                continue
            idle = now - act.last_call_at
            if idle < self._threshold_for(act.mcp_name):
                continue
            try:
                actions.append(self._hibernate(act, idle))
            except Exception as exc:  # noqa: BLE001 — sweep must never raise
                actions.append(HibernationAction(
                    kind=HibernationActionKind.HIBERNATE,
                    container_name=container_name,
                    mcp_name=act.mcp_name,
                    user_safe_id=act.user_safe_id,
                    idle_seconds=idle,
                    success=False,
                    error=f'unexpected exception in hibernate: '
                          f'{type(exc).__name__}: {exc}'[-200:],
                ))
        self._log_summary('idle_sweep', actions)
        return actions

    def _hibernate(self, act: ContainerActivity, idle: float) -> HibernationAction:
        """Snapshot the emulator (Marionette), stop it, then `docker stop`.

        The container flips to HIBERNATED only if `docker stop` SUCCEEDS — a
        container that would not stop is still live on its port, so it stays
        ACTIVE for the next sweep to retry. Emulator snapshot/stop failures are
        recorded but non-fatal (a missed snapshot only means a colder wake; the
        RAM is still worth reclaiming), so the hibernate proceeds with
        `success=False` attached.
        """
        errors: list[str] = []

        # ── Marionette: snapshot then stop the emulator on the Windows host ──
        if act.mcp_name == 'marionette' and act.avd_name is not None:
            try:
                self.emulator_bridge.snapshot_emulator(act.avd_name)
            except Exception as exc:  # noqa: BLE001 — bridge may raise anything
                errors.append(
                    f'emulator snapshot failed: '
                    f'{type(exc).__name__}: {str(exc)[-120:]}'
                )
            try:
                self.emulator_bridge.stop_emulator(act.avd_name)
            except Exception as exc:  # noqa: BLE001 — bridge may raise anything
                errors.append(
                    f'emulator stop failed: '
                    f'{type(exc).__name__}: {str(exc)[-120:]}'
                )

        # ── docker stop the container — FATAL if it does not succeed ─────────
        try:
            stopped = self.docker_runner(
                ['docker', 'stop', act.container_name], timeout=60,
            )
        except Exception as exc:  # noqa: BLE001 — no-raise contract
            return self._hibernate_failed(
                act, idle,
                f'docker stop runner raised: '
                f'{type(exc).__name__}: {str(exc)[-160:]}',
            )
        if stopped.returncode != 0:
            return self._hibernate_failed(
                act, idle,
                f'docker stop failed rc={stopped.returncode}: '
                f'{(stopped.stderr or stopped.stdout or "")[-160:]} — '
                f'container kept ACTIVE for retry',
            )

        act.state = HibernationState.HIBERNATED
        return HibernationAction(
            kind=HibernationActionKind.HIBERNATE,
            container_name=act.container_name,
            mcp_name=act.mcp_name,
            user_safe_id=act.user_safe_id,
            idle_seconds=idle,
            success=not errors,
            error='; '.join(errors) if errors else None,
        )

    @staticmethod
    def _hibernate_failed(
        act: ContainerActivity, idle: float, error: str,
    ) -> HibernationAction:
        """A hibernate whose `docker stop` did not land — state stays ACTIVE."""
        return HibernationAction(
            kind=HibernationActionKind.HIBERNATE,
            container_name=act.container_name,
            mcp_name=act.mcp_name,
            user_safe_id=act.user_safe_id,
            idle_seconds=idle,
            success=False,
            error=error[-260:],
        )

    # ── Wake-on-call (reverse proxy) ────────────────────────────────────────

    def wake(self, container_name: str) -> HibernationAction:
        """Bring a hibernated container back so the pending call can be served.

        Called by the runtime's reverse proxy when a request arrives for a
        container it finds down. `docker start`s the container, then restarts
        the emulator from its snapshot (Marionette only). The container flips
        to ACTIVE only if `docker start` SUCCEEDS. An emulator restart failure
        is recorded but non-fatal — the container is up, so the state is ACTIVE
        and a subsequent call can retry the emulator.

        Returns the audited `WAKE` action. If the container is already ACTIVE
        (a benign race — a call arrived before the proxy noticed), this
        refreshes `last_call_at` and returns `SKIP_ALREADY_ACTIVE` with
        `success=True` (the container still serves). An unknown container
        yields `SKIP_UNKNOWN_CONTAINER`. NEVER raises.
        """
        act = self._registry.get(container_name)
        if act is None:
            logger.warning('hibernation wake: unknown container=%s', container_name)
            return HibernationAction(
                kind=HibernationActionKind.SKIP_UNKNOWN_CONTAINER,
                container_name=container_name,
                mcp_name='',
                user_safe_id='',
                success=False,
                error=f'wake requested for untracked container {container_name!r}',
            )

        if act.state is HibernationState.ACTIVE:
            act.last_call_at = self.clock()
            return HibernationAction(
                kind=HibernationActionKind.SKIP_ALREADY_ACTIVE,
                container_name=container_name,
                mcp_name=act.mcp_name,
                user_safe_id=act.user_safe_id,
                success=True,
            )

        try:
            action = self._wake(act)
        except Exception as exc:  # noqa: BLE001 — wake must never raise
            action = HibernationAction(
                kind=HibernationActionKind.WAKE,
                container_name=container_name,
                mcp_name=act.mcp_name,
                user_safe_id=act.user_safe_id,
                success=False,
                error=f'unexpected exception in wake: '
                      f'{type(exc).__name__}: {exc}'[-200:],
            )
        self._log_summary('wake', [action])
        return action

    def _wake(self, act: ContainerActivity) -> HibernationAction:
        """`docker start` the container, then restart its emulator.

        The container flips to ACTIVE only if `docker start` SUCCEEDS — a
        container that would not start stays HIBERNATED so a later call retries.
        """
        try:
            started = self.docker_runner(
                ['docker', 'start', act.container_name], timeout=120,
            )
        except Exception as exc:  # noqa: BLE001 — no-raise contract
            return HibernationAction(
                kind=HibernationActionKind.WAKE,
                container_name=act.container_name,
                mcp_name=act.mcp_name,
                user_safe_id=act.user_safe_id,
                success=False,
                error=f'docker start runner raised: '
                      f'{type(exc).__name__}: {str(exc)[-160:]}'[-260:],
            )
        if started.returncode != 0:
            return HibernationAction(
                kind=HibernationActionKind.WAKE,
                container_name=act.container_name,
                mcp_name=act.mcp_name,
                user_safe_id=act.user_safe_id,
                success=False,
                error=f'docker start failed rc={started.returncode}: '
                      f'{(started.stderr or started.stdout or "")[-160:]} — '
                      f'container kept HIBERNATED for retry'[-260:],
            )

        # Container is up — restart the emulator from snapshot (Marionette).
        errors: list[str] = []
        if (
            act.mcp_name == 'marionette'
            and act.avd_name is not None
            and act.adb_port is not None
        ):
            try:
                self.emulator_bridge.start_emulator(act.avd_name, act.adb_port)
            except Exception as exc:  # noqa: BLE001 — bridge may raise anything
                errors.append(
                    f'emulator start failed: '
                    f'{type(exc).__name__}: {str(exc)[-120:]}'
                )

        act.state = HibernationState.ACTIVE
        act.last_call_at = self.clock()
        return HibernationAction(
            kind=HibernationActionKind.WAKE,
            container_name=act.container_name,
            mcp_name=act.mcp_name,
            user_safe_id=act.user_safe_id,
            success=not errors,
            error='; '.join(errors) if errors else None,
        )

    # ── Logging ─────────────────────────────────────────────────────────────

    @staticmethod
    def _log_summary(phase: str, actions: list[HibernationAction]) -> None:
        failed = [a for a in actions if not a.success]
        for a in failed:
            logger.warning(
                'hibernation_action_failed phase=%s kind=%s container=%s '
                'mcp=%s user=%s error=%s',
                phase, a.kind.value, a.container_name, a.mcp_name,
                a.user_safe_id, a.error,
            )
        by_kind: dict[str, int] = {}
        for a in actions:
            by_kind[a.kind.value] = by_kind.get(a.kind.value, 0) + 1
        logger.info(
            'hibernation_%s_summary total=%d succeeded=%d failed=%d %s',
            phase, len(actions), len(actions) - len(failed), len(failed),
            ' '.join(f'{k}={v}' for k, v in sorted(by_kind.items())) or 'no_actions',
        )


# Re-export so callers `from .hibernation import CATEGORY_C_MCPS` without also
# importing the RC3c module — MAR4's hibernation scope is exactly those MCPs.
__all__ = [
    'CATEGORY_C_MCPS',
    'Clock',
    'ContainerActivity',
    'DEFAULT_IDLE_THRESHOLDS_SECONDS',
    'EmulatorBridge',
    'HibernationAction',
    'HibernationActionKind',
    'HibernationManager',
    'HibernationState',
]
