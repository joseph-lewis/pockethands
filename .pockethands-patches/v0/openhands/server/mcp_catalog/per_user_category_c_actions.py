"""Category-C per-user container actions (T-AP2-RC3c, PRD §4.5 + §4.6 + §8).

RC1 (`per_user_desired_state.py`) builds the READ-ONLY desired-state list.
RC3a (`per_user_category_a_actions.py`) wired the category-A (knowledge-state)
actions; RC3b (`per_user_category_b_actions.py`) the category-B (DBMCP) layer.
This module is the category-C layer: it consumes the `PerUserContainerEntry`
items, diffs them against the containers that already exist, and applies
create/remove actions in deterministic order.

Scope is strictly category C — Playwright and Marionette, the two
stateful-session-scoped tools. PRD §2:

  Container model
    ONE container PER OPT-IN USER. A browser tab / emulator screen is
    single-tenant — concurrent commands from two users race. So every opt-in
    user gets their own container: `oh-mcp-playwright-${user_safe_id}` /
    `oh-mcp-marionette-${user_safe_id}`.

  create
    Allocate a host port from the MCP's port pool (Playwright 6000-6099,
    Marionette 6100-6199 — PRD §4.5/§4.6 catalog `port_allocation.range`),
    `mkdir` the per-user volume dir, then `docker run -d` the container
    publishing the allocated port on loopback only. For Marionette the
    per-user resource ALSO includes a dedicated Android AVD on the Windows
    host (PRD §4.6 — one AVD per user prevents lock conflicts); RC3c clones
    it via the `WindowsBridgeCaller` seam BEFORE launching the container, and
    threads the emulator's adb device into the container env. If ANY step
    after the AVD clone fails, the just-cloned AVD is rolled back (best-effort
    `delete_avd`) so a failed create leaves no orphaned emulator state.

  remove
    On opt-out: `docker rm -f` the container, then — only on success —
    delete the per-user volume dir, delete the Marionette AVD via the bridge,
    and release the port. PRD §4.5/§4.6 cleanup strategy is
    `hard_delete_immediate` — browser/emulator state is ephemeral, there is
    no 7-day archive. If `docker rm -f` does NOT succeed the container may
    still be live on its port, so the port + volume + state are kept for the
    next pass to retry.

Dynamic port allocation uses the `PortAllocator` seam shared with RC3b — RC3c
holds one `RangePortAllocator` per MCP (each over that MCP's pool). On a cold
boot, `inspect_existing_state` recovers the published host port of every live
container from `docker ps`, and `apply_category_c_actions` `reserve()`s those
ports in the allocators BEFORE the create phase — so an allocation after a
reconciler restart never collides with a container that is already bound to a
port. The production flock-backed `/data/openhands/mcp-ports.json` registry is
T-AP2-RC5 and will drop in via the same `PortAllocator` protocol unchanged.

DELIBERATE SCOPE BOUNDARY: RC3c provisions the container + port + volume +
(Marionette) AVD. It does NOT start/stop/hibernate the emulator — emulator
lifecycle (idle hibernation, snapshot-on-idle, wake-on-call) is T-AP2-MAR4,
and the 3-concurrent-emulator capacity ceiling is T-AP2-MAR5. RC3c stays the
pure "ensure the container exists / ensure it is gone" reconciler layer, in
line with the tracker exit criterion (per-user containers, unique ports).

The function NEVER raises out. Every failure — including an injected
`DockerRunner` or `WindowsBridgeCaller` that itself throws — becomes an
`ActionRecord` with `success=False`. This mirrors Part 1's reconciler
contract (PRD §10 T-AP-G3): the 60s timer must never see an unhandled
exception. Failed actions are also logged at WARNING level with the port /
volume / AVD identifiers attached so a port collision or a leaked AVD is
diagnosable from production logs alone.

Hardening: `user_safe_id` is re-validated here (defence-in-depth) per the
T-AP-E5 lesson — on BOTH the create path AND the remove path. This layer
VALIDATES and REJECTS — it does NOT normalise: the per-user volume path
`${data_root}/${user_safe_id}` would let a `.` / `..` / `/` / `\\`-bearing id
escape the data root (the remove path `shutil.rmtree`s that directory, so an
unvalidated id recovered from a malformed container name could delete a
directory outside the data root), and a normalised id could silently alias
two distinct raw identities onto one container. Anything not already matching
`^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` yields a skip / refusal and no docker run /
no filesystem `rmtree` / no bridge call.
"""
from __future__ import annotations

