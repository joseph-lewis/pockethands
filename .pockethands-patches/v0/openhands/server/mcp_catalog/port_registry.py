"""Flock-backed, crash-safe port registry — T-AP2-RC5 (PRD §7.4 line 499, §8 line 510).

Part 1's reconciler converged a *static* catalog. Part 2 spawns per-user,
per-project containers (category B = DBMCP, category C = Playwright/Marionette)
that each need a UNIQUE published host port. RC3b/RC3c shipped a minimal
in-process ``RangePortAllocator`` behind the ``PortAllocator`` protocol with an
explicit note: the production allocator — persistent, concurrency-safe, and
recoverable from the running fleet — is THIS module.

``FlockPortRegistry`` implements that same ``PortAllocator`` protocol
(``allocate`` / ``release`` / ``reserve``) so it drops into ``CategoryBRuntime``
/ ``CategoryCRuntime`` unchanged. It differs from ``RangePortAllocator`` in
three ways that matter in production:

  1. **Persistent.** State lives in a server-wide JSON file
     (``/data/openhands/mcp-ports.json`` — PRD §7.4 line 499). A reconciler
     restart does NOT forget which ports are taken.
  2. **Concurrency-safe.** Every read-modify-write runs under an exclusive
     ``fcntl.flock`` on a sibling ``.lock`` file, so two reconciler passes
     (boot + 60s timer + settings-change, PRD §8.2) racing to allocate never
     hand out the same port. A process-local ``threading.Lock`` serialises
     threads sharing one registry instance.
  3. **Crash-safe.** The file is rewritten temp-file + ``fsync`` + atomic
     ``os.replace``, so a crash mid-write leaves either the old file or the new
     file intact — never a truncated/corrupt registry. Previously-allocated
     ports are never lost.

**Fail-loud on an unreadable source of truth.** A *missing* registry file is a
genuine empty registry (first boot). But an unreadable file (``OSError``) or a
corrupt one (bad JSON / wrong shape) is NOT empty — silently treating it as
empty and then writing that back would erase every live allocation. So
``_read_registry`` raises (``OSError`` / ``PortRegistryCorruptError``) for
those cases; ``allocate`` / ``release`` / ``reserve`` / ``snapshot`` propagate
it rather than wiping the registry. The documented recovery is
``rebuild_registry_from_docker()``.

``rebuild_registry_from_docker()`` is the cold-boot recovery path (PRD §7.4
line 499 — "scan running containers' published ports on reconciler boot,
rebuild registry"): it scans ``docker ps`` for every running ``oh-mcp-*``
container's published loopback port and writes a fresh registry from reality.
It NEVER raises — but if docker itself is unavailable (runner throws, or
``docker ps`` exits non-zero) it does NOT overwrite the existing registry with
an empty one; it leaves the on-disk file untouched and returns ``{}``, because
a transient docker outage at boot must not erase the record of ports still
bound by running containers.

The registry file is written mode ``0600`` — it records per-user / per-project
container identity (owner labels) and, per the project's strict per-user
isolation requirement, is server-private state.
"""
from __future__ import annotations

import fcntl
import json
import logging
import os
import random
import re
import threading
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import TypeVar

from .reconciler import DockerRunner, real_docker_runner

logger = logging.getLogger(__name__)

# Server-wide registry file — PRD §7.4 line 499. Lives next to the rest of
# OpenHands' per-server state under /data/openhands/.
DEFAULT_REGISTRY_PATH = Path('/data/openhands/mcp-ports.json')

REGISTRY_VERSION = 1

# Mode for the registry file — server-private (owner labels = per-user /
# per-project container identity, see module docstring).
_REGISTRY_FILE_MODE = 0o600

# Canonical per-category host-port pools (PRD §4.4/§4.5/§4.6 + RC3b/RC3c).
# Exposed so a caller wires a registry to a pool with `FlockPortRegistry(
# *DBMCP_PORT_RANGE)` — no magic numbers at the call site.
DBMCP_PORT_RANGE = (5000, 5999)
PLAYWRIGHT_PORT_RANGE = (6000, 6099)
MARIONETTE_PORT_RANGE = (6100, 6199)

# Only `oh-mcp-*` containers participate in MCP port allocation.
_CONTAINER_NAME_PREFIX = 'oh-mcp-'

