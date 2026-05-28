"""Integration tests for T-AP2-RC3c — category-C create/remove actions.

Headline exit criterion from `.ralph/tracker.md`:
    "Per-user container provisioning, dynamic port allocation. Exit:
     integration test asserts unique ports per user; concurrent provision of
     2 users yields 2 different ports."

Test plan:
  1. Build a desired-state list for two synthetic opt-in users — joseph-lewis
     and brother — each opted into BOTH category-C MCPs (Playwright +
     Marionette) with a recording fake-Docker shim and a fake windows-bridge.
  2. Run `apply_category_c_actions` and assert:
       - one `docker run` per (user, mcp) = 4 containers, in deterministic
         (mcp_name, user_safe_id) order;
       - every container gets a DISTINCT host port from its MCP's pool
         (Playwright 6000-6099, Marionette 6100-6199) — the headline
         assertion: unique ports per user;
       - container names follow `oh-mcp-${mcp}-${user_safe_id}`;
       - ports are loopback-bound; the per-user volume dir is created + mounted;
       - Marionette containers clone an AVD via the bridge and thread the
         emulator's adb device into the container env.
  3. Re-run with the same inputs → no new actions (idempotency).
  4. The explicit exit criterion: concurrent provision of 2 users → 2 ports.

Additional scoped tests cover:
  - the remove phase (opt-out → `docker rm -f` + per-user volume removed +
    Marionette AVD deleted + port released, no archive — PRD §4.5/§4.6),
  - a failed `docker rm` keeps the port + volume + state (no phantom-free port),
  - adversarial `user_safe_id` rejection — the validator REJECTS, never
    normalises (T-AP-E5 path-traversal guard),
  - docker-run failure recorded as `success=False`, never raised; the port
    is released so a retry can reuse it,
  - an injected DockerRunner that THROWS is still converted to a failure
    record — the reconciler-no-raise contract,
  - an AVD-clone failure → the Marionette container is NOT launched,
  - an unknown category-C MCP with no runtime config → a single skip action,
  - `inspect_existing_state` cold-boot `docker ps` scan recovers identity.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest

from openhands.server.mcp_catalog.per_user_category_c_actions import (
    ActionKind,
    AvdInfo,
    CategoryCContainerInfo,
    CategoryCExistingState,
    CategoryCMcpConfig,
    CategoryCRuntime,
    CleanupStrategy,
    VolumeKind,
    apply_category_c_actions,
    default_category_c_configs,
    inspect_existing_state,
)
from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserContainerEntry,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── Fakes ───────────────────────────────────────────────────────────────────


@dataclass
class FakeDocker:
    """Records every docker shell-out and answers per subcommand.

    `run`/`rm` return codes are independently settable; `ps` stdout too.
    `run_raises`/`rm_raises` force the runner itself to throw — exercising the
    reconciler-no-raise contract.
    """

    calls: list[list[str]] = field(default_factory=list)
    run_returncode: int = 0
    run_stderr: str = ''
    rm_returncode: int = 0
    rm_stderr: str = ''
    ps_returncode: int = 0
    ps_stdout: str = ''
    run_raises: BaseException | None = None
    rm_raises: BaseException | None = None

    def __call__(
        self,
        argv: list[str],
        *,
        cwd: Path | None = None,
        timeout: Any = None,
    ) -> CompletedRun:
        self.calls.append(list(argv))
        sub = argv[1] if len(argv) > 1 else ''
        if sub == 'run':
            if self.run_raises is not None:
                raise self.run_raises
            return CompletedRun(self.run_returncode, stderr=self.run_stderr)
        if sub == 'rm':
            if self.rm_raises is not None:
                raise self.rm_raises
            return CompletedRun(self.rm_returncode, stderr=self.rm_stderr)
        if sub == 'ps':
            return CompletedRun(self.ps_returncode, stdout=self.ps_stdout)
        return CompletedRun(0)

    def runs(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'run']

    def rms(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'rm']


@dataclass
class FakeWindowsBridge:
    """Records per-user AVD clone/delete calls for the Marionette path.

    `clone_avd` hands back a deterministic `AvdInfo` (adb port 5554, 5556, …
    per the PRD §4.6 even-port scheme — assigned in first-seen order).
    `clone_raises`/`delete_raises` force a failure.
    """

    cloned: list[str] = field(default_factory=list)
    deleted: list[str] = field(default_factory=list)
    clone_raises: BaseException | None = None
    delete_raises: BaseException | None = None
    _ports: dict[str, int] = field(default_factory=dict)

    def clone_avd(self, user_safe_id: str) -> AvdInfo:
        self.cloned.append(user_safe_id)
        if self.clone_raises is not None:
            raise self.clone_raises
        if user_safe_id not in self._ports:
            self._ports[user_safe_id] = 5554 + 2 * len(self._ports)
        return AvdInfo(
            avd_name=f'AVD_{user_safe_id}_Pixel6API34',
            adb_port=self._ports[user_safe_id],
        )

    def delete_avd(self, user_safe_id: str) -> None:
        self.deleted.append(user_safe_id)
        if self.delete_raises is not None:
            raise self.delete_raises


@dataclass
class RaisingPortAllocator:
    """A PortAllocator whose `allocate` always throws — exercises the create
    path's rollback when the pool is exhausted."""

    def allocate(self, owner: str) -> int:
        raise RuntimeError('port pool exhausted')

    def release(self, port: int) -> None:  # pragma: no cover - never reached
        pass

    def reserve(self, port: int, owner: str) -> None:  # pragma: no cover
        pass