import logging
import re
import shutil
from dataclasses import dataclass, field
from enum import Enum
from pathlib import Path
from typing import Protocol

from .per_user_category_b_actions import PortAllocator, RangePortAllocator
from .per_user_desired_state import PerUserContainerEntry
from .reconciler import DockerRunner, real_docker_runner

logger = logging.getLogger(__name__)


# ─── Constants ───────────────────────────────────────────────────────────────


CATEGORY_C_MCPS: frozenset[str] = frozenset({'playwright', 'marionette'})
"""The closed set of category-C MCPs RC3c knows how to provision."""

# Validator (not a normaliser): first char alphanumeric (rejects leading `-`),
# rest `[A-Za-z0-9-]`, total length 1..32. Rejects '', '.', '..', '/', '\\',
# '_', whitespace, and anything else. Mirrors `windows_bridge._is_safe_user_id`
# and `per_user_category_b_actions.SAFE_ID_RE`.
SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')

# Recovers the host port from a `docker ps` Ports column token such as
# `127.0.0.1:6042->8931/tcp`. RC3c publishes on loopback only, so the scan
# only ever needs to match the `127.0.0.1:` form.
_LOOPBACK_PORT_RE = re.compile(r'127\.0\.0\.1:(\d+)->')


def _validated_safe_id(raw: object) -> str | None:
    """Return `raw` unchanged iff it is already a safe id, else None.

    REJECTS rather than normalises (see module docstring): a value that needs
    fixing must not be silently aliased onto a different container / volume
    path, nor allowed to escape the data root. T-AP-E5 path-traversal +
    argv-injection guard. Applied on both the create and the remove path.
    """
    if not isinstance(raw, str):
        return None
    return raw if SAFE_ID_RE.match(raw) else None


# ─── Windows-bridge seam (Marionette AVD lifecycle) ──────────────────────────


@dataclass(frozen=True)
class AvdInfo:
    """Identity of one per-user Android AVD returned by `clone_avd`.

    `adb_port` is the emulator's console/adb port (PRD §4.6 — 5554, 5556, …);
    RC3c threads `emulator-${adb_port}` into the Marionette container env as
    `DEVICE` so the container's adb client addresses the right emulator.
    """

    avd_name: str
    adb_port: int


class WindowsBridgeCaller(Protocol):
    """Thin protocol so tests inject a recorder; prod wires the real
    windows-bridge HTTP client (`windows_bridge`, T-AP2-MAR2).

    `clone_avd` maps to the bridge's `POST /avd/clone` (idempotent — the
    bridge short-circuits if the AVD already exists). `delete_avd` removes the
    per-user AVD + snapshots from the Windows host on opt-out (and on create
    rollback). Only Marionette uses this seam; Playwright never calls it.
    """

    def clone_avd(self, user_safe_id: str) -> AvdInfo: ...
    def delete_avd(self, user_safe_id: str) -> None: ...


class _NoopWindowsBridgeCaller:
    """Default for runtimes that don't wire the windows-bridge at all.
    Raises on every call so missing wiring shows up loudly, never silently —
    a Marionette create with no bridge becomes a `success=False` record."""

    def clone_avd(self, user_safe_id: str) -> AvdInfo:
        raise RuntimeError(
            'WindowsBridgeCaller not configured — wire a real or fake caller '
            'into CategoryCRuntime.windows_bridge before provisioning '
            'Marionette.'
        )

    def delete_avd(self, user_safe_id: str) -> None:
        raise RuntimeError('WindowsBridgeCaller not configured (delete_avd)')


# ─── Per-MCP configuration ───────────────────────────────────────────────────


@dataclass(frozen=True)
class CategoryCMcpConfig:
    """Everything RC3c needs to launch one MCP's per-user container.

    `data_root` is the host parent dir for per-user volumes — the volume for
    user `u` is `${data_root}/${u}`, bind-mounted at `container_data_path`.
    `command` is appended after the image (Playwright's MCP server needs
    explicit `--port/--host`). `needs_emulator` flags Marionette so the create
    path clones an AVD and the remove path deletes it.
    """

    mcp_name: str
    image: str
    container_port: int           # MCP server's internal listen port
    port_lo: int                  # inclusive host-port pool bound
    port_hi: int                  # inclusive host-port pool bound
    data_root: Path               # per-user volume parent on the host
    container_data_path: str = '/data'
    command: tuple[str, ...] = ()
    extra_run_args: tuple[str, ...] = ()
    needs_emulator: bool = False


