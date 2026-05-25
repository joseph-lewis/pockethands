"""Integration tests for T-AP2-RC3d — category-D shared-container actions.

Headline exit criterion from `.ralph/tracker.md`:
    "Reconciler actions for category D (stateless). Pass-through: ensure
     shared container exists, no per-user logic. Exit: integration test
     asserts no per-user resources created for a category-D entry."

Test plan:
  1. Build a MIXED desired-state list — one category-D `SharedContainerEntry`
     PLUS per-user entries (`PerUserResourceEntry`, `PerUserContainerEntry`,
     `PerUserPerProjectContainerEntry`) for several synthetic users — and run
     `apply_category_d_actions` with a recording fake-Docker shim.
  2. Assert the HEADLINE property: exactly ONE shared container is created,
     its name is `oh-mcp-${mcp}` with NO `user_safe_id` suffix, the `docker
     run` argv has NO `-v` bind mount, and the action record carries no
     per-user field — i.e. no per-user resources were created for the
     category-D entry, and the per-user entries flowed straight past.

Additional scoped tests cover:
  - two category-D MCPs → two shared containers in deterministic order,
  - idempotency — a second identical pass is a no-op,
  - the remove phase (MCP no longer desired → `docker rm -f`, no archive),
  - a failed `docker rm` keeps the container's state for a retry,
  - a docker-run failure recorded as `success=False`, never raised,
  - an injected DockerRunner that THROWS is still converted to a failure
    record — the reconciler-no-raise contract,
  - a category-A `SharedContainerEntry` (not in `mcp_configs`) is ignored,
  - a desired-state of ONLY per-user entries yields zero actions,
  - `inspect_existing_state` recovers shared containers and never mistakes a
    category-C per-user container for one.
"""
from __future__ import annotations

from dataclasses import dataclass, field, fields
from pathlib import Path
from typing import Any

import pytest

from openhands.server.mcp_catalog.per_user_category_d_actions import (
    ActionKind,
    ActionRecord,
    CategoryDExistingState,
    CategoryDMcpConfig,
    CategoryDRuntime,
    CategoryDSharedContainerInfo,
    apply_category_d_actions,
    default_category_d_configs,
    inspect_existing_state,
)
from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserContainerEntry,
    PerUserPerProjectContainerEntry,
    PerUserResourceEntry,
    SharedContainerEntry,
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


# ─── Common fixtures / helpers ───────────────────────────────────────────────


def _configs() -> dict[str, CategoryDMcpConfig]:
    """Two hypothetical category-D MCPs per PRD §4.7 (shadcn, magic).

    No catalog YAML carries `isolation.category: D` yet, so tests inject
    their own configs — these mirror what production would wire when a
    stateless tool is finally added to the catalog.
    """
    return {
        'shadcn': CategoryDMcpConfig(
            mcp_name='shadcn',
            image='oh-mcp-shadcn:latest',
            container_port=8940,
            host_port=6300,
            command=('--stdio',),
        ),
        'magic': CategoryDMcpConfig(
            mcp_name='magic',
            image='oh-mcp-magic:latest',
            container_port=8941,
            host_port=6301,
        ),
    }


def _runtime(docker: FakeDocker, configs: dict | None = None) -> CategoryDRuntime:
    return CategoryDRuntime(
        mcp_configs=configs if configs is not None else _configs(),
        docker_runner=docker,
    )


def _argv_value(argv: list[str], flag: str) -> str | None:
    """Return the token following the FIRST `flag` in `argv`, or None."""
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None


# ─── Headline test ───────────────────────────────────────────────────────────


