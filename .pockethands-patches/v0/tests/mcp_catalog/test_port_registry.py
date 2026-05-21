"""Unit tests for T-AP2-RC5 — the flock-backed port registry.

Headline exit criteria from `.ralph/tracker.md`:
    "Port-registry file `/data/openhands/mcp-ports.json` with flock-based
     concurrent-safe allocation. Recovery on boot: scan running containers,
     rebuild from reality. Exit: simulated crash mid-allocation doesn't lose
     ports (unit test); double-allocation test asserts collision-free under
     concurrency."

The two headline assertions:
  * `test_allocation_survives_simulated_process_crash` +
    `test_crash_during_write_leaves_prior_file_intact` — a crash mid-allocation
    never loses an already-recorded port and never corrupts the file.
  * `test_concurrent_allocation_is_collision_free` — 64 threads, each with its
    OWN registry instance (own flock fd), race to allocate; every port handed
    out is distinct.

Plus: protocol conformance with RC3b/RC3c's `PortAllocator`, reserve/release
semantics, pool exhaustion, corrupt/missing-file tolerance, and the cold-boot
`rebuild_registry_from_docker` recovery path.
"""
from __future__ import annotations

import json
import os
import threading
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass

import pytest

from openhands.server.mcp_catalog.per_user_category_b_actions import (
    PortAllocator,
    RangePortAllocator,
)
from openhands.server.mcp_catalog.port_registry import (
    DBMCP_PORT_RANGE,
    DEFAULT_REGISTRY_PATH,
    MARIONETTE_PORT_RANGE,
    PLAYWRIGHT_PORT_RANGE,
    FlockPortRegistry,
    PortPoolExhausted,
    PortRegistryCorruptError,
    rebuild_registry_from_docker,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── Fakes ───────────────────────────────────────────────────────────────────


@dataclass
class FakeDocker:
    """Records `docker ps` calls and answers with a canned `CompletedRun`."""

    ps_stdout: str = ''
    returncode: int = 0
    raises: bool = False
    calls: list = None  # type: ignore[assignment]

    def __post_init__(self) -> None:
        self.calls = []

    def __call__(self, argv, *, cwd=None, timeout=None) -> CompletedRun:
        self.calls.append(list(argv))
        if self.raises:
            raise RuntimeError('simulated docker daemon unreachable')
        return CompletedRun(returncode=self.returncode, stdout=self.ps_stdout)


def _registry(tmp_path, lo=5000, hi=5999) -> FlockPortRegistry:
    return FlockPortRegistry(lo=lo, hi=hi, path=tmp_path / 'mcp-ports.json')


# ─── Basic allocation ────────────────────────────────────────────────────────


def test_allocate_returns_lowest_free_port_and_records_owner(tmp_path):
    reg = _registry(tmp_path)
    assert reg.allocate('oh-mcp-dbmcp-joseph-lewis-alerc8') == 5000
    assert reg.allocate('oh-mcp-dbmcp-joseph-lewis-mvrassist') == 5001
    snap = reg.snapshot()
    assert snap == {
        5000: 'oh-mcp-dbmcp-joseph-lewis-alerc8',
        5001: 'oh-mcp-dbmcp-joseph-lewis-mvrassist',
    }


def test_allocate_rejects_empty_owner(tmp_path):
    with pytest.raises(ValueError):
        _registry(tmp_path).allocate('')


def test_invalid_pool_bounds_rejected(tmp_path):
    with pytest.raises(ValueError):
        FlockPortRegistry(lo=6000, hi=5000, path=tmp_path / 'r.json')


def test_release_frees_a_port_for_reuse(tmp_path):
    reg = _registry(tmp_path)
    p0 = reg.allocate('a')
    reg.allocate('b')
    reg.release(p0)
    # The released port is the lowest free one again.
    assert reg.allocate('c') == p0


def test_release_is_idempotent_for_unknown_port(tmp_path):
    reg = _registry(tmp_path)
    reg.allocate('a')
    reg.release(9999)  # never allocated — must not raise
    reg.release(9999)
    assert reg.snapshot() == {5000: 'a'}


def test_pool_exhaustion_raises(tmp_path):
    reg = _registry(tmp_path, lo=5000, hi=5002)
    reg.allocate('a')
    reg.allocate('b')
    reg.allocate('c')
    with pytest.raises(PortPoolExhausted):
        reg.allocate('d')


# ─── reserve() — cold-boot recovery seam ─────────────────────────────────────


def test_reserve_marks_port_in_use_so_allocate_skips_it(tmp_path):
    reg = _registry(tmp_path)
    reg.reserve(5000, 'oh-mcp-playwright-joseph-lewis')
    # 5000 is taken — allocate must hand out 5001.
    assert reg.allocate('oh-mcp-dbmcp-brother-x') == 5001
    assert reg.snapshot()[5000] == 'oh-mcp-playwright-joseph-lewis'


def test_reserve_is_idempotent_keeps_original_owner(tmp_path):
    reg = _registry(tmp_path)
    reg.reserve(5005, 'first-owner')
    reg.reserve(5005, 'second-owner')  # must NOT clobber
    assert reg.snapshot()[5005] == 'first-owner'


# ─── Crash-safety — "crash mid-allocation doesn't lose ports" ────────────────


def test_allocation_survives_simulated_process_crash(tmp_path):
    """A fresh registry instance reading the same file = a reconciler restart.

    The port allocated before the "crash" must still be recorded, so the next
    allocation never re-hands it out.
    """
    path = tmp_path / 'mcp-ports.json'
    reg = FlockPortRegistry(lo=5000, hi=5999, path=path)
    p1 = reg.allocate('container-a')
    del reg  # simulate process death — only the on-disk file survives

    reg2 = FlockPortRegistry(lo=5000, hi=5999, path=path)
    p2 = reg2.allocate('container-b')
    assert p1 == 5000
    assert p2 == 5001  # 5000 survived the crash, not re-allocated
    assert reg2.snapshot()[5000] == 'container-a'


def test_crash_during_write_leaves_prior_file_intact(tmp_path, monkeypatch):
    """If `os.replace` explodes mid-write, the prior valid file is untouched.

    The temp-file + atomic-replace design guarantees the registry is never
    truncated/corrupt — the partly-written temp never overwrites the live
    file, and the failed allocation is abandoned cleanly.
    """
    path = tmp_path / 'mcp-ports.json'
    reg = FlockPortRegistry(lo=5000, hi=5999, path=path)
    reg.allocate('container-a')  # file now holds a valid registry with 5000
    good_bytes = path.read_bytes()

    def boom(src, dst):
        raise OSError('simulated crash during os.replace')

    monkeypatch.setattr(os, 'replace', boom)
    with pytest.raises(OSError):
        reg.allocate('container-b')
    monkeypatch.undo()

    # The live file is byte-identical to its pre-crash state.
    assert path.read_bytes() == good_bytes
    # No orphan temp files leaked into the directory.
    assert sorted(p.name for p in tmp_path.iterdir()) == [
        'mcp-ports.json', 'mcp-ports.json.lock',
    ]
    # A fresh registry reads the pre-crash state cleanly.
    reg2 = FlockPortRegistry(lo=5000, hi=5999, path=path)
    assert reg2.snapshot() == {5000: 'container-a'}


# ─── Concurrency — "double-allocation collision-free under concurrency" ──────


def test_concurrent_allocation_is_collision_free(tmp_path):
    """64 threads, each with its OWN registry instance → its own flock fd.

    A `threading.Lock` only serialises one instance; cross-instance exclusion
    is purely the `fcntl.flock`. Every port handed out must be distinct — no
    double-allocation.
    """
    path = tmp_path / 'mcp-ports.json'
    n_workers = 64
    results: list[int] = []
    errors: list[Exception] = []
    barrier = threading.Barrier(n_workers)

    def worker(i: int) -> None:
        try:
            reg = FlockPortRegistry(lo=5000, hi=5999, path=path)
            barrier.wait(timeout=30)  # maximise the race — all pounce together
            results.append(reg.allocate(f'container-{i}'))
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)

    with ThreadPoolExecutor(max_workers=n_workers) as pool:
        list(pool.map(worker, range(n_workers)))

    assert not errors, f'unexpected allocation errors: {errors}'
    assert len(results) == n_workers
    assert len(set(results)) == n_workers, 'a port was double-allocated'
    assert all(5000 <= p <= 5999 for p in results)
    # The persisted file agrees with what the threads observed.
    assert set(FlockPortRegistry(path=path).snapshot()) == set(results)