def default_category_c_configs(
    *,
    playwright_data_root: Path = Path('/data/playwright'),
    marionette_data_root: Path = Path('/data/marionette'),
) -> dict[str, CategoryCMcpConfig]:
    """Production defaults mirroring `catalog/playwright.yml` + `marionette.yml`.

    Playwright runs the published Microsoft image; Marionette runs the
    built-locally image whose tag `reconciler._build_image` produces
    (`pockethands-mcp-marionette:from-catalog`).
    """
    return {
        'playwright': CategoryCMcpConfig(
            mcp_name='playwright',
            image='mcr.microsoft.com/playwright/mcp:v0.0.75',
            container_port=8931,
            port_lo=6000,
            port_hi=6099,
            data_root=playwright_data_root,
            command=('--port', '8931', '--host', '0.0.0.0'),
        ),
        'marionette': CategoryCMcpConfig(
            mcp_name='marionette',
            image='pockethands-mcp-marionette:from-catalog',
            container_port=8930,
            port_lo=6100,
            port_hi=6199,
            data_root=marionette_data_root,
            # Reach the Windows host's adb server (5037) via WSL2 mirrored
            # networking — same `extra_hosts` shape as catalog/marionette.yml.
            extra_run_args=('--add-host', 'host.docker.internal:host-gateway'),
            needs_emulator=True,
        ),
    }


# ─── Action vocabulary ───────────────────────────────────────────────────────


class ActionKind(str, Enum):
    CREATE_C_CONTAINER = 'create_c_container'
    REMOVE_C_CONTAINER = 'remove_c_container'
    SKIP_INVALID_USER_SAFE_ID = 'skip_invalid_user_safe_id'
    SKIP_UNKNOWN_MCP = 'skip_unknown_mcp'


@dataclass(frozen=True)
class ActionRecord:
    """One audited operation. Tests assert ordered lists of these."""

    kind: ActionKind
    mcp_name: str
    user_safe_id: str
    container_name: str | None = None
    port: int | None = None
    volume_path: str | None = None
    avd_name: str | None = None
    success: bool = True
    error: str | None = None


# ─── Existing-state snapshot ─────────────────────────────────────────────────


@dataclass
class CategoryCContainerInfo:
    """Identity of one running per-user category-C container.

    The container name `oh-mcp-${mcp}-${user_safe_id}` is back-parseable (MCP
    names carry no `-`, `user_safe_id` is a single component), so a cold-boot
    `docker ps` scan recovers `mcp_name` + `user_safe_id` directly — no
    secrets-tree cross-reference needed (unlike category B). `port` carries
    the recovered published host port when the scan could read it from the
    `docker ps` Ports column, else `None`.
    """

    mcp_name: str
    user_safe_id: str
    port: int | None = None


@dataclass
class CategoryCExistingState:
    """What the reconciler sees on the server BEFORE acting.

    `existing_containers` maps a per-user container name to its
    `CategoryCContainerInfo`. `apply_category_c_actions` mutates this in place
    so tests can run the function twice on the same state to assert
    idempotency.
    """

    existing_containers: dict[str, CategoryCContainerInfo] = field(default_factory=dict)


# ─── Runtime container (DI seam for tests) ───────────────────────────────────


@dataclass
class CategoryCRuntime:
    """Everything `apply_category_c_actions` needs from the outside world.

    `port_allocators` is keyed by MCP name; `__post_init__` lazily fills in a
    `RangePortAllocator` over each configured MCP's pool for any MCP a caller
    did not pre-seed (tests can inject a recorder for any MCP). Each MCP has
    its OWN allocator so Playwright (6000-6099) and Marionette (6100-6199)
    never collide.
    """

    mcp_configs: dict[str, CategoryCMcpConfig]
    docker_runner: DockerRunner = real_docker_runner
    windows_bridge: WindowsBridgeCaller = field(default_factory=_NoopWindowsBridgeCaller)
    port_allocators: dict[str, PortAllocator] = field(default_factory=dict)

    def __post_init__(self) -> None:
        for mcp_name, cfg in self.mcp_configs.items():
            if mcp_name not in self.port_allocators:
                self.port_allocators[mcp_name] = RangePortAllocator(
                    lo=cfg.port_lo, hi=cfg.port_hi
                )