# Recovers the host port from a `docker ps` Ports column token such as
# `127.0.0.1:5001->5050/tcp` — loopback-published only (RC3b/RC3c bind ports to
# 127.0.0.1, never 0.0.0.0).
_LOOPBACK_PORT_RE = re.compile(r'127\.0\.0\.1:(\d+)->')

_T = TypeVar('_T')


class PortPoolExhausted(RuntimeError):
    """Raised by ``allocate()`` when the ``[lo, hi]`` pool has no free port."""


class PortRegistryCorruptError(RuntimeError):
    """Raised when the registry file exists but cannot be parsed.

    The caller must NOT treat this as an empty registry — doing so and writing
    back would erase every live allocation. Recover with
    ``rebuild_registry_from_docker()``.
    """


# ─── Registry file I/O (fail-loud read, atomic write) ────────────────────────


def _utc_now() -> str:
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _empty_registry() -> dict:
    return {'version': REGISTRY_VERSION, 'updated_at': None, 'ports': {}}


def _lock_path_for(path: Path) -> Path:
    """The dedicated ``.lock`` file sibling for a registry path.

    Single source of truth for the lock-file naming convention — both
    ``FlockPortRegistry`` and ``rebuild_registry_from_docker`` derive their
    lock path here, so the allocator and boot recovery always contend on the
    SAME lock.
    """
    return path.with_name(path.name + '.lock')


def _read_registry(path: Path) -> dict:
    """Read the registry file.

    A *missing* file yields a fresh empty registry — that is a genuine empty
    registry (first boot), safe to mutate and write back. Every other failure
    is fail-loud: an unreadable file re-raises its ``OSError``; corrupt JSON or
    an unexpected shape raises ``PortRegistryCorruptError``. Callers must NOT
    paper over these — see the module docstring.
    """
    try:
        raw = path.read_text()
    except FileNotFoundError:
        return _empty_registry()
    except OSError as exc:
        logger.warning('port_registry: cannot read %s (%s) — refusing to '
                        'treat an unreadable registry as empty', path, exc)
        raise

    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        logger.warning(
            'port_registry: %s is corrupt (%s) — run '
            'rebuild_registry_from_docker() to recover from the running fleet',
            path, exc,
        )
        raise PortRegistryCorruptError(f'{path} is not valid JSON: {exc}') from exc

    if not isinstance(data, dict) or not isinstance(data.get('ports'), dict):
        logger.warning('port_registry: %s has an unexpected shape', path)
        raise PortRegistryCorruptError(f'{path} has an unexpected shape')

    data.setdefault('version', REGISTRY_VERSION)
    return data


