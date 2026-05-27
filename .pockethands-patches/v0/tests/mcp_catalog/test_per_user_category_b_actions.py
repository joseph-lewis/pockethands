"""Integration tests for T-AP2-RC3b — category-B create/remove actions.

Headline exit criterion from `.ralph/tracker.md`:
    "integration test with fake creds + fake Docker; asserts container spawned
     with `--env-file` pointing to per-user secrets path."

Test plan:
  1. Set up an ephemeral tmp FileSecretsStore root with fake per-user `.env`
     credential files + a recording fake-Docker shim.
  2. Build a desired-state list for two synthetic opt-in users — joseph-lewis
     (two projects) and brother (one) — all category B (DBMCP).
  3. Run `apply_category_b_actions` and assert:
       - one `docker run` per project, in deterministic (user, project) order;
       - every launch carries `--env-file <secrets_root>/<user>/dbmcp/<proj>.env`
         pointing at THAT user's secrets path (the headline assertion);
       - container names follow `oh-mcp-dbmcp-${user}-${project}`;
       - each container gets a distinct loopback-bound host port.
  4. Re-run with the same inputs → no new actions (idempotency).

Additional scoped tests cover:
  - the remove phase (opt-out → `docker rm -f` + the secrets `.env` deleted,
    no archive — PRD §4.4 — + the port released),
  - a failed `docker rm` keeps the port + state (no phantom-free port),
  - missing-secrets-file refusal (no container launched without creds),
  - adversarial / normalizable `user_safe_id` + `project` rejection — the
    validator REJECTS, never normalises (T-AP-E5 + aliasing guard),
  - docker-launch failure recorded as `success=False`, never raised,
  - an injected DockerRunner that THROWS is still converted to a failure
    record — the reconciler-no-raise contract,
  - `inspect_existing_state` cold-boot `docker ps` scan + secrets-tree identity
    recovery, so opt-out after a restart still deletes credentials.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest

from openhands.server.mcp_catalog.per_user_category_b_actions import (
    ActionKind,
    CategoryBExistingState,
    CategoryBRuntime,
    DbmcpContainerInfo,
    RangePortAllocator,
    _container_name,
    apply_category_b_actions,
    inspect_existing_state,
)
from openhands.server.mcp_catalog.per_user_desired_state import (
    PerUserPerProjectContainerEntry,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

# Deprecated 2026-05-27 — category B is legacy after the MCP A→C promotion.
# Kept passing so we know the code still works if a future MCP ever needs it.
pytestmark = [pytest.mark.integration, pytest.mark.deprecated]


# ─── Fakes ───────────────────────────────────────────────────────────────────


@dataclass
class FakeDocker:
    """Records every docker shell-out and answers per subcommand.

    `run`/`rm`/`ps` return codes (and `ps` stdout) are independently settable.
    `run_raises`/`rm_raises` force the runner itself to throw — exercising the
    reconciler-no-raise contract (a real `DockerRunner` is wrapped, but a
    custom one might not be).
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


@pytest.fixture
def secrets_root(tmp_path: Path) -> Path:
    root = tmp_path / 'secrets'
    root.mkdir()
    return root


def _write_creds(secrets_root: Path, user: str, project: str) -> Path:
    """Create a fake per-user-per-project `.env` credential file (mode 0600)."""
    env_file = secrets_root / user / 'dbmcp' / f'{project}.env'
    env_file.parent.mkdir(parents=True, exist_ok=True)
    env_file.write_text('DBMCP_TARGETS=Server=db;User=sa;Password=hunter2;\n')
    env_file.chmod(0o600)
    return env_file


def _runtime(secrets_root: Path, docker: FakeDocker) -> CategoryBRuntime:
    return CategoryBRuntime(
        secrets_root=secrets_root,
        docker_runner=docker,
        port_allocator=RangePortAllocator(lo=5000, hi=5999),
    )


def _argv_value(argv: list[str], flag: str) -> str | None:
    """Return the token following `flag` in `argv`, or None."""
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None


# ─── Headline test ───────────────────────────────────────────────────────────