# ─── Name helper ─────────────────────────────────────────────────────────────


def _container_name(mcp_name: str, user_safe_id: str) -> str:
    """`oh-mcp-${mcp_name}-${user_safe_id}`.

    INJECTIVE for category C: there is only ONE per-user component, MCP names
    (`playwright`, `marionette`) carry no `-`, and `user_safe_id` is validated
    to `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$`. So distinct (mcp, user) pairs always
    get distinct names — no `_`-separator workaround needed (category B needs
    one only because it joins TWO hyphen-bearing components).
    """
    return f'oh-mcp-{mcp_name}-{user_safe_id}'


# ─── Existing-state inspection ───────────────────────────────────────────────


def inspect_existing_state(
    *,
    docker_runner: DockerRunner = real_docker_runner,
) -> CategoryCExistingState:
    """Cold-boot scan — list `oh-mcp-{playwright,marionette}-*` containers.

    `mcp_name` + `user_safe_id` are recovered directly from each container
    name (back-parseable — see `_container_name`). The published host port is
    recovered from the `docker ps` Ports column so a post-restart allocation
    can `reserve` it and never collide with a live container; a container with
    no parseable loopback port mapping gets `port=None`. Never raises — a
    docker failure yields an empty best-effort state and a warning.
    """
    state = CategoryCExistingState()
    try:
        ps = docker_runner(
            ['docker', 'ps', '--all', '--format', '{{.Names}}|{{.Ports}}'],
            timeout=15,
        )
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        logger.warning(
            'category_c inspect_existing_state: docker ps runner raised — %s',
            exc,
        )
        return state
    if ps.returncode != 0:
        logger.warning(
            'category_c inspect_existing_state: docker ps failed rc=%s err=%s',
            ps.returncode, (ps.stderr or ps.stdout or '')[-200:],
        )
        return state

    for line in (ps.stdout or '').splitlines():
        raw = line.strip()
        if not raw:
            continue
        name, _, ports = raw.partition('|')
        name = name.strip()
        if name in state.existing_containers:
            continue
        for mcp_name in sorted(CATEGORY_C_MCPS):
            prefix = f'oh-mcp-{mcp_name}-'
            if name.startswith(prefix):
                user = name[len(prefix):]
                if user:
                    m = _LOOPBACK_PORT_RE.search(ports)
                    state.existing_containers[name] = CategoryCContainerInfo(
                        mcp_name=mcp_name,
                        user_safe_id=user,
                        port=int(m.group(1)) if m else None,
                    )
                break
    return state


# ─── Internal create/remove helpers ──────────────────────────────────────────