# ─── Common fixtures / helpers ───────────────────────────────────────────────


@pytest.fixture
def data_roots(tmp_path: Path) -> tuple[Path, Path]:
    pw = tmp_path / 'playwright'
    mar = tmp_path / 'marionette'
    pw.mkdir()
    mar.mkdir()
    return pw, mar


def _runtime(
    data_roots: tuple[Path, Path],
    docker: FakeDocker,
    bridge: FakeWindowsBridge | None = None,
) -> CategoryCRuntime:
    pw_root, mar_root = data_roots
    return CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=pw_root,
            marionette_data_root=mar_root,
        ),
        docker_runner=docker,
        windows_bridge=bridge or FakeWindowsBridge(),
    )


def _argv_value(argv: list[str], flag: str) -> str | None:
    """Return the token following the FIRST `flag` in `argv`, or None."""
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None


def _env_values(argv: list[str]) -> list[str]:
    """Return every `-e <value>` payload in `argv`."""
    return [argv[i + 1] for i, tok in enumerate(argv) if tok == '-e' and i + 1 < len(argv)]


# ─── Headline test ───────────────────────────────────────────────────────────


def test_two_users_opt_into_category_c_get_per_user_containers(
    data_roots: tuple[Path, Path],
) -> None:
    """The RC3c exit criterion.

    Two synthetic users — joseph-lewis + brother — each opted into Playwright
    AND Marionette. Each (user, mcp) pair gets its own `docker run` with a
    DISTINCT host port from that MCP's pool, a loopback publish, and a
    per-user volume mount. Marionette containers also clone an AVD.
    """
    pw_root, mar_root = data_roots
    docker = FakeDocker()
    bridge = FakeWindowsBridge()
    runtime = _runtime(data_roots, docker, bridge)
    state = CategoryCExistingState()

    desired = [
        PerUserContainerEntry('playwright', 'joseph-lewis', 'container_per_user'),
        PerUserContainerEntry('marionette', 'joseph-lewis', 'emulator_avd'),
        PerUserContainerEntry('playwright', 'brother', 'container_per_user'),
        PerUserContainerEntry('marionette', 'brother', 'emulator_avd'),
    ]
    actions = apply_category_c_actions(desired, state, runtime)

    # 1) Four create actions, sorted by (mcp_name, user_safe_id).
    assert [(a.kind, a.mcp_name, a.user_safe_id) for a in actions] == [
        (ActionKind.CREATE_C_CONTAINER, 'marionette', 'brother'),
        (ActionKind.CREATE_C_CONTAINER, 'marionette', 'joseph-lewis'),
        (ActionKind.CREATE_C_CONTAINER, 'playwright', 'brother'),
        (ActionKind.CREATE_C_CONTAINER, 'playwright', 'joseph-lewis'),
    ]
    assert all(a.success for a in actions), [a for a in actions if not a.success]

    # 2) Container names follow `oh-mcp-${mcp}-${user_safe_id}`.
    runs = docker.runs()
    assert len(runs) == 4
    names = {_argv_value(r, '--name') for r in runs}
    assert names == {
        'oh-mcp-marionette-brother',
        'oh-mcp-marionette-joseph-lewis',
        'oh-mcp-playwright-brother',
        'oh-mcp-playwright-joseph-lewis',
    }
    for a in actions:
        assert a.container_name == f'oh-mcp-{a.mcp_name}-{a.user_safe_id}'

    # 3) HEADLINE: every container gets a DISTINCT port, drawn from its MCP's
    #    pool — Playwright 6000-6099, Marionette 6100-6199.
    ports = [a.port for a in actions]
    assert len(set(ports)) == 4
    by_name = {a.container_name: a for a in actions}
    for name, a in by_name.items():
        if a.mcp_name == 'playwright':
            assert 6000 <= a.port <= 6099
        else:
            assert 6100 <= a.port <= 6199
    # joseph and brother get DIFFERENT ports for the same MCP.
    assert (by_name['oh-mcp-playwright-joseph-lewis'].port
            != by_name['oh-mcp-playwright-brother'].port)
    assert (by_name['oh-mcp-marionette-joseph-lewis'].port
            != by_name['oh-mcp-marionette-brother'].port)

    # 4) Ports loopback-bound; per-user volume created + mounted; the
    #    in-container privilege-escalation guard is set.
    for r in runs:
        name = _argv_value(r, '--name')
        a = by_name[name]
        pub = _argv_value(r, '-p')
        assert pub is not None and pub.startswith('127.0.0.1:')
        internal = 8931 if a.mcp_name == 'playwright' else 8930
        assert pub.endswith(f':{internal}')
        root = pw_root if a.mcp_name == 'playwright' else mar_root
        vol = root / a.user_safe_id
        assert vol.is_dir()
        assert _argv_value(r, '-v') == f'{vol}:/data'
        assert _argv_value(r, '--security-opt') == 'no-new-privileges:true'

    # 5) Marionette containers cloned an AVD + threaded the device into env.
    assert sorted(bridge.cloned) == ['brother', 'joseph-lewis']
    for name in ('oh-mcp-marionette-brother', 'oh-mcp-marionette-joseph-lewis'):
        r = next(x for x in runs if _argv_value(x, '--name') == name)
        envs = _env_values(r)
        assert 'ADB_HOST=host.docker.internal' in envs
        assert any(e.startswith('DEVICE=emulator-') for e in envs)
        assert any(e.startswith('MARIONETTE_AVD=AVD_') for e in envs)
        assert _argv_value(r, '--add-host') == 'host.docker.internal:host-gateway'
    # Playwright never touches the windows-bridge.
    for name in ('oh-mcp-playwright-brother', 'oh-mcp-playwright-joseph-lewis'):
        r = next(x for x in runs if _argv_value(x, '--name') == name)
        assert _env_values(r) == []

    # 6) State reflects the four live containers with their ports.
    assert set(state.existing_containers) == names
    jl = state.existing_containers['oh-mcp-playwright-joseph-lewis']
    assert jl.mcp_name == 'playwright' and jl.user_safe_id == 'joseph-lewis'
    assert jl.port in ports