def test_category_d_entry_creates_one_shared_container_no_per_user_resources() -> None:
    """The RC3d exit criterion.

    A mixed desired-state — a category-D `SharedContainerEntry` for `shadcn`
    PLUS per-user entries for three users across categories A/B/C — must
    produce exactly ONE shared container and ZERO per-user resources for the
    category-D entry.
    """
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    desired = [
        # The category-D entry under test — ONE shared container, no users.
        SharedContainerEntry('shadcn'),
        # Per-user entries for several users — RC3d must ignore ALL of these.
        PerUserResourceEntry('obsidian', 'joseph-lewis', 'vault_dir'),
        PerUserResourceEntry('obsidian', 'brother', 'vault_dir'),
        PerUserContainerEntry('playwright', 'joseph-lewis', 'container_per_user'),
        PerUserContainerEntry('marionette', 'brother', 'emulator_avd'),
        PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'prod'),
        # Category A also emits a SharedContainerEntry — not a category-D MCP,
        # so RC3d leaves it for the category-A layer.
        SharedContainerEntry('obsidian'),
    ]
    actions = apply_category_d_actions(desired, state, runtime)

    # 1) Exactly ONE action — create the single shared `shadcn` container.
    assert [(a.kind, a.mcp_name) for a in actions] == [
        (ActionKind.CREATE_SHARED_CONTAINER, 'shadcn'),
    ]
    assert actions[0].success
    assert actions[0].container_name == 'oh-mcp-shadcn'

    # 2) Exactly ONE `docker run`; the container name has NO per-user suffix.
    runs = docker.runs()
    assert len(runs) == 1
    assert _argv_value(runs[0], '--name') == 'oh-mcp-shadcn'

    # 3) HEADLINE: no per-user resources. No `-v` bind mount at all (stateless
    #    tools persist nothing). No per-user volume dir, no per-user port.
    assert '-v' not in runs[0]
    # Port is the FIXED catalog host port — not a pool allocation.
    pub = _argv_value(runs[0], '-p')
    assert pub == '127.0.0.1:6300:8940'
    assert _argv_value(runs[0], '--security-opt') == 'no-new-privileges:true'

    # 4) The action record itself carries no per-user field — `user_safe_id`
    #    is unrepresentable in category D by construction.
    record_fields = {f.name for f in fields(ActionRecord)}
    assert 'user_safe_id' not in record_fields
    assert 'volume_path' not in record_fields

    # 5) State reflects exactly one shared container.
    assert set(state.existing_containers) == {'oh-mcp-shadcn'}
    assert state.existing_containers['oh-mcp-shadcn'] == (
        CategoryDSharedContainerInfo(mcp_name='shadcn')
    )


def test_only_per_user_entries_yields_zero_actions() -> None:
    """A desired-state with NO category-D shared entry — only per-user entries
    — produces no actions and touches docker not at all (pure pass-through)."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    actions = apply_category_d_actions(
        [
            PerUserResourceEntry('mempalace', 'joseph-lewis', 'palace_dir'),
            PerUserContainerEntry('playwright', 'brother', None),
            PerUserPerProjectContainerEntry('dbmcp', 'brother', 'staging'),
        ],
        state, runtime,
    )
    assert actions == []
    assert docker.calls == []
    assert state.existing_containers == {}


# ─── Multiple MCPs / determinism ─────────────────────────────────────────────


def test_two_category_d_mcps_create_two_shared_containers_in_order() -> None:
    """Two category-D MCPs → two shared containers, sorted by mcp_name."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    actions = apply_category_d_actions(
        [SharedContainerEntry('shadcn'), SharedContainerEntry('magic')],
        state, runtime,
    )
    assert [(a.kind, a.mcp_name) for a in actions] == [
        (ActionKind.CREATE_SHARED_CONTAINER, 'magic'),
        (ActionKind.CREATE_SHARED_CONTAINER, 'shadcn'),
    ]
    assert all(a.success for a in actions)
    assert set(state.existing_containers) == {'oh-mcp-magic', 'oh-mcp-shadcn'}
    # Each MCP got its OWN fixed host port from its config.
    by_name = {a.mcp_name: a for a in actions}
    assert by_name['magic'].host_port == 6301
    assert by_name['shadcn'].host_port == 6300