def _create_c_container(
    mcp_name: str,
    user_safe_id: str,
    cfg: CategoryCMcpConfig,
    runtime: CategoryCRuntime,
    state: CategoryCExistingState,
) -> ActionRecord:
    """Provision one per-user category-C container.

    Steps, each rolled back on the failure of a later one: clone the
    Marionette AVD → allocate a host port → mkdir the per-user volume →
    `docker run -d`. The nested `_fail` helper centralises rollback so no
    failure branch can leak a port or a freshly-cloned AVD.
    """
    container = _container_name(mcp_name, user_safe_id)
    volume = cfg.data_root / user_safe_id
    allocator = runtime.port_allocators[mcp_name]
    avd: AvdInfo | None = None

    def _fail(error: str, *, port: int | None = None) -> ActionRecord:
        # Roll back every resource acquired so far, in reverse order.
        if port is not None:
            allocator.release(port)
        if avd is not None:
            try:
                runtime.windows_bridge.delete_avd(user_safe_id)
            except Exception as exc:  # noqa: BLE001 — best-effort rollback
                error = (f'{error}; avd rollback failed: '
                         f'{type(exc).__name__}: {exc}')
        return ActionRecord(
            kind=ActionKind.CREATE_C_CONTAINER,
            mcp_name=mcp_name,
            user_safe_id=user_safe_id,
            container_name=container,
            port=port,
            volume_path=str(volume),
            avd_name=avd.avd_name if avd else None,
            success=False,
            # Clip from the END only as a final safety bound; the per-step
            # messages already clip their variable (exception/path) parts so
            # the human-readable prefix survives.
            error=error[-300:],
        )

    # ── Marionette: clone the per-user AVD on the Windows host FIRST ─────────
    # A Marionette container is useless without its emulator AVD.
    if cfg.needs_emulator:
        try:
            avd = runtime.windows_bridge.clone_avd(user_safe_id)
        except Exception as exc:  # noqa: BLE001 — bridge client may raise anything
            return _fail(
                f'avd clone failed: {type(exc).__name__}: {str(exc)[-160:]}'
            )

    # ── Allocate a host port from THIS MCP's pool ───────────────────────────
    try:
        port = allocator.allocate(container)
    except Exception as exc:  # noqa: BLE001 — allocator may raise on exhaustion
        return _fail(
            f'port allocation failed: {type(exc).__name__}: {str(exc)[-160:]}'
        )

    # ── mkdir the per-user volume dir ───────────────────────────────────────
    try:
        volume.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        return _fail(f'volume mkdir failed: {str(exc)[-160:]}', port=port)

    # ── docker run ──────────────────────────────────────────────────────────
    try:
        result = runtime.docker_runner(
            _build_run_argv(container, port, volume, cfg, avd), timeout=120,
        )
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        return _fail(
            f'docker run runner raised: {type(exc).__name__}: {str(exc)[-160:]}',
            port=port,
        )

    if result.returncode != 0:
        return _fail(
            f'docker run failed rc={result.returncode}: '
            f'{(result.stderr or result.stdout or "")[-200:]}',
            port=port,
        )

    state.existing_containers[container] = CategoryCContainerInfo(
        mcp_name=mcp_name,
        user_safe_id=user_safe_id,
        port=port,
    )
    return ActionRecord(
        kind=ActionKind.CREATE_C_CONTAINER,
        mcp_name=mcp_name,
        user_safe_id=user_safe_id,
        container_name=container,
        port=port,
        volume_path=str(volume),
        avd_name=avd.avd_name if avd else None,
    )


def _build_run_argv(
    container: str,
    port: int,
    volume: Path,
    cfg: CategoryCMcpConfig,
    avd: AvdInfo | None,
) -> list[str]:
    """Assemble the `docker run` argv for one per-user category-C container.

    The port is published on LOOPBACK ONLY — these containers are reached by
    the OpenHands runtime over localhost; binding 0.0.0.0 would expose a
    user's browser / emulator session to anything that can reach the host.
    `--security-opt no-new-privileges:true` blocks in-container privilege
    escalation (cheap, and neither image runs setuid helpers — Playwright runs
    `--no-sandbox`, Marionette is a plain node client). `--cap-drop ALL` /
    `--read-only` are intentionally NOT set: a headless browser / emulator
    client needs writable scratch space and assorted runtime capabilities, so
    tightening those is left to a dedicated catalog-hardening pass.
    """
    argv = [
        'docker', 'run', '-d',
        '--name', container,
        '--restart', 'unless-stopped',
        '--security-opt', 'no-new-privileges:true',
        '-p', f'127.0.0.1:{port}:{cfg.container_port}',
        '-v', f'{volume}:{cfg.container_data_path}',
    ]
    argv += list(cfg.extra_run_args)
    if cfg.needs_emulator and avd is not None:
        argv += [
            '-e', 'ADB_HOST=host.docker.internal',
            '-e', 'ADB_PORT=5037',
            '-e', f'DEVICE=emulator-{avd.adb_port}',
            '-e', f'MARIONETTE_AVD={avd.avd_name}',
        ]
    argv.append(cfg.image)
    argv += list(cfg.command)
    return argv