def test_concurrent_two_user_provision_yields_two_distinct_ports(
    data_roots: tuple[Path, Path],
) -> None:
    """The explicit tracker exit criterion, in isolation.

    A single reconcile pass provisioning two users for the same MCP is the
    'concurrent provision' case — both must land on different host ports.
    """
    docker = FakeDocker()
    runtime = _runtime(data_roots, docker)
    state = CategoryCExistingState()

    for mcp in ('playwright', 'marionette'):
        sub_state = CategoryCExistingState()
        desired = [
            PerUserContainerEntry(mcp, 'joseph-lewis', None),
            PerUserContainerEntry(mcp, 'brother', None),
        ]
        actions = apply_category_c_actions(desired, sub_state, runtime)
        assert len(actions) == 2
        assert all(a.success for a in actions)
        ports = {a.port for a in actions}
        assert len(ports) == 2, f'{mcp}: expected 2 distinct ports, got {ports}'


def test_second_pass_with_same_desired_is_a_no_op(
    data_roots: tuple[Path, Path],
) -> None:
    """Idempotency — the 60s timer must not re-launch existing containers."""
    docker = FakeDocker()
    bridge = FakeWindowsBridge()
    runtime = _runtime(data_roots, docker, bridge)
    state = CategoryCExistingState()
    desired = [
        PerUserContainerEntry('playwright', 'joseph-lewis', None),
        PerUserContainerEntry('marionette', 'joseph-lewis', None),
    ]

    apply_category_c_actions(desired, state, runtime)
    docker.calls.clear()
    bridge.cloned.clear()

    actions_2 = apply_category_c_actions(desired, state, runtime)
    assert actions_2 == []
    assert docker.calls == []
    assert bridge.cloned == []


# ─── Remove phase ────────────────────────────────────────────────────────────


def test_opt_out_removes_container_volume_avd_and_releases_port(
    data_roots: tuple[Path, Path],
) -> None:
    """Opt-out → `docker rm -f` + volume rmtree + AVD delete + port released.

    PRD §4.5/§4.6 cleanup is `hard_delete_immediate` — no archive.
    """
    pw_root, mar_root = data_roots
    docker = FakeDocker()
    bridge = FakeWindowsBridge()
    runtime = _runtime(data_roots, docker, bridge)
    state = CategoryCExistingState()

    # Provision playwright + marionette for joseph, then opt out of both.
    apply_category_c_actions(
        [
            PerUserContainerEntry('playwright', 'joseph-lewis', None),
            PerUserContainerEntry('marionette', 'joseph-lewis', None),
        ],
        state, runtime,
    )
    assert (pw_root / 'joseph-lewis').is_dir()
    assert (mar_root / 'joseph-lewis').is_dir()
    pw_port = state.existing_containers['oh-mcp-playwright-joseph-lewis'].port
    docker.calls.clear()

    actions = apply_category_c_actions([], state, runtime)

    # Two removes, sorted by container name.
    assert [(a.kind, a.container_name) for a in actions] == [
        (ActionKind.REMOVE_C_CONTAINER, 'oh-mcp-marionette-joseph-lewis'),
        (ActionKind.REMOVE_C_CONTAINER, 'oh-mcp-playwright-joseph-lewis'),
    ]
    assert all(a.success for a in actions)
    assert len(docker.rms()) == 2
    # Volumes gone; Marionette AVD deleted; Playwright never touches the bridge.
    assert not (pw_root / 'joseph-lewis').exists()
    assert not (mar_root / 'joseph-lewis').exists()
    assert bridge.deleted == ['joseph-lewis']
    assert state.existing_containers == {}

    # The released port is reusable — re-provision picks it up again.
    docker.calls.clear()
    re_actions = apply_category_c_actions(
        [PerUserContainerEntry('playwright', 'joseph-lewis', None)],
        state, runtime,
    )
    assert re_actions[0].port == pw_port


def test_failed_docker_rm_keeps_port_volume_and_state(
    data_roots: tuple[Path, Path],
) -> None:
    """A container that won't stop must not become a phantom-free port."""
    pw_root, _ = data_roots
    docker = FakeDocker()
    runtime = _runtime(data_roots, docker)
    state = CategoryCExistingState()

    apply_category_c_actions(
        [PerUserContainerEntry('playwright', 'joseph-lewis', None)],
        state, runtime,
    )
    docker.calls.clear()
    docker.rm_returncode = 1
    docker.rm_stderr = 'container still running'

    actions = apply_category_c_actions([], state, runtime)

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.REMOVE_C_CONTAINER
    assert actions[0].success is False
    # State kept — next pass retries; volume left in place.
    assert 'oh-mcp-playwright-joseph-lewis' in state.existing_containers
    assert (pw_root / 'joseph-lewis').is_dir()