def test_duplicate_shared_entries_create_one_container() -> None:
    """A category-D MCP listed twice in the desired-state (e.g. two users both
    opted in, before RC1 dedups) still yields ONE shared container."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    actions = apply_category_d_actions(
        [SharedContainerEntry('shadcn'), SharedContainerEntry('shadcn')],
        state, runtime,
    )
    assert len(actions) == 1
    assert len(docker.runs()) == 1


def test_second_pass_with_same_desired_is_a_no_op() -> None:
    """Idempotency — the 60s timer must not re-launch an existing container."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()
    desired = [SharedContainerEntry('shadcn'), SharedContainerEntry('magic')]

    apply_category_d_actions(desired, state, runtime)
    docker.calls.clear()

    actions_2 = apply_category_d_actions(desired, state, runtime)
    assert actions_2 == []
    assert docker.calls == []


# ─── Remove phase ────────────────────────────────────────────────────────────


def test_mcp_no_longer_desired_removes_shared_container() -> None:
    """When no user wants a category-D MCP, its shared container is removed —
    `docker rm -f`, no archive (stateless: nothing to preserve)."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    apply_category_d_actions([SharedContainerEntry('shadcn')], state, runtime)
    assert 'oh-mcp-shadcn' in state.existing_containers
    docker.calls.clear()

    actions = apply_category_d_actions([], state, runtime)
    assert [(a.kind, a.container_name) for a in actions] == [
        (ActionKind.REMOVE_SHARED_CONTAINER, 'oh-mcp-shadcn'),
    ]
    assert actions[0].success
    assert docker.rms() == [['docker', 'rm', '-f', 'oh-mcp-shadcn']]
    assert state.existing_containers == {}


def test_failed_docker_rm_keeps_state_for_retry() -> None:
    """A container that won't stop must keep its state entry so the next pass
    retries — it must not silently vanish."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    apply_category_d_actions([SharedContainerEntry('shadcn')], state, runtime)
    docker.calls.clear()
    docker.rm_returncode = 1
    docker.rm_stderr = 'container still running'

    actions = apply_category_d_actions([], state, runtime)
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.REMOVE_SHARED_CONTAINER
    assert actions[0].success is False
    assert 'state kept' in (actions[0].error or '')
    assert 'oh-mcp-shadcn' in state.existing_containers


def test_create_and_remove_in_one_pass() -> None:
    """A single pass can both create a newly-desired MCP and remove one that
    is no longer wanted — create before remove, each phase sorted."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    # `magic` already running; desired-state now wants only `shadcn`.
    state = CategoryDExistingState(existing_containers={
        'oh-mcp-magic': CategoryDSharedContainerInfo(mcp_name='magic'),
    })

    actions = apply_category_d_actions(
        [SharedContainerEntry('shadcn')], state, runtime,
    )
    assert [(a.kind, a.mcp_name) for a in actions] == [
        (ActionKind.CREATE_SHARED_CONTAINER, 'shadcn'),
        (ActionKind.REMOVE_SHARED_CONTAINER, 'magic'),
    ]
    assert set(state.existing_containers) == {'oh-mcp-shadcn'}


# ─── Failure paths ───────────────────────────────────────────────────────────


def test_docker_run_failure_records_failure_not_raised() -> None:
    """A non-zero `docker run` is a `success=False` record, never raised."""
    docker = FakeDocker(run_returncode=1, run_stderr='image pull failed')
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    actions = apply_category_d_actions(
        [SharedContainerEntry('shadcn')], state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.CREATE_SHARED_CONTAINER
    assert actions[0].success is False
    assert 'image pull failed' in (actions[0].error or '')
    # A failed create leaves no state entry — next pass retries.
    assert state.existing_containers == {}


def test_injected_runner_that_throws_is_converted_to_failure() -> None:
    """The reconciler-no-raise contract — even a throwing runner is captured."""
    docker = FakeDocker(run_raises=RuntimeError('docker daemon unreachable'))
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    actions = apply_category_d_actions(
        [SharedContainerEntry('shadcn')], state, runtime,
    )
    assert len(actions) == 1
    assert actions[0].success is False
    assert 'docker daemon unreachable' in (actions[0].error or '')


def test_throwing_rm_runner_is_converted_to_failure() -> None:
    """A throwing runner on the remove path is also captured, state kept."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()
    apply_category_d_actions([SharedContainerEntry('shadcn')], state, runtime)

    docker.rm_raises = RuntimeError('docker daemon unreachable')
    actions = apply_category_d_actions([], state, runtime)
    assert len(actions) == 1
    assert actions[0].kind == ActionKind.REMOVE_SHARED_CONTAINER
    assert actions[0].success is False
    assert 'docker daemon unreachable' in (actions[0].error or '')
    # rm raised → state entry kept for the next pass.
    assert 'oh-mcp-shadcn' in state.existing_containers