def _remove_c_container(
    container: str,
    info: CategoryCContainerInfo,
    runtime: CategoryCRuntime,
    state: CategoryCExistingState,
) -> ActionRecord:
    """`docker rm -f` then — only on success — delete the per-user volume,
    delete the Marionette AVD, and release the port.

    PRD §4.5/§4.6 cleanup is `hard_delete_immediate` — no archive. If
    `docker rm -f` does NOT succeed the container may still be live on its
    port, so the port + volume + state are kept for the next pass to retry.

    `info.user_safe_id` is RE-VALIDATED before any filesystem / bridge call
    (defence-in-depth, T-AP-E5): `inspect_existing_state` accepts any non-empty
    tail of a container name, and a caller can hand-build `state`, so a
    `.`/`..`/`/`-bearing id could otherwise make `shutil.rmtree` escape the
    data root. An invalid id still gets the container `docker rm`'d (that is
    safe — the name is opaque to docker) but the volume `rmtree` + `delete_avd`
    are REFUSED.
    """
    cfg = runtime.mcp_configs.get(info.mcp_name)
    safe_user = _validated_safe_id(info.user_safe_id)

    try:
        rm = runtime.docker_runner(['docker', 'rm', '-f', container], timeout=60)
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        return ActionRecord(
            kind=ActionKind.REMOVE_C_CONTAINER,
            mcp_name=info.mcp_name,
            user_safe_id=info.user_safe_id,
            container_name=container,
            port=info.port,
            success=False,
            error=f'docker rm runner raised: {type(exc).__name__}: {exc}'[-200:],
        )

    if rm.returncode != 0:
        # Container may still be live — keep its port + volume + state.
        return ActionRecord(
            kind=ActionKind.REMOVE_C_CONTAINER,
            mcp_name=info.mcp_name,
            user_safe_id=info.user_safe_id,
            container_name=container,
            port=info.port,
            success=False,
            error=f'docker rm -f failed rc={rm.returncode}: '
                  f'{(rm.stderr or rm.stdout or "")[-160:]} — '
                  f'port + volume + state kept',
        )

    # Container is gone — now safe to delete the per-user volume + AVD + port.
    errors: list[str] = []
    volume: Path | None = None

    if safe_user is None:
        # The container itself was removed, but an unvalidated id must NEVER
        # reach `rmtree` / `delete_avd` — refuse the filesystem + bridge ops.
        errors.append(
            f'unsafe user_safe_id {info.user_safe_id!r} recovered from '
            f'container name — volume + AVD cleanup REFUSED (container removed)'
        )
    elif cfg is None:
        errors.append(
            f'no runtime config for mcp {info.mcp_name!r} — volume not deleted'
        )
    else:
        volume = cfg.data_root / safe_user
        try:
            if volume.exists():
                shutil.rmtree(volume)
        except OSError as exc:
            errors.append(f'volume rmtree failed: {exc}'[-120:])
        if cfg.needs_emulator:
            try:
                runtime.windows_bridge.delete_avd(safe_user)
            except Exception as exc:  # noqa: BLE001 — bridge may raise anything
                errors.append(
                    f'avd delete failed: {type(exc).__name__}: {exc}'[-120:]
                )

    if info.port is not None:
        allocator = runtime.port_allocators.get(info.mcp_name)
        if allocator is not None:
            allocator.release(info.port)
    state.existing_containers.pop(container, None)

    return ActionRecord(
        kind=ActionKind.REMOVE_C_CONTAINER,
        mcp_name=info.mcp_name,
        user_safe_id=info.user_safe_id,
        container_name=container,
        port=info.port,
        volume_path=str(volume) if volume is not None else None,
        success=not errors,
        error='; '.join(errors) if errors else None,
    )


# ─── Public entrypoint ───────────────────────────────────────────────────────