# ─── Validation / failure paths ──────────────────────────────────────────────


@pytest.mark.parametrize(
    'bad_id',
    ['.', '..', '../etc', 'a/b', 'a\\b', '', '-leading', 'with space',
     'under_score', 'x' * 33],
)
def test_adversarial_user_safe_id_is_rejected_no_docker_call(
    data_roots: tuple[Path, Path], bad_id: str,
) -> None:
    """Hostile / normalizable ids are REJECTED — never normalised, never run.

    A `.` / `..` / `/`-bearing id would let the per-user volume path escape
    the data root (T-AP-E5 path-traversal guard)."""
    docker = FakeDocker()
    runtime = _runtime(data_roots, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('playwright', bad_id, None)], state, runtime,
    )

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.SKIP_INVALID_USER_SAFE_ID
    assert actions[0].success is False
    assert docker.calls == []
    assert state.existing_containers == {}


def test_docker_run_failure_records_failure_and_releases_port(
    data_roots: tuple[Path, Path],
) -> None:
    """A non-zero `docker run` is a `success=False` record, never raised; the
    allocated port is released so a retry can reuse it."""
    docker = FakeDocker(run_returncode=1, run_stderr='image pull failed')
    runtime = _runtime(data_roots, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('playwright', 'joseph-lewis', None)],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.CREATE_C_CONTAINER
    assert actions[0].success is False
    assert 'image pull failed' in (actions[0].error or '')
    assert state.existing_containers == {}

    # Port was released — a fresh pass reuses the bottom of the pool.
    docker.run_returncode = 0
    retry = apply_category_c_actions(
        [PerUserContainerEntry('playwright', 'joseph-lewis', None)],
        state, runtime,
    )
    assert retry[0].success is True
    assert retry[0].port == 6000


def test_injected_runner_that_throws_is_converted_to_failure(
    data_roots: tuple[Path, Path],
) -> None:
    """The reconciler-no-raise contract — even a throwing runner is captured."""
    docker = FakeDocker(run_raises=RuntimeError('docker daemon unreachable'))
    runtime = _runtime(data_roots, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('playwright', 'joseph-lewis', None)],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].success is False
    assert 'docker daemon unreachable' in (actions[0].error or '')


def test_avd_clone_failure_skips_marionette_container_launch(
    data_roots: tuple[Path, Path],
) -> None:
    """A Marionette container is useless without its AVD — if the clone fails
    the container is NOT launched."""
    docker = FakeDocker()
    bridge = FakeWindowsBridge(clone_raises=RuntimeError('bridge offline'))
    runtime = _runtime(data_roots, docker, bridge)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('marionette', 'joseph-lewis', None)],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.CREATE_C_CONTAINER
    assert actions[0].success is False
    assert 'avd clone failed' in (actions[0].error or '')
    assert docker.runs() == []
    assert state.existing_containers == {}


def test_unknown_category_c_mcp_yields_a_single_skip(
    data_roots: tuple[Path, Path],
) -> None:
    """A category-C MCP with no runtime config is skipped, not crashed.

    `selenium` is treated here as a hypothetical future category-C entry the
    runtime has no config for — proves the closed-set guard."""
    docker = FakeDocker()
    pw_root, mar_root = data_roots
    # Runtime with ONLY playwright configured.
    configs = default_category_c_configs(
        playwright_data_root=pw_root, marionette_data_root=mar_root,
    )
    del configs['marionette']
    runtime = CategoryCRuntime(mcp_configs=configs, docker_runner=docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('marionette', 'joseph-lewis', None)],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.SKIP_UNKNOWN_MCP
    assert actions[0].success is False
    assert docker.calls == []


# ─── Cold-boot inspection ────────────────────────────────────────────────────


def test_inspect_existing_state_recovers_identity_from_container_names() -> None:
    """`docker ps` cold-boot scan recovers (mcp, user) directly from each name;
    non-category-C and empty-user names are ignored."""
    docker = FakeDocker(
        ps_stdout='\n'.join([
            'oh-mcp-playwright-joseph-lewis',
            'oh-mcp-marionette-brother',
            'oh-mcp-sentinel',          # category A — ignored
            'oh-mcp-playwright-',       # empty user — ignored
            'unrelated-container',
        ]),
    )
    state = inspect_existing_state(docker_runner=docker)

    assert set(state.existing_containers) == {
        'oh-mcp-playwright-joseph-lewis',
        'oh-mcp-marionette-brother',
    }
    pw = state.existing_containers['oh-mcp-playwright-joseph-lewis']
    assert pw == CategoryCContainerInfo('playwright', 'joseph-lewis', None)
    mar = state.existing_containers['oh-mcp-marionette-brother']
    assert mar == CategoryCContainerInfo('marionette', 'brother', None)


def test_inspect_existing_state_survives_docker_failure() -> None:
    """A failing `docker ps` yields an empty best-effort state, never raises."""
    docker = FakeDocker(ps_returncode=1, ps_stdout='')
    state = inspect_existing_state(docker_runner=docker)
    assert state.existing_containers == {}

    def _raise(*_a: Any, **_kw: Any) -> CompletedRun:
        raise RuntimeError('docker ps unreachable')

    state2 = inspect_existing_state(docker_runner=_raise)
    assert state2.existing_containers == {}