def test_non_category_d_shared_entry_is_ignored() -> None:
    """A `SharedContainerEntry` for an MCP not in `mcp_configs` (a category-A
    MCP) is ignored — RC3d leaves it for the category-A layer (RC3a)."""
    docker = FakeDocker()
    runtime = _runtime(docker)
    state = CategoryDExistingState()

    actions = apply_category_d_actions(
        [SharedContainerEntry('sentinel'), SharedContainerEntry('mempalace')],
        state, runtime,
    )
    assert actions == []
    assert docker.calls == []
    assert state.existing_containers == {}


def test_default_category_d_configs_is_empty() -> None:
    """No catalog YAML carries `isolation.category: D` yet (PRD §2 line 63);
    the production default is therefore an empty config map."""
    assert default_category_d_configs() == {}


# ─── Cold-boot inspection ────────────────────────────────────────────────────


def test_inspect_existing_state_recovers_shared_containers() -> None:
    """`docker ps` cold-boot scan recovers `oh-mcp-${mcp}` by EXACT match —
    a category-C per-user container `oh-mcp-...-user` is never mistaken for
    a shared one."""
    docker = FakeDocker(
        ps_stdout='\n'.join([
            'oh-mcp-shadcn',
            'oh-mcp-magic',
            'oh-mcp-playwright-joseph-lewis',  # category C per-user — ignored
            'oh-mcp-sentinel',                 # not a configured D MCP — ignored
            'unrelated-container',
        ]),
    )
    state = inspect_existing_state({'shadcn', 'magic'}, docker_runner=docker)
    assert set(state.existing_containers) == {'oh-mcp-shadcn', 'oh-mcp-magic'}
    assert state.existing_containers['oh-mcp-shadcn'] == (
        CategoryDSharedContainerInfo(mcp_name='shadcn')
    )


def test_inspect_existing_state_empty_config_skips_docker() -> None:
    """With no configured category-D MCPs, the scan short-circuits — no
    `docker ps` is even issued."""
    docker = FakeDocker()
    state = inspect_existing_state(set(), docker_runner=docker)
    assert state.existing_containers == {}
    assert docker.calls == []


def test_inspect_existing_state_survives_docker_failure() -> None:
    """A failing `docker ps` yields an empty best-effort state, never raises."""
    docker = FakeDocker(ps_returncode=1, ps_stdout='')
    state = inspect_existing_state({'shadcn'}, docker_runner=docker)
    assert state.existing_containers == {}

    def _raise(*_a: Any, **_kw: Any) -> CompletedRun:
        raise RuntimeError('docker ps unreachable')

    state2 = inspect_existing_state({'shadcn'}, docker_runner=_raise)
    assert state2.existing_containers == {}


def test_inspect_then_apply_is_idempotent_after_cold_boot() -> None:
    """A reconciler restart: inspect recovers the live container, then a
    desired-state still wanting it is a no-op (no relaunch)."""
    scan_docker = FakeDocker(ps_stdout='oh-mcp-shadcn\noh-mcp-magic')
    state = inspect_existing_state({'shadcn', 'magic'}, docker_runner=scan_docker)

    docker = FakeDocker()
    runtime = _runtime(docker)
    actions = apply_category_d_actions(
        [SharedContainerEntry('shadcn'), SharedContainerEntry('magic')],
        state, runtime,
    )
    assert actions == []
    assert docker.calls == []