def _atomic_write_registry(path: Path, data: dict) -> None:
    """Persist ``data`` as JSON via temp-file + ``fsync`` + atomic ``os.replace``.

    A crash at any point leaves either the prior file or the fully-written new
    file in place — never a truncated registry. The temp file is created mode
    ``0600`` (umask-proof via ``fchmod``) so the registry is never briefly
    world-readable, and is unlinked on every exit path so a failed write never
    leaks an orphan. The parent directory is ``fsync``'d AFTER the rename so the
    new directory entry itself is durable across a host crash / power loss.
    """
    data['updated_at'] = _utc_now()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.parent / f'.{path.name}.{os.getpid()}.{random.randint(0, 1_000_000)}.tmp'
    try:
        fd = os.open(str(tmp), os.O_CREAT | os.O_WRONLY | os.O_EXCL, _REGISTRY_FILE_MODE)
        os.fchmod(fd, _REGISTRY_FILE_MODE)  # umask-proof
        with os.fdopen(fd, 'w') as fh:
            json.dump(data, fh, indent=2, sort_keys=True)
            fh.write('\n')
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
        # Make the rename durable: on many filesystems a directory entry is
        # not persisted until the directory is fsync'd, so a power loss right
        # after a "successful" allocate() could otherwise lose the new file.
        dir_fd = os.open(str(path.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    finally:
        # If os.replace succeeded the temp is already gone; if anything raised
        # (incl. a simulated crash inside os.replace) clean the orphan.
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass


@contextmanager
def _flock(lock_path: Path) -> Iterator[None]:
    """Hold an exclusive ``fcntl.flock`` on a sibling ``.lock`` file.

    The lock is taken on a DEDICATED lock file — never the registry file
    itself — because the atomic writer ``os.replace``s a new inode over the
    registry path; a lock held on the old inode would not serialise the next
    writer.
    """
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


# ─── The registry ────────────────────────────────────────────────────────────


@dataclass
class FlockPortRegistry:
    """Crash-safe, concurrency-safe ``PortAllocator`` over an inclusive pool.

    Drop-in for RC3b/RC3c's ``RangePortAllocator`` — same ``allocate`` /
    ``release`` / ``reserve`` signatures. Multiple instances (different pools,
    or different processes) may share ONE registry file: each operation reads
    the whole file under flock, so allocations across disjoint pools never
    collide and a port held by one pool is visible to every other.
    """

    lo: int = DBMCP_PORT_RANGE[0]
    hi: int = DBMCP_PORT_RANGE[1]
    path: Path = DEFAULT_REGISTRY_PATH
    _thread_lock: threading.Lock = field(
        default_factory=threading.Lock, repr=False, compare=False,
    )

    def __post_init__(self) -> None:
        self.path = Path(self.path)
        if self.lo > self.hi:
            raise ValueError(f'invalid port pool: lo={self.lo} > hi={self.hi}')

    @property
    def _lock_path(self) -> Path:
        return _lock_path_for(self.path)

    def _mutate(self, fn: Callable[[dict], _T]) -> _T:
        """Run ``fn(ports_dict)`` under flock, then persist atomically.

        If the read fails loud (unreadable / corrupt file) or ``fn`` raises
        (e.g. ``PortPoolExhausted``) the file is left untouched — the change is
        abandoned, never half-applied, and a live registry is never clobbered
        by a fallback-empty one.
        """
        with self._thread_lock, _flock(self._lock_path):
            data = _read_registry(self.path)
            result = fn(data['ports'])
            try:
                _atomic_write_registry(self.path, data)
            except OSError:
                logger.warning(
                    'port_registry: persisting %s failed', self.path,
                    exc_info=True,
                )
                raise
            return result

    # ── PortAllocator protocol ───────────────────────────────────────────────

    def allocate(self, owner: str) -> int:
        """Reserve and return the lowest free port in ``[lo, hi]``.

        ``owner`` is an opaque label (RC3b/RC3c pass the container name) so a
        crash-recovery scan can map a published port back to its container.
        Raises ``PortPoolExhausted`` when the pool is full.
        """
        if not owner:
            raise ValueError('port allocation requires a non-empty owner label')

        def _pick(ports: dict) -> int:
            for port in range(self.lo, self.hi + 1):
                if str(port) not in ports:
                    ports[str(port)] = {
                        'owner': owner,
                        'allocated_at': _utc_now(),
                    }
                    return port
            in_range = sum(
                1 for p in ports if p.isdigit() and self.lo <= int(p) <= self.hi
            )
            raise PortPoolExhausted(
                f'port pool [{self.lo}, {self.hi}] exhausted '
                f'({in_range} in use)'
            )

        try:
            port = self._mutate(_pick)
        except PortPoolExhausted as exc:
            # An allocation failure can block MCP container startup and may
            # signal leaked stale entries — make it visible in server logs.
            logger.warning('port_registry: %s', exc)
            raise
        logger.info('port_registry: allocated port %d -> %s', port, owner)
        return port

    def release(self, port: int) -> None:
        """Free ``port``. Idempotent — releasing an unknown port is a no-op."""
        removed = self._mutate(lambda ports: ports.pop(str(port), None))
        if removed is not None:
            logger.info('port_registry: released port %s', port)
        else:
            # No state actually changed — keep audit logs honest.
            logger.debug(
                'port_registry: release of unallocated port %s — no-op', port,
            )

    def reserve(self, port: int, owner: str) -> None:
        """Mark ``port`` in-use WITHOUT picking one (cold-boot recovery).

        Used to register the port of a container that was already running
        before this registry was constructed, so a later ``allocate`` never
        collides with a live container. Idempotent — a port already recorded
        keeps its original owner, so re-running a reconcile pass never
        disturbs the registry.
        """
        def _add(ports: dict) -> None:
            if str(port) not in ports:
                ports[str(port)] = {
                    'owner': owner,
                    'allocated_at': _utc_now(),
                    'reserved': True,
                }

        self._mutate(_add)
        logger.info('port_registry: reserved port %s -> %s', port, owner)

    # ── Read-only view ───────────────────────────────────────────────────────

    def snapshot(self) -> dict[int, str]:
        """Return a ``{port: owner}`` view of the whole registry (all pools).

        Raises if the registry file is unreadable or corrupt (see
        ``_read_registry``) — a missing file is the only "empty" case.
        """
        with self._thread_lock, _flock(self._lock_path):
            data = _read_registry(self.path)
        out: dict[int, str] = {}
        for raw_port, meta in data['ports'].items():
            if not str(raw_port).isdigit():
                continue
            owner = meta.get('owner', '') if isinstance(meta, dict) else ''
            out[int(raw_port)] = owner
        return out


# ─── Cold-boot recovery ──────────────────────────────────────────────────────


def _scan_docker_for_ports(
    docker_runner: DockerRunner,
) -> tuple[bool, dict[int, str]]:
    """Scan the running fleet for ``oh-mcp-*`` containers' loopback ports.

    Returns ``(docker_ok, {port: owner})``. ``docker_ok`` is ``False`` when the
    docker runner threw or ``docker ps`` exited non-zero — the caller MUST then
    leave the existing registry untouched (a transient docker outage must not
    erase ports still bound by running containers).
    """
    try:
        ps = docker_runner(
            ['docker', 'ps', '--format', '{{.Names}}|{{.Ports}}'],
            timeout=15,
        )
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        logger.warning('port_registry rebuild: docker ps runner raised — %s', exc)
        return False, {}

    if ps.returncode != 0:
        logger.warning(
            'port_registry rebuild: docker ps failed rc=%s err=%s',
            ps.returncode, (ps.stderr or ps.stdout or '')[-200:],
        )
        return False, {}

    recovered: dict[int, str] = {}
    for line in (ps.stdout or '').splitlines():
        raw = line.strip()
        if not raw:
            continue
        name, _, ports = raw.partition('|')
        name = name.strip()
        if not name.startswith(_CONTAINER_NAME_PREFIX):
            continue
        for m in _LOOPBACK_PORT_RE.finditer(ports):
            port = int(m.group(1))
            if port in recovered and recovered[port] != name:
                # Two live containers publishing the same host port is itself
                # a bug — keep the first, warn loudly.
                logger.warning(
                    'port_registry rebuild: port %s claimed by both %s and '
                    '%s — keeping %s', port, recovered[port], name,
                    recovered[port],
                )
                continue
            recovered[port] = name
    return True, recovered


def rebuild_registry_from_docker(
    path: Path = DEFAULT_REGISTRY_PATH,
    *,
    docker_runner: DockerRunner = real_docker_runner,
) -> dict[int, str]:
    """Rebuild the registry from the running fleet (PRD §7.4 line 499).

    Scans ``docker ps`` for every running ``oh-mcp-*`` container with a
    published 127.0.0.1 host port and writes a FRESH registry recording
    ``port -> owner`` (container name). Used on reconciler boot when the
    registry file is lost, stale, or suspected corrupt — reality on the docker
    daemon is the source of truth.

    Never raises — it is a boot-recovery hook. If docker itself is unavailable
    (runner throws, or ``docker ps`` exits non-zero) it does NOT overwrite the
    registry: the on-disk file is left untouched and ``{}`` is returned,
    because a transient docker outage must not erase the record of ports still
    bound by running containers. A write-side failure (permissions, ENOSPC,
    unwritable parent) is likewise caught — logged, ``{}`` returned, prior file
    left as-is. Returns the recovered ``{port: owner}`` mapping.
    """
    path = Path(path)
    docker_ok, recovered = _scan_docker_for_ports(docker_runner)

    if not docker_ok:
        logger.warning(
            'port_registry rebuild: docker unavailable — leaving the existing '
            'registry %s untouched (no rebuild performed)', path,
        )
        return {}

    data = _empty_registry()
    data['ports'] = {
        str(port): {'owner': owner, 'recovered_at': _utc_now()}
        for port, owner in sorted(recovered.items())
    }
    # Write under flock so a concurrent reconciler pass cannot interleave with
    # the rebuild and observe a half-written registry. A write-side OSError is
    # caught here so the boot-recovery "never raises" contract holds.
    try:
        with _flock(_lock_path_for(path)):
            _atomic_write_registry(path, data)
    except OSError as exc:
        logger.warning(
            'port_registry rebuild: writing %s failed (%s) — prior registry '
            'left as-is', path, exc,
        )
        return {}

    logger.info(
        'port_registry rebuild: recovered %d port(s) from the running fleet '
        'into %s', len(recovered), path,
    )
    return recovered