def test_inspect_existing_state_recovers_published_host_port() -> None:
    """The cold-boot scan recovers each container's loopback host port from the
    `docker ps` Ports column; a container with no port mapping gets None."""
    docker = FakeDocker(
        ps_stdout='\n'.join([
            'oh-mcp-playwright-joseph-lewis|127.0.0.1:6042->8931/tcp',
            'oh-mcp-marionette-brother|127.0.0.1:6107->8930/tcp, '
            '0.0.0.0:9999->9999/tcp',
            'oh-mcp-playwright-nobody|',          # no port mapping
        ]),
    )
    state = inspect_existing_state(docker_runner=docker)
    assert state.existing_containers['oh-mcp-playwright-joseph-lewis'].port == 6042
    assert state.existing_containers['oh-mcp-marionette-brother'].port == 6107
    assert state.existing_containers['oh-mcp-playwright-nobody'].port is None


# ─── Cold-boot port reservation ──────────────────────────────────────────────


def test_cold_boot_reserved_port_is_not_reallocated_to_a_new_user(
    data_roots: tuple[Path, Path],
) -> None:
    """After a reconciler restart, a container already bound to a host port
    must not have that port handed to a freshly-provisioned user."""
    # Cold boot: joseph's playwright container already holds port 6000.
    scan_docker = FakeDocker(
        ps_stdout='oh-mcp-playwright-joseph-lewis|127.0.0.1:6000->8931/tcp',
    )
    state = inspect_existing_state(docker_runner=scan_docker)
    assert state.existing_containers['oh-mcp-playwright-joseph-lewis'].port == 6000

    # joseph stays opted in (idempotent skip); brother newly opts in.
    docker = FakeDocker()
    runtime = _runtime(data_roots, docker)
    actions = apply_category_c_actions(
        [
            PerUserContainerEntry('playwright', 'joseph-lewis', None),
            PerUserContainerEntry('playwright', 'brother', None),
        ],
        state, runtime,
    )
    creates = [a for a in actions if a.kind == ActionKind.CREATE_C_CONTAINER]
    assert len(creates) == 1
    assert creates[0].user_safe_id == 'brother'
    # 6000 was reserved for joseph — brother gets the next free port.
    assert creates[0].port != 6000
    assert creates[0].port == 6001


# ─── Marionette AVD rollback on partial-provision failure ────────────────────


def test_avd_rolled_back_when_port_allocation_fails(
    data_roots: tuple[Path, Path],
) -> None:
    """If port allocation fails AFTER the AVD was cloned, the AVD is rolled
    back via `delete_avd` — no orphaned emulator state."""
    docker = FakeDocker()
    bridge = FakeWindowsBridge()
    pw_root, mar_root = data_roots
    runtime = CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=pw_root, marionette_data_root=mar_root,
        ),
        docker_runner=docker,
        windows_bridge=bridge,
        port_allocators={'marionette': RaisingPortAllocator()},
    )
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('marionette', 'joseph-lewis', None)],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].success is False
    assert 'port allocation failed' in (actions[0].error or '')
    # The AVD that was cloned is rolled back.
    assert bridge.cloned == ['joseph-lewis']
    assert bridge.deleted == ['joseph-lewis']
    assert docker.runs() == []
    assert state.existing_containers == {}


def test_avd_rolled_back_when_volume_mkdir_fails(
    tmp_path: Path,
) -> None:
    """If the per-user volume mkdir fails after the AVD clone, the AVD is
    rolled back and the allocated port released."""
    docker = FakeDocker()
    bridge = FakeWindowsBridge()
    # Point Marionette's data_root at a FILE so `mkdir` raises NotADirectoryError.
    not_a_dir = tmp_path / 'marionette-data-is-a-file'
    not_a_dir.write_text('x')
    pw_root = tmp_path / 'playwright'
    pw_root.mkdir()
    runtime = CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=pw_root, marionette_data_root=not_a_dir,
        ),
        docker_runner=docker,
        windows_bridge=bridge,
    )
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('marionette', 'joseph-lewis', None)],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].success is False
    assert 'volume mkdir failed' in (actions[0].error or '')
    assert bridge.deleted == ['joseph-lewis']
    assert docker.runs() == []
    # Port was released — a later marionette create reuses the pool bottom.
    assert runtime.port_allocators['marionette'].allocate('probe') == 6100


def test_avd_rolled_back_when_docker_run_fails(
    data_roots: tuple[Path, Path],
) -> None:
    """A non-zero `docker run` for Marionette rolls back the cloned AVD."""
    docker = FakeDocker(run_returncode=1, run_stderr='image missing')
    bridge = FakeWindowsBridge()
    runtime = _runtime(data_roots, docker, bridge)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('marionette', 'joseph-lewis', None)],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].success is False
    assert bridge.deleted == ['joseph-lewis']
    assert state.existing_containers == {}


# ─── Removal hardening — path-traversal guard ────────────────────────────────