def test_two_users_opt_into_dbmcp_projects_spawn_with_per_user_env_file(
    secrets_root: Path,
) -> None:
    """The RC3b exit criterion.

    Two synthetic users — joseph-lewis (alerc8, mvrassist) + brother (homedb) —
    each project gets a `docker run` whose `--env-file` points at THAT user's
    own secrets path. Containers are named per the catalog template; ports are
    distinct and loopback-bound.
    """
    docker = FakeDocker()
    runtime = _runtime(secrets_root, docker)
    state = CategoryBExistingState()

    _write_creds(secrets_root, 'joseph-lewis', 'alerc8')
    _write_creds(secrets_root, 'joseph-lewis', 'mvrassist')
    _write_creds(secrets_root, 'brother', 'homedb')

    desired = [
        PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'alerc8'),
        PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'mvrassist'),
        PerUserPerProjectContainerEntry('dbmcp', 'brother', 'homedb'),
    ]
    actions = apply_category_b_actions(desired, state, runtime)

    # 1) Three create actions, sorted by (user_safe_id, project_safe_id).
    assert [(a.kind, a.user_safe_id, a.project_safe_id) for a in actions] == [
        (ActionKind.CREATE_DBMCP_CONTAINER, 'brother', 'homedb'),
        (ActionKind.CREATE_DBMCP_CONTAINER, 'joseph-lewis', 'alerc8'),
        (ActionKind.CREATE_DBMCP_CONTAINER, 'joseph-lewis', 'mvrassist'),
    ]
    assert all(a.success for a in actions), [a for a in actions if not a.success]

    # 2) HEADLINE: each docker run carries `--env-file` -> that user's path.
    runs = docker.runs()
    assert len(runs) == 3
    env_files = {_argv_value(r, '--name'): _argv_value(r, '--env-file') for r in runs}
    assert env_files == {
        'oh-mcp-dbmcp-brother_homedb':
            str(secrets_root / 'brother' / 'dbmcp' / 'homedb.env'),
        'oh-mcp-dbmcp-joseph-lewis_alerc8':
            str(secrets_root / 'joseph-lewis' / 'dbmcp' / 'alerc8.env'),
        'oh-mcp-dbmcp-joseph-lewis_mvrassist':
            str(secrets_root / 'joseph-lewis' / 'dbmcp' / 'mvrassist.env'),
    }
    # The action records agree with the argv.
    for a in actions:
        assert a.env_file == str(
            secrets_root / a.user_safe_id / 'dbmcp' / f'{a.project_safe_id}.env'
        )
        assert a.container_name == f'oh-mcp-dbmcp-{a.user_safe_id}_{a.project_safe_id}'

    # 3) Distinct host ports, published on LOOPBACK ONLY (a DBMCP container
    #    holds live DB credentials — it must not be reachable off-host).
    ports = [a.port for a in actions]
    assert len(set(ports)) == 3
    for r in runs:
        pub = _argv_value(r, '-p')
        assert pub is not None
        assert pub.startswith('127.0.0.1:') and pub.endswith(':5050')

    # 4) State reflects the three live containers with full identity recorded.
    assert set(state.existing_containers) == set(env_files)
    jl = state.existing_containers['oh-mcp-dbmcp-joseph-lewis_alerc8']
    assert jl.user_safe_id == 'joseph-lewis' and jl.project_safe_id == 'alerc8'
    assert jl.port in ports


def test_second_pass_with_same_desired_is_a_no_op(secrets_root: Path) -> None:
    """Idempotency — the 60s timer must not re-launch existing containers."""
    docker = FakeDocker()
    runtime = _runtime(secrets_root, docker)
    state = CategoryBExistingState()
    _write_creds(secrets_root, 'joseph-lewis', 'alerc8')
    desired = [PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'alerc8')]

    apply_category_b_actions(desired, state, runtime)
    docker.calls.clear()

    actions_2 = apply_category_b_actions(desired, state, runtime)
    assert actions_2 == []
    assert docker.calls == []