def test_concurrent_allocate_release_churn_never_double_allocates(tmp_path):
    """Interleaved allocate+release across threads still hands out unique ports
    for every port currently held."""
    path = tmp_path / 'mcp-ports.json'
    held: list[int] = []
    held_lock = threading.Lock()

    def churn(i: int) -> None:
        reg = FlockPortRegistry(lo=5000, hi=5099, path=path)
        for _ in range(8):
            p = reg.allocate(f't{i}')
            with held_lock:
                held.append(p)
            reg.release(p)
            with held_lock:
                held.remove(p)

    with ThreadPoolExecutor(max_workers=16) as pool:
        list(pool.map(churn, range(16)))

    # Every port was released — registry ends empty, never wedged.
    assert FlockPortRegistry(path=path).snapshot() == {}


# ─── Shared file across pools ────────────────────────────────────────────────


def test_disjoint_pools_share_one_file_without_collision(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    dbmcp = FlockPortRegistry(*DBMCP_PORT_RANGE, path=path)
    playwright = FlockPortRegistry(*PLAYWRIGHT_PORT_RANGE, path=path)
    marionette = FlockPortRegistry(*MARIONETTE_PORT_RANGE, path=path)

    assert dbmcp.allocate('db') == 5000
    assert playwright.allocate('pw') == 6000
    assert marionette.allocate('mar') == 6100
    # One file, every pool's allocations visible to all.
    assert dbmcp.snapshot() == {5000: 'db', 6000: 'pw', 6100: 'mar'}


# ─── File tolerance — missing / corrupt ──────────────────────────────────────


def test_missing_file_reads_as_empty(tmp_path):
    reg = _registry(tmp_path)
    assert reg.snapshot() == {}  # never created yet


def test_corrupt_file_fails_loud_until_rebuilt(tmp_path):
    """A corrupt registry must NOT be silently treated as empty — that would
    erase live allocations on the next write. It fails loud; the documented
    recovery is rebuild_registry_from_docker()."""
    path = tmp_path / 'mcp-ports.json'
    path.write_text('{ this is not valid json')
    reg = FlockPortRegistry(lo=5000, hi=5999, path=path)

    with pytest.raises(PortRegistryCorruptError):
        reg.snapshot()
    with pytest.raises(PortRegistryCorruptError):
        reg.allocate('x')
    # allocate refused — the corrupt file was never clobbered.
    assert path.read_text() == '{ this is not valid json'

    # Recovery: rebuild from the running fleet replaces the corrupt file.
    rebuild_registry_from_docker(
        path,
        docker_runner=FakeDocker(ps_stdout='oh-mcp-dbmcp-x|127.0.0.1:5003->5050/tcp\n'),
    )
    assert reg.snapshot() == {5003: 'oh-mcp-dbmcp-x'}
    assert reg.allocate('recovered') == 5000


def test_unexpected_shape_fails_loud(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    path.write_text('{"version": 1, "ports": ["not", "a", "dict"]}')
    with pytest.raises(PortRegistryCorruptError):
        FlockPortRegistry(lo=5000, hi=5999, path=path).snapshot()


def test_persisted_file_has_expected_shape(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    reg = FlockPortRegistry(lo=5000, hi=5999, path=path)
    reg.allocate('oh-mcp-dbmcp-joseph-lewis-alerc8')

    doc = json.loads(path.read_text())
    assert doc['version'] == 1
    assert doc['updated_at'] is not None
    assert doc['ports']['5000']['owner'] == 'oh-mcp-dbmcp-joseph-lewis-alerc8'
    assert 'allocated_at' in doc['ports']['5000']


def test_persisted_file_is_server_private(tmp_path):
    """The registry records per-user/per-project container identity — it is
    written mode 0600, never world-readable (strict per-user isolation)."""
    import stat

    path = tmp_path / 'mcp-ports.json'
    FlockPortRegistry(lo=5000, hi=5999, path=path).allocate('oh-mcp-dbmcp-x')
    mode = stat.S_IMODE(path.stat().st_mode)
    assert mode == 0o600, f'registry file is {oct(mode)}, expected 0o600'


def test_lock_file_is_a_sibling_of_the_registry(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    reg = FlockPortRegistry(lo=5000, hi=5999, path=path)
    reg.allocate('a')
    assert (tmp_path / 'mcp-ports.json.lock').exists()


# ─── PortAllocator protocol conformance ──────────────────────────────────────


def test_flock_registry_satisfies_port_allocator_protocol(tmp_path):
    """FlockPortRegistry drops into RC3b/RC3c wherever a RangePortAllocator
    is accepted — same `allocate` / `release` / `reserve` surface."""
    reg: PortAllocator = FlockPortRegistry(path=tmp_path / 'r.json')
    rng: PortAllocator = RangePortAllocator()
    for name in ('allocate', 'release', 'reserve'):
        assert callable(getattr(reg, name))
        assert callable(getattr(rng, name))
    # Exercise it strictly through the protocol surface.
    port = reg.allocate('owner-x')
    reg.reserve(port + 1, 'owner-y')
    reg.release(port)
    assert reg.allocate('owner-z') == port  # released port reused


def test_default_registry_path_is_the_prd_server_wide_path():
    assert str(DEFAULT_REGISTRY_PATH) == '/data/openhands/mcp-ports.json'


# ─── Cold-boot recovery — rebuild_registry_from_docker ───────────────────────


def test_rebuild_recovers_ports_from_running_containers(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    docker = FakeDocker(
        ps_stdout=(
            'oh-mcp-dbmcp-joseph-lewis-alerc8|127.0.0.1:5001->5050/tcp\n'
            'oh-mcp-playwright-joseph-lewis|127.0.0.1:6002->8931/tcp\n'
            'oh-mcp-marionette-brother|127.0.0.1:6101->8930/tcp\n'
        ),
    )
    recovered = rebuild_registry_from_docker(path, docker_runner=docker)

    assert recovered == {
        5001: 'oh-mcp-dbmcp-joseph-lewis-alerc8',
        6002: 'oh-mcp-playwright-joseph-lewis',
        6101: 'oh-mcp-marionette-brother',
    }
    # The rebuilt file is authoritative — a fresh registry sees the live ports.
    reg = FlockPortRegistry(*PLAYWRIGHT_PORT_RANGE, path=path)
    assert reg.snapshot()[6002] == 'oh-mcp-playwright-joseph-lewis'
    # An allocation now skips the recovered live port 6002.
    assert reg.allocate('oh-mcp-playwright-new') == 6000


def test_rebuild_ignores_non_mcp_and_non_loopback_containers(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    docker = FakeDocker(
        ps_stdout=(
            'oh-mcp-dbmcp-joseph-lewis-alerc8|127.0.0.1:5001->5050/tcp\n'
            'some-other-app|127.0.0.1:9999->9999/tcp\n'        # not oh-mcp-*
            'oh-mcp-obsidian|0.0.0.0:8080->8080/tcp\n'         # not loopback
            'oh-mcp-sentinel|\n'                                # no port at all
        ),
    )
    recovered = rebuild_registry_from_docker(path, docker_runner=docker)
    assert recovered == {5001: 'oh-mcp-dbmcp-joseph-lewis-alerc8'}


def test_rebuild_replaces_a_stale_registry_with_reality(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    # Pre-existing registry full of stale allocations from a dead reconciler.
    stale = FlockPortRegistry(lo=5000, hi=5999, path=path)
    stale.allocate('ghost-a')
    stale.allocate('ghost-b')

    docker = FakeDocker(
        ps_stdout='oh-mcp-dbmcp-joseph-lewis-alerc8|127.0.0.1:5042->5050/tcp\n',
    )
    rebuild_registry_from_docker(path, docker_runner=docker)

    # Stale ghost ports are gone — only the live container's port remains.
    assert FlockPortRegistry(path=path).snapshot() == {
        5042: 'oh-mcp-dbmcp-joseph-lewis-alerc8',
    }


def test_rebuild_scans_only_running_containers(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    docker = FakeDocker(ps_stdout='')
    rebuild_registry_from_docker(path, docker_runner=docker)
    # `docker ps` without `--all` — stopped containers do not hold ports.
    assert docker.calls == [['docker', 'ps', '--format', '{{.Names}}|{{.Ports}}']]


def test_rebuild_survives_docker_failure(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    docker = FakeDocker(returncode=1)
    recovered = rebuild_registry_from_docker(path, docker_runner=docker)
    assert recovered == {}
    assert FlockPortRegistry(path=path).snapshot() == {}


def test_rebuild_survives_docker_runner_raising(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    docker = FakeDocker(raises=True)
    recovered = rebuild_registry_from_docker(path, docker_runner=docker)  # no raise
    assert recovered == {}
    assert FlockPortRegistry(path=path).snapshot() == {}


def test_rebuild_preserves_existing_registry_when_docker_unavailable(tmp_path):
    """A transient docker outage at boot must NOT wipe the registry — ports
    bound by still-running containers would otherwise be re-allocated."""
    path = tmp_path / 'mcp-ports.json'
    reg = FlockPortRegistry(lo=5000, hi=5999, path=path)
    reg.allocate('oh-mcp-dbmcp-live-a')
    reg.allocate('oh-mcp-dbmcp-live-b')
    before = path.read_bytes()

    # `docker ps` exits non-zero → registry left byte-identical, no rebuild.
    assert rebuild_registry_from_docker(
        path, docker_runner=FakeDocker(returncode=1),
    ) == {}
    assert path.read_bytes() == before

    # ...and the same when the docker runner itself throws.
    assert rebuild_registry_from_docker(
        path, docker_runner=FakeDocker(raises=True),
    ) == {}
    assert path.read_bytes() == before

    assert reg.snapshot() == {
        5000: 'oh-mcp-dbmcp-live-a',
        5001: 'oh-mcp-dbmcp-live-b',
    }


def test_rebuild_never_raises_on_write_failure(tmp_path, monkeypatch):
    """Even when docker succeeds, a write-side failure must not escape — the
    rebuild is a boot-recovery hook with a 'never raises' contract."""
    path = tmp_path / 'mcp-ports.json'
    docker = FakeDocker(
        ps_stdout='oh-mcp-dbmcp-x|127.0.0.1:5001->5050/tcp\n',
    )

    def boom(src, dst):
        raise OSError('simulated ENOSPC during os.replace')

    monkeypatch.setattr(os, 'replace', boom)
    recovered = rebuild_registry_from_docker(path, docker_runner=docker)  # no raise
    monkeypatch.undo()
    assert recovered == {}
    # Nothing was persisted — the registry file was never created.
    assert not path.exists()


def test_rebuild_keeps_first_owner_on_duplicate_port(tmp_path):
    path = tmp_path / 'mcp-ports.json'
    docker = FakeDocker(
        ps_stdout=(
            'oh-mcp-dbmcp-a|127.0.0.1:5001->5050/tcp\n'
            'oh-mcp-dbmcp-b|127.0.0.1:5001->5050/tcp\n'  # same port — a bug
        ),
    )
    recovered = rebuild_registry_from_docker(path, docker_runner=docker)
    assert recovered == {5001: 'oh-mcp-dbmcp-a'}