def test_remove_refuses_rmtree_for_unsafe_recovered_user_id(
    tmp_path: Path,
) -> None:
    """A path-traversal `user_safe_id` recovered from a malformed container
    name must NOT reach `shutil.rmtree`. The container is still `docker rm`'d
    (the name is opaque to docker), but the volume cleanup is REFUSED."""
    pw_root = tmp_path / 'playwright'
    pw_root.mkdir()
    mar_root = tmp_path / 'marionette'
    mar_root.mkdir()
    docker = FakeDocker()
    runtime = _runtime((pw_root, mar_root), docker)

    # `..` would make the volume path resolve to pw_root.parent (== tmp_path);
    # an unguarded rmtree would wipe the whole tmp tree.
    state = CategoryCExistingState(existing_containers={
        'oh-mcp-playwright-..': CategoryCContainerInfo('playwright', '..', 6000),
    })

    actions = apply_category_c_actions([], state, runtime)

    assert len(actions) == 1
    a = actions[0]
    assert a.kind == ActionKind.REMOVE_C_CONTAINER
    assert a.success is False
    assert 'unsafe user_safe_id' in (a.error or '')
    # docker rm WAS issued; the rmtree was REFUSED.
    assert len(docker.rms()) == 1
    assert tmp_path.is_dir()        # the data root's parent survived
    assert pw_root.is_dir()
    assert state.existing_containers == {}


# ─── T-MP-29: the four MCPs promoted from cat-A/B to cat-C ────────────────────
#
# These prove the create argv + opt-out cleanup for sentinel/obsidian/mempalace/
# dbmcp. The comprehensive per-MCP matrix (every error path, the HttpWindowsBridge
# caller) is T-MP-32 — here we assert each MCP's distinguishing quirk is wired.


def _full_runtime(
    tmp_path: Path,
    docker: FakeDocker,
    *,
    bridge: FakeWindowsBridge | None = None,
    secrets_root: Path | None = None,
) -> CategoryCRuntime:
    """A runtime with all six MCPs configured, BIND roots under `tmp_path`."""
    return CategoryCRuntime(
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
            sentinel_data_root=tmp_path / 'sentinel',
        ),
        docker_runner=docker,
        windows_bridge=bridge or FakeWindowsBridge(),
        secrets_root=secrets_root,
    )


def test_all_six_mcps_are_category_c() -> None:
    """The closed set + the default config map both cover all six catalog MCPs."""
    from openhands.server.mcp_catalog.per_user_category_c_actions import (
        CATEGORY_C_MCPS,
    )
    six = {'playwright', 'marionette', 'sentinel', 'obsidian', 'mempalace', 'dbmcp'}
    assert CATEGORY_C_MCPS == six
    assert set(default_category_c_configs()) == six