def test_hyphenated_ids_do_not_alias_onto_one_container(
    secrets_root: Path,
) -> None:
    """REGRESSION: two distinct (user, project) pairs whose components differ
    only in where a `-` falls must NOT collapse onto one container.

    `(user='a-b', project='c')` and `(user='a', project='b-c')` would both
    produce `oh-mcp-dbmcp-a-b-c` under a naive all-hyphen join — the second
    would then be skipped as 'already running', a cross-user DB-credential
    isolation failure. The `_` user/project separator keeps the names
    distinct so both containers are provisioned independently."""
    docker = FakeDocker()
    runtime = _runtime(secrets_root, docker)
    state = CategoryBExistingState()

    _write_creds(secrets_root, 'a-b', 'c')
    _write_creds(secrets_root, 'a', 'b-c')
    desired = [
        PerUserPerProjectContainerEntry('dbmcp', 'a-b', 'c'),
        PerUserPerProjectContainerEntry('dbmcp', 'a', 'b-c'),
    ]
    actions = apply_category_b_actions(desired, state, runtime)

    # Two separate creates — neither swallowed as a phantom duplicate.
    assert len(actions) == 2
    assert all(a.kind == ActionKind.CREATE_DBMCP_CONTAINER for a in actions)
    assert all(a.success for a in actions), [a for a in actions if not a.success]

    # Two distinct docker runs, two distinct container names.
    names = sorted(_argv_value(r, '--name') for r in docker.runs())
    assert names == ['oh-mcp-dbmcp-a-b_c', 'oh-mcp-dbmcp-a_b-c']
    assert set(state.existing_containers) == set(names)

    # Each carries its OWN user's secrets path — no cross-user reuse.
    env_by_name = {
        _argv_value(r, '--name'): _argv_value(r, '--env-file')
        for r in docker.runs()
    }
    assert env_by_name['oh-mcp-dbmcp-a-b_c'] == str(
        secrets_root / 'a-b' / 'dbmcp' / 'c.env')
    assert env_by_name['oh-mcp-dbmcp-a_b-c'] == str(
        secrets_root / 'a' / 'dbmcp' / 'b-c.env')


# ─── _container_name injectivity (T-MP-36 regression) ────────────────────────
#
# The PRD's literal template `oh-mcp-dbmcp-${user}-${project}` joins every
# component with `-`, but both ids legitimately contain `-`, so an all-hyphen
# join is NOT injective: `(user='a-b', project='c')` and `(user='a',
# project='b-c')` both collapse onto `oh-mcp-dbmcp-a-b-c`. `_container_name`
# therefore separates the user/project boundary with `_` — a character the
# safe-id regex `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` can never produce. These
# tests pin that deviation at the helper level so a future "tidy-up back to the
# literal PRD hyphen template" can't silently re-introduce the cross-user
# aliasing it guards against. (`test_hyphenated_ids_do_not_alias_onto_one_container`
# above covers the same property end-to-end through `apply_category_b_actions`.)


def test_container_name_uses_underscore_boundary_between_user_and_project() -> None:
    """The user/project boundary is `_`, the mcp prefix stays `-`-joined."""
    assert _container_name('dbmcp', 'joseph-lewis', 'alerc8') == (
        'oh-mcp-dbmcp-joseph-lewis_alerc8'
    )
    # Exactly one `_` (the boundary) — the safe-id regex can never emit one.
    assert _container_name('dbmcp', 'joseph-lewis', 'alerc8').count('_') == 1
    # The `oh-mcp-${mcp}-` prefix is hyphen-joined and unambiguous.
    assert _container_name('dbmcp', 'a', 'b').startswith('oh-mcp-dbmcp-')


@pytest.mark.parametrize(
    ('left', 'right'),
    [
        (('dbmcp', 'a-b', 'c'), ('dbmcp', 'a', 'b-c')),
        (('dbmcp', 'github-123', 'x'), ('dbmcp', 'github', '123-x')),
        (('dbmcp', 'u', 'p-q-r'), ('dbmcp', 'u-p', 'q-r')),
    ],
)
def test_container_name_is_injective_for_hyphen_collision_pairs(
    left: tuple[str, str, str], right: tuple[str, str, str],
) -> None:
    """Distinct (user, project) pairs that would collide under an all-hyphen
    join must produce DISTINCT container names. Each pair below collapses to
    one name under the naive PRD template; `_container_name` keeps them apart."""
    assert _container_name(*left) != _container_name(*right)
    # Sanity-check the premise: the all-hyphen template DOES collide on these,
    # which is exactly the bug the `_` separator prevents.
    naive = lambda t: '-'.join(('oh-mcp', *t))  # noqa: E731 — local, test-only
    assert naive(left) == naive(right)


def test_container_name_is_injective_over_a_realistic_id_matrix() -> None:
    """No two distinct (user, project) pairs in a representative set share a
    name — the structural guarantee `apply_category_b_actions` relies on to
    avoid reusing one user's DB container for another's intent."""
    users = ['github-1', 'github-12', 'a-b', 'a', 'joseph-lewis']
    projects = ['c', 'b-c', 'alerc8', 'mvrassist', '1-x']
    pairs = [(u, p) for u in users for p in projects]
    names = [_container_name('dbmcp', u, p) for (u, p) in pairs]
    assert len(set(names)) == len(pairs), (
        'collision: distinct (user, project) pairs mapped to the same '
        'container name'
    )