def apply_category_c_actions(
    desired_entries: list[PerUserContainerEntry],
    state: CategoryCExistingState,
    runtime: CategoryCRuntime,
) -> list[ActionRecord]:
    """Drive create → remove for category-C per-user containers.

    Order within a single pass (asserted by the integration test):
      0. RESERVE — every already-existing container's known host port is
                   `reserve`d in its MCP allocator, so a cold-boot create
                   never collides with a live container's port.
      1. CREATE — desired containers that do not yet exist, sorted by
                  (mcp_name, user_safe_id) for determinism.
      2. REMOVE — existing `oh-mcp-{playwright,marionette}-*` containers no
                  longer desired, sorted by container name.

    `state` is mutated in place — tests can run the function twice on the same
    state to assert idempotency. NEVER raises: any unexpected exception from a
    helper is captured as a `success=False` ActionRecord (the reconciler's 60s
    timer must never see an unhandled exception). Failed actions are logged.
    """
    actions: list[ActionRecord] = []

    # ── RESERVE phase — keep cold-boot allocation off live containers' ports ─
    for cname, info in state.existing_containers.items():
        if info.port is None:
            continue
        allocator = runtime.port_allocators.get(info.mcp_name)
        if allocator is not None:
            allocator.reserve(info.port, cname)

    # Resolve + validate every desired (mcp, user) pair. Build the set of
    # container names we WANT, keyed for the remove diff.
    desired_containers: set[str] = set()
    create_plan: list[tuple[str, str]] = []  # (mcp_name, user_safe_id)
    seen_pairs: set[tuple[str, str]] = set()

    raw_pairs = sorted(
        {
            (e.mcp_name, e.user_safe_id)
            for e in desired_entries
            if e.mcp_name in CATEGORY_C_MCPS
        }
    )

    for mcp_name, user_raw in raw_pairs:
        if mcp_name not in runtime.mcp_configs:
            actions.append(ActionRecord(
                kind=ActionKind.SKIP_UNKNOWN_MCP,
                mcp_name=mcp_name,
                user_safe_id=str(user_raw),
                success=False,
                error=f'no runtime config for category-C mcp {mcp_name!r}',
            ))
            continue
        user_safe = _validated_safe_id(user_raw)
        if user_safe is None:
            actions.append(ActionRecord(
                kind=ActionKind.SKIP_INVALID_USER_SAFE_ID,
                mcp_name=mcp_name,
                user_safe_id=str(user_raw),
                success=False,
                error=f'rejected user_safe_id {user_raw!r}',
            ))
            continue

        pair = (mcp_name, user_safe)
        if pair in seen_pairs:
            continue  # literal duplicate desired entry — keep one
        seen_pairs.add(pair)
        desired_containers.add(_container_name(mcp_name, user_safe))
        create_plan.append(pair)

    # ── CREATE phase ────────────────────────────────────────────────────────
    for mcp_name, user_safe in sorted(create_plan):
        container = _container_name(mcp_name, user_safe)
        if container in state.existing_containers:
            continue  # idempotent — already running
        cfg = runtime.mcp_configs[mcp_name]
        try:
            actions.append(
                _create_c_container(mcp_name, user_safe, cfg, runtime, state)
            )
        except Exception as exc:  # noqa: BLE001 — apply must never raise
            actions.append(ActionRecord(
                kind=ActionKind.CREATE_C_CONTAINER,
                mcp_name=mcp_name,
                user_safe_id=user_safe,
                container_name=container,
                success=False,
                error=f'unexpected exception in create: '
                      f'{type(exc).__name__}: {exc}'[-200:],
            ))

    # ── REMOVE phase ────────────────────────────────────────────────────────
    for container in sorted(state.existing_containers):
        if container in desired_containers:
            continue
        info = state.existing_containers[container]
        try:
            actions.append(_remove_c_container(container, info, runtime, state))
        except Exception as exc:  # noqa: BLE001 — apply must never raise
            actions.append(ActionRecord(
                kind=ActionKind.REMOVE_C_CONTAINER,
                mcp_name=info.mcp_name,
                user_safe_id=info.user_safe_id,
                container_name=container,
                success=False,
                error=f'unexpected exception in remove: '
                      f'{type(exc).__name__}: {exc}'[-200:],
            ))

    # ── Structured logging — every failure surfaced, plus a summary line ────
    failed = [a for a in actions if not a.success]
    for a in failed:
        logger.warning(
            'category_c_action_failed kind=%s container=%s mcp=%s user=%s '
            'port=%s volume=%s avd=%s error=%s',
            a.kind.value, a.container_name, a.mcp_name, a.user_safe_id,
            a.port, a.volume_path, a.avd_name, a.error,
        )
    by_kind: dict[str, int] = {}
    for a in actions:
        by_kind[a.kind.value] = by_kind.get(a.kind.value, 0) + 1
    logger.info(
        'category_c_actions_summary total=%d succeeded=%d failed=%d %s',
        len(actions),
        len(actions) - len(failed),
        len(failed),
        ' '.join(f'{k}={v}' for k, v in sorted(by_kind.items())) or 'no_actions',
    )
    return actions