def test_sentinel_bind_volume_env_passthrough_and_hard_delete(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Sentinel: per-user BIND dir + `SENTINEL_API_TOKEN` env + port in pool;
    opt-out `rmtree`s the dir (hard_delete_immediate)."""
    monkeypatch.setenv('SENTINEL_API_TOKEN', 'sek-ret')
    docker = FakeDocker()
    runtime = _full_runtime(tmp_path, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('sentinel', 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1 and actions[0].success
    a = actions[0]
    assert a.container_name == 'oh-mcp-sentinel-joseph-lewis'
    assert 7700 <= a.port <= 7799
    bind = tmp_path / 'sentinel' / 'joseph-lewis'
    assert bind.is_dir()

    run = docker.runs()[0]
    assert _argv_value(run, '-v') == f'{bind}:/data'
    assert _argv_value(run, '-p') == f'127.0.0.1:{a.port}:7777'
    assert 'SENTINEL_API_TOKEN=sek-ret' in _env_values(run)

    # Opt out → container removed + bind dir gone + port released.
    docker.calls.clear()
    out = apply_category_c_actions([], state, runtime)
    assert len(out) == 1 and out[0].success
    assert out[0].kind == ActionKind.REMOVE_C_CONTAINER
    assert not bind.exists()
    assert state.existing_containers == {}


def test_obsidian_no_volume_extra_hosts_and_vault_archive(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Obsidian: NO `-v` (Windows-host vault), env passthrough + `--add-host`;
    opt-out removes only the container (vault archived = untouched)."""
    monkeypatch.setenv('OBSIDIAN_API_KEY', 'obs-key')
    monkeypatch.setenv('OBSIDIAN_BASE_URL', 'https://host.docker.internal:27124')
    docker = FakeDocker()
    runtime = _full_runtime(tmp_path, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('obsidian', 'brother', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1 and actions[0].success
    run = docker.runs()[0]
    assert _argv_value(run, '-v') is None            # NONE volume kind
    assert _argv_value(run, '--add-host') == 'host.docker.internal:host-gateway'
    assert 3000 <= actions[0].port <= 3099
    envs = _env_values(run)
    assert 'OBSIDIAN_API_KEY=obs-key' in envs
    assert 'OBSIDIAN_BASE_URL=https://host.docker.internal:27124' in envs

    docker.calls.clear()
    out = apply_category_c_actions([], state, runtime)
    assert len(out) == 1 and out[0].success
    assert len(docker.rms()) == 1
    assert state.existing_containers == {}


def test_mempalace_named_volume_run_user_and_volume_archive(
    tmp_path: Path,
) -> None:
    """MemPalace: per-user NAMED volume + `--user 0:0` + bootstrap command;
    opt-out KEEPS the named volume (volume_archive → no `docker volume rm`)."""
    docker = FakeDocker()
    runtime = _full_runtime(tmp_path, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('mempalace', 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1 and actions[0].success
    a = actions[0]
    assert a.volume_name == 'oh-mcp-mempalace-joseph-lewis-data'
    run = docker.runs()[0]
    assert _argv_value(run, '-v') == 'oh-mcp-mempalace-joseph-lewis-data:/data'
    assert _argv_value(run, '--user') == '0:0'
    assert 8700 <= a.port <= 8799
    # No per-user host dir is created for a NAMED volume.
    assert not (tmp_path / 'mempalace' / 'joseph-lewis').exists()
    # The bootstrap command survives to the end of the argv.
    assert run[-1].startswith('export HOME=/data')

    docker.calls.clear()
    out = apply_category_c_actions([], state, runtime)
    assert len(out) == 1 and out[0].success
    # Container removed, but the named volume is NOT torn down (archived).
    assert docker.rms() == [['docker', 'rm', '-f', 'oh-mcp-mempalace-joseph-lewis']]
    assert all(c[:3] != ['docker', 'volume', 'rm'] for c in docker.calls)


def test_dbmcp_env_file_no_publish_and_secrets_archive(
    tmp_path: Path,
) -> None:
    """DBMCP: `--env-file` from secrets, NO `-p`/port (publish_host False);
    opt-out archives the `.env` (renamed aside, not deleted)."""
    secrets_root = tmp_path / 'secrets'
    env_file = secrets_root / 'joseph-lewis' / 'dbmcp.env'
    env_file.parent.mkdir(parents=True)
    env_file.write_text('DBMCP_TARGETS=Server=db;...\n')
    docker = FakeDocker()
    runtime = _full_runtime(tmp_path, docker, secrets_root=secrets_root)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('dbmcp', 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1 and actions[0].success
    a = actions[0]
    assert a.port is None                       # publish_host False → no port
    run = docker.runs()[0]
    assert _argv_value(run, '-p') is None
    assert _argv_value(run, '--env-file') == str(env_file)

    docker.calls.clear()
    out = apply_category_c_actions([], state, runtime)
    assert len(out) == 1 and out[0].success
    # .env archived (moved aside), original gone.
    assert not env_file.exists()
    archived = list(env_file.parent.glob('dbmcp.env.archived-*'))
    assert len(archived) == 1


def test_dbmcp_without_secrets_file_is_skipped_not_launched(
    tmp_path: Path,
) -> None:
    """A DBMCP opt-in with no secrets `.env` must NOT launch a crash-looping
    credential-less container — it lands a SKIP_MISSING_SECRETS_FILE."""
    docker = FakeDocker()
    runtime = _full_runtime(tmp_path, docker, secrets_root=tmp_path / 'secrets')
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('dbmcp', 'nobody', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.SKIP_MISSING_SECRETS_FILE
    assert actions[0].success is False
    assert docker.runs() == []
    assert state.existing_containers == {}


def test_four_promoted_mcps_use_their_declared_volume_kinds() -> None:
    """The cat-A/B → C promotion mapped each MCP to the right storage shape +
    cleanup strategy (the per-MCP quirks T-MP-29 keeps isolated)."""
    cfgs = default_category_c_configs()
    assert cfgs['sentinel'].volume_kind == VolumeKind.BIND
    assert cfgs['obsidian'].volume_kind == VolumeKind.NONE
    assert cfgs['mempalace'].volume_kind == VolumeKind.NAMED
    assert cfgs['dbmcp'].volume_kind == VolumeKind.NONE
    assert cfgs['dbmcp'].publish_host is False
    assert cfgs['mempalace'].cleanup_strategy == CleanupStrategy.VOLUME_ARCHIVE
    assert cfgs['obsidian'].cleanup_strategy == CleanupStrategy.VAULT_ARCHIVE
    assert cfgs['dbmcp'].cleanup_strategy == CleanupStrategy.SECRETS_ARCHIVE
    assert cfgs['sentinel'].cleanup_strategy == CleanupStrategy.HARD_DELETE_IMMEDIATE


# ─── T-MP-32: comprehensive per-MCP error-path matrix ────────────────────────
#
# T-MP-29 proved each promoted MCP's distinguishing HAPPY-path quirk above.
# T-MP-32 fills in the FAILURE matrix for the four cat-A/B → C promoted MCPs
# (sentinel / obsidian / mempalace / dbmcp), reusing the same `FakeDocker` stub
# pattern as the Playwright / Marionette cases: a non-zero `docker run`, a
# throwing runner, and a failed opt-out `docker rm` must each become a
# `success=False` ActionRecord — never a raised exception (the reconciler's 60s
# timer contract) — leaving state consistent. (The WindowsBridge HTTP caller
# half of T-MP-32 lives in `test_http_windows_bridge_caller.py`.)

_PROMOTED_MCPS = ['sentinel', 'obsidian', 'mempalace', 'dbmcp']


def _runtime_for_promoted(
    mcp: str, tmp_path: Path, docker: FakeDocker,
) -> CategoryCRuntime:
    """A full six-MCP runtime; for DBMCP it also seeds the per-user secrets
    `.env` (without it DBMCP would SKIP rather than reach the create path)."""
    secrets_root: Path | None = None
    if mcp == 'dbmcp':
        secrets_root = tmp_path / 'secrets'
        env_file = secrets_root / 'joseph-lewis' / 'dbmcp.env'
        env_file.parent.mkdir(parents=True)
        env_file.write_text('DBMCP_TARGETS=Server=db;...\n')
    return _full_runtime(tmp_path, docker, secrets_root=secrets_root)


@pytest.mark.parametrize('mcp', _PROMOTED_MCPS)
def test_promoted_mcp_docker_run_failure_records_failure(
    mcp: str, tmp_path: Path,
) -> None:
    """A non-zero `docker run` for any promoted MCP is a `success=False`
    CREATE record, never raised; nothing is left in state."""
    docker = FakeDocker(run_returncode=1, run_stderr='image pull failed')
    runtime = _runtime_for_promoted(mcp, tmp_path, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry(mcp, 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.CREATE_C_CONTAINER
    assert actions[0].success is False
    assert 'image pull failed' in (actions[0].error or '')
    assert state.existing_containers == {}


@pytest.mark.parametrize('mcp', _PROMOTED_MCPS)
def test_promoted_mcp_runner_that_throws_is_captured(
    mcp: str, tmp_path: Path,
) -> None:
    """An injected runner that THROWS on `docker run` is still converted to a
    failure record — the no-raise contract holds for every promoted MCP."""
    docker = FakeDocker(run_raises=RuntimeError('docker daemon unreachable'))
    runtime = _runtime_for_promoted(mcp, tmp_path, docker)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry(mcp, 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].success is False
    assert 'docker daemon unreachable' in (actions[0].error or '')
    assert state.existing_containers == {}


@pytest.mark.parametrize('mcp', _PROMOTED_MCPS)
def test_promoted_mcp_failed_opt_out_rm_keeps_state(
    mcp: str, tmp_path: Path,
) -> None:
    """If opt-out `docker rm -f` fails the container may still be live, so its
    state + port are KEPT for the next pass to retry — no phantom-free port,
    no premature storage cleanup."""
    docker = FakeDocker()
    runtime = _runtime_for_promoted(mcp, tmp_path, docker)
    state = CategoryCExistingState()

    apply_category_c_actions(
        [PerUserContainerEntry(mcp, 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    container = f'oh-mcp-{mcp}-joseph-lewis'
    assert container in state.existing_containers
    docker.calls.clear()
    docker.rm_returncode = 1
    docker.rm_stderr = 'container still running'

    actions = apply_category_c_actions([], state, runtime)

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.REMOVE_C_CONTAINER
    assert actions[0].success is False
    assert container in state.existing_containers


def test_dbmcp_skip_when_secrets_root_unconfigured(tmp_path: Path) -> None:
    """DBMCP with no `secrets_root` at all (not just a missing file) must SKIP
    rather than launch a credential-less crash-looping container."""
    docker = FakeDocker()
    runtime = _full_runtime(tmp_path, docker, secrets_root=None)
    state = CategoryCExistingState()

    actions = apply_category_c_actions(
        [PerUserContainerEntry('dbmcp', 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.SKIP_MISSING_SECRETS_FILE
    assert actions[0].success is False
    assert 'secrets_root not configured' in (actions[0].error or '')
    assert docker.runs() == []
    assert state.existing_containers == {}


def test_dbmcp_opt_out_without_secrets_root_records_archive_error(
    tmp_path: Path,
) -> None:
    """A live DBMCP container recovered cold-boot, but `secrets_root` is now
    unset: the container is still `docker rm`'d, but the `.env` archive step
    records an error (success=False) rather than silently passing."""
    docker = FakeDocker()
    runtime = _full_runtime(tmp_path, docker, secrets_root=None)
    state = CategoryCExistingState(existing_containers={
        'oh-mcp-dbmcp-joseph-lewis': CategoryCContainerInfo('dbmcp', 'joseph-lewis', None),
    })

    actions = apply_category_c_actions([], state, runtime)

    assert len(actions) == 1
    a = actions[0]
    assert a.kind == ActionKind.REMOVE_C_CONTAINER
    assert a.success is False
    assert 'secrets_root not configured' in (a.error or '')
    # docker rm WAS issued (the container is gone); only the archive failed.
    assert len(docker.rms()) == 1
    assert state.existing_containers == {}


def test_named_volume_hard_delete_issues_docker_volume_rm(tmp_path: Path) -> None:
    """The NAMED-volume + hard-delete cleanup branch (no default MCP uses it —
    mempalace is NAMED but volume-archive) issues a `docker volume rm -f` for
    the per-user named volume. Exercised via a synthetic config so the branch
    is regression-guarded for any future NAMED hard-delete MCP."""
    docker = FakeDocker()
    cfg = CategoryCMcpConfig(
        mcp_name='mempalace',
        image='pockethands-mcp-mempalace:from-catalog',
        container_port=8765,
        port_lo=8700,
        port_hi=8799,
        data_root=Path('/data/mempalace'),  # inert — NAMED kind
        volume_kind=VolumeKind.NAMED,
        cleanup_strategy=CleanupStrategy.HARD_DELETE_IMMEDIATE,
    )
    runtime = CategoryCRuntime(mcp_configs={'mempalace': cfg}, docker_runner=docker)
    state = CategoryCExistingState()

    apply_category_c_actions(
        [PerUserContainerEntry('mempalace', 'joseph-lewis', 'container_per_user')],
        state, runtime,
    )
    docker.calls.clear()

    out = apply_category_c_actions([], state, runtime)

    assert len(out) == 1 and out[0].success
    assert out[0].volume_name == 'oh-mcp-mempalace-joseph-lewis-data'
    assert ['docker', 'volume', 'rm', '-f', 'oh-mcp-mempalace-joseph-lewis-data'] in docker.calls
    assert state.existing_containers == {}