# ─── Remove phase ────────────────────────────────────────────────────────────


def test_opt_out_removes_container_and_deletes_secrets_file(
    secrets_root: Path,
) -> None:
    """A project previously opted in, now NOT desired → `docker rm -f`, secrets
    `.env` deleted (no archive — PRD §4.4), port released."""
    docker = FakeDocker()
    allocator = RangePortAllocator(lo=5000, hi=5999)
    runtime = CategoryBRuntime(
        secrets_root=secrets_root, docker_runner=docker, port_allocator=allocator
    )
    state = CategoryBExistingState()

    jl_env = _write_creds(secrets_root, 'joseph-lewis', 'alerc8')
    br_env = _write_creds(secrets_root, 'brother', 'homedb')
    desired = [
        PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'alerc8'),
        PerUserPerProjectContainerEntry('dbmcp', 'brother', 'homedb'),
    ]
    apply_category_b_actions(desired, state, runtime)
    assert jl_env.is_file() and br_env.is_file()
    assert len(allocator.in_use) == 2
    docker.calls.clear()

    # brother opts his project out — only joseph-lewis remains desired.
    only_joseph = [PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'alerc8')]
    actions = apply_category_b_actions(only_joseph, state, runtime)

    assert len(actions) == 1
    rec = actions[0]
    assert rec.kind == ActionKind.REMOVE_DBMCP_CONTAINER
    assert rec.container_name == 'oh-mcp-dbmcp-brother_homedb'
    assert rec.success

    # docker rm -f was issued for brother's container only.
    assert docker.rms() == [['docker', 'rm', '-f', 'oh-mcp-dbmcp-brother_homedb']]

    # brother's secrets .env is gone; joseph's untouched.
    assert not br_env.is_file()
    assert jl_env.is_file()

    # brother's port was released; joseph's still held.
    assert len(allocator.in_use) == 1
    assert 'oh-mcp-dbmcp-brother_homedb' not in state.existing_containers
    assert 'oh-mcp-dbmcp-joseph-lewis_alerc8' in state.existing_containers


def test_failed_docker_rm_keeps_port_and_state(secrets_root: Path) -> None:
    """`docker rm -f` non-zero → action `success=False`, and the container's
    port + state are KEPT — a still-running container must not free its port."""
    docker = FakeDocker()
    allocator = RangePortAllocator(lo=5000, hi=5999)
    runtime = CategoryBRuntime(
        secrets_root=secrets_root, docker_runner=docker, port_allocator=allocator
    )
    state = CategoryBExistingState()
    br_env = _write_creds(secrets_root, 'brother', 'homedb')
    apply_category_b_actions(
        [PerUserPerProjectContainerEntry('dbmcp', 'brother', 'homedb')],
        state, runtime,
    )
    assert len(allocator.in_use) == 1

    docker.rm_returncode = 1
    docker.rm_stderr = 'container still has running processes'
    actions = apply_category_b_actions([], state, runtime)

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.REMOVE_DBMCP_CONTAINER
    assert actions[0].success is False
    assert 'docker rm -f failed' in (actions[0].error or '')
    # Port + state + creds kept for the next pass to retry.
    assert len(allocator.in_use) == 1
    assert 'oh-mcp-dbmcp-brother_homedb' in state.existing_containers
    assert br_env.is_file()


# ─── Missing secrets ─────────────────────────────────────────────────────────


def test_missing_secrets_file_skips_launch(secrets_root: Path) -> None:
    """No `.env` on disk → SKIP_MISSING_SECRETS_FILE, zero docker calls.

    A DBMCP container with no credentials is useless and crash-loops — the
    reconciler refuses to launch it. (The API layer T-AP2-API3 is what writes
    the secrets file before enqueueing the opt-in.)
    """
    docker = FakeDocker()
    runtime = _runtime(secrets_root, docker)
    state = CategoryBExistingState()

    desired = [PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'alerc8')]
    actions = apply_category_b_actions(desired, state, runtime)

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.SKIP_MISSING_SECRETS_FILE
    assert actions[0].success is False
    assert docker.calls == []
    assert state.existing_containers == {}


# ─── Hardening — validator REJECTS, never normalises ─────────────────────────


# Includes path-traversal baits AND normalizable-but-unsafe values: the
# validator must REJECT `foo_bar` etc., not silently rewrite them to `foo-bar`
# (which would alias two distinct identities onto one container/secrets path).
_BAD_IDS = [
    '.', '..', '', '../escape', '/abs', '\\abs', '-leading-dash',
    'has space', 'under_score', 'dot.in.name', 'a/b', 'a' * 33,
]


@pytest.mark.parametrize('bad_user', _BAD_IDS)
def test_adversarial_user_safe_id_rejected_without_docker(
    secrets_root: Path, bad_user: str,
) -> None:
    """Invalid/normalizable user id → single SKIP record, no docker, no FS touch."""
    docker = FakeDocker()
    runtime = _runtime(secrets_root, docker)
    state = CategoryBExistingState()

    desired = [PerUserPerProjectContainerEntry('dbmcp', bad_user, 'alerc8')]
    actions = apply_category_b_actions(desired, state, runtime)

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.SKIP_INVALID_USER_SAFE_ID
    assert actions[0].success is False
    assert docker.calls == []
    assert state.existing_containers == {}


@pytest.mark.parametrize('bad_project', _BAD_IDS)
def test_adversarial_project_id_rejected_without_docker(
    secrets_root: Path, bad_project: str,
) -> None:
    """Invalid/normalizable project id → single SKIP record, no docker, no FS touch."""
    docker = FakeDocker()
    runtime = _runtime(secrets_root, docker)
    state = CategoryBExistingState()

    desired = [PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', bad_project)]
    actions = apply_category_b_actions(desired, state, runtime)

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.SKIP_INVALID_PROJECT_ID
    assert actions[0].success is False
    assert docker.calls == []
    assert state.existing_containers == {}


def test_docker_run_failure_is_recorded_and_releases_port(
    secrets_root: Path,
) -> None:
    """`docker run` non-zero → action `success=False`, port handed back, no raise."""
    docker = FakeDocker(run_returncode=125, run_stderr='image not found')
    allocator = RangePortAllocator(lo=5000, hi=5999)
    runtime = CategoryBRuntime(
        secrets_root=secrets_root, docker_runner=docker, port_allocator=allocator
    )
    state = CategoryBExistingState()
    _write_creds(secrets_root, 'joseph-lewis', 'alerc8')

    desired = [PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'alerc8')]
    actions = apply_category_b_actions(desired, state, runtime)

    assert len(actions) == 1
    rec = actions[0]
    assert rec.kind == ActionKind.CREATE_DBMCP_CONTAINER
    assert rec.success is False
    assert 'docker run failed' in (rec.error or '')
    # Port returned to the pool so a retry can reuse it.
    assert allocator.in_use == {}
    # Failed launch is NOT tracked as a live container.
    assert state.existing_containers == {}


# ─── No-raise contract — an injected runner that THROWS ──────────────────────


def test_docker_run_runner_that_raises_is_converted_not_propagated(
    secrets_root: Path,
) -> None:
    """A DockerRunner that throws on `docker run` → failure record, no raise,
    port released. The reconciler's 60s timer must never see an exception."""
    docker = FakeDocker(run_raises=TimeoutError('runner blew up'))
    allocator = RangePortAllocator(lo=5000, hi=5999)
    runtime = CategoryBRuntime(
        secrets_root=secrets_root, docker_runner=docker, port_allocator=allocator
    )
    state = CategoryBExistingState()
    _write_creds(secrets_root, 'joseph-lewis', 'alerc8')

    desired = [PerUserPerProjectContainerEntry('dbmcp', 'joseph-lewis', 'alerc8')]
    actions = apply_category_b_actions(desired, state, runtime)  # must not raise

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.CREATE_DBMCP_CONTAINER
    assert actions[0].success is False
    assert 'runner raised' in (actions[0].error or '')
    assert allocator.in_use == {}
    assert state.existing_containers == {}


def test_docker_rm_runner_that_raises_is_converted_not_propagated(
    secrets_root: Path,
) -> None:
    """A DockerRunner that throws on `docker rm` → failure record, no raise,
    container kept in state for a later retry."""
    docker = FakeDocker()
    runtime = _runtime(secrets_root, docker)
    state = CategoryBExistingState()
    _write_creds(secrets_root, 'brother', 'homedb')
    apply_category_b_actions(
        [PerUserPerProjectContainerEntry('dbmcp', 'brother', 'homedb')],
        state, runtime,
    )

    docker.rm_raises = OSError('rm runner blew up')
    actions = apply_category_b_actions([], state, runtime)  # must not raise

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.REMOVE_DBMCP_CONTAINER
    assert actions[0].success is False
    assert 'runner raised' in (actions[0].error or '')
    # Container kept — the remove never confirmed.
    assert 'oh-mcp-dbmcp-brother_homedb' in state.existing_containers


def test_non_category_b_entries_are_ignored(secrets_root: Path) -> None:
    """Entries whose mcp_name isn't a category-B MCP are silently skipped."""
    docker = FakeDocker()
    runtime = _runtime(secrets_root, docker)
    state = CategoryBExistingState()

    # `obsidian` is category A — must not be touched by the category-B pass.
    desired = [PerUserPerProjectContainerEntry('obsidian', 'joseph-lewis', 'alerc8')]
    actions = apply_category_b_actions(desired, state, runtime)

    assert actions == []
    assert docker.calls == []


# ─── Cold-boot inspection ────────────────────────────────────────────────────


def test_inspect_existing_state_recovers_identity_from_secrets_tree(
    secrets_root: Path,
) -> None:
    """`inspect_existing_state` recovers `oh-mcp-dbmcp-*` container NAMES from
    `docker ps`, and recovers their (user, project) IDENTITY by cross-
    referencing the secrets tree — so opt-out after a restart can still locate
    the credential file. A container with no matching secrets file gets a
    None-identity record."""
    _write_creds(secrets_root, 'joseph-lewis', 'alerc8')
    _write_creds(secrets_root, 'brother', 'homedb')
    docker = FakeDocker(ps_stdout=(
        'oh-mcp-dbmcp-joseph-lewis_alerc8\n'
        'oh-mcp-dbmcp-brother_homedb\n'
        'oh-mcp-dbmcp-ghost-orphan\n'  # no secrets file -> identity None
        'oh-mcp-sentinel\n'            # category A — must be ignored
        'oh-app-server\n'              # unrelated — must be ignored
    ))
    state = inspect_existing_state(secrets_root, docker_runner=docker)

    assert set(state.existing_containers) == {
        'oh-mcp-dbmcp-joseph-lewis_alerc8',
        'oh-mcp-dbmcp-brother_homedb',
        'oh-mcp-dbmcp-ghost-orphan',
    }
    jl = state.existing_containers['oh-mcp-dbmcp-joseph-lewis_alerc8']
    assert isinstance(jl, DbmcpContainerInfo)
    assert jl.user_safe_id == 'joseph-lewis' and jl.project_safe_id == 'alerc8'
    ghost = state.existing_containers['oh-mcp-dbmcp-ghost-orphan']
    assert ghost.user_safe_id is None and ghost.project_safe_id is None


def test_cold_boot_opt_out_deletes_recovered_secrets_file(
    secrets_root: Path,
) -> None:
    """End-to-end: after a reconciler restart, a cold-boot scan recovers a
    container's identity, and opting it out deletes its credential `.env`
    (no lingering DB secrets — PRD §4.4)."""
    env_file = _write_creds(secrets_root, 'joseph-lewis', 'alerc8')
    docker = FakeDocker(ps_stdout='oh-mcp-dbmcp-joseph-lewis_alerc8\n')
    runtime = _runtime(secrets_root, docker)

    state = inspect_existing_state(secrets_root, docker_runner=docker)
    assert env_file.is_file()

    # Nobody desires it any more → opt-out.
    actions = apply_category_b_actions([], state, runtime)

    assert len(actions) == 1
    assert actions[0].kind == ActionKind.REMOVE_DBMCP_CONTAINER
    assert actions[0].success is True
    assert docker.rms() == [['docker', 'rm', '-f', 'oh-mcp-dbmcp-joseph-lewis_alerc8']]
    # Credential file is gone — no lingering DB secrets after opt-out.
    assert not env_file.is_file()
    assert state.existing_containers == {}


def test_inspect_existing_state_tolerates_docker_failure(secrets_root: Path) -> None:
    """A failed `docker ps` yields an empty state, never an exception."""
    docker = FakeDocker(ps_returncode=1)
    state = inspect_existing_state(secrets_root, docker_runner=docker)
    assert state.existing_containers == {}


def test_inspect_existing_state_tolerates_docker_runner_raising(
    secrets_root: Path,
) -> None:
    """A DockerRunner that THROWS on `docker ps` → empty state, never an
    exception. The cold-boot scan honours the same no-raise contract as the
    create/remove paths (the reconciler's 60s timer must never see one)."""
    class _Boom:
        def __call__(self, argv: list[str], *, cwd: Any = None,
                     timeout: Any = None) -> Any:
            raise FileNotFoundError('docker not on PATH')

    state = inspect_existing_state(secrets_root, docker_runner=_Boom())
    assert state.existing_containers == {}
