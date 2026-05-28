"""DEPRECATED 2026-05-27 — all MCPs promoted to category C (one container per
opt-in user) per the MCP_PRIVACY_AND_ISOLATION PRD. DBMCP was this module's only
consumer and is now cat-C, so this module has NO active consumers. Kept in tree
for git-blame archaeology + in case a future MCP genuinely needs the
container-per-user-per-project shape (unlikely). New MCPs MUST be cat-C.

Category-B per-user-per-project container actions (T-AP2-RC3b, PRD §4.4 + §8).

RC1 (`per_user_desired_state.py`) builds the READ-ONLY desired-state list.
RC3a (`per_user_category_a_actions.py`) wired the category-A (knowledge-state)
actions. This module is the category-B layer: it consumes the
`PerUserPerProjectContainerEntry` items, diffs them against the containers that
already exist, and applies create/remove actions in deterministic order.

Scope is strictly category B — DBMCP, the only catalog entry whose secret IS
the connection string. PRD §4.4:

  Container model
    ONE container PER USER PER PROJECT — `oh-mcp-dbmcp-${user_safe_id}-
    ${project_safe_id}`. Brother sharing joseph's SQL Server SA password would
    be a security incident, so containers are never shared.

  create
    `docker run -d` the per-user-per-project container with `--env-file`
    pointing at the per-user secrets path written by the API layer
    (T-AP2-API3) into FileSecretsStore:
        ${secrets_root}/${user_safe_id}/dbmcp/${project_safe_id}.env
    The reconciler NEVER writes credentials itself — it only mounts a file the
    API already created. If that file is absent, the container is NOT launched
    (a DBMCP container with no creds is useless and would crash-loop); the
    action lands as `SKIP_MISSING_SECRETS_FILE` instead.

  remove
    On opt-out: `docker rm -f` the container, delete the secrets `.env` file
    (PRD §4.4 — "NO 7-day archive — credentials shouldn't linger"), release
    the port. There is no archive phase for category B. The `.env` is deleted
    and the port released ONLY after `docker rm -f` actually succeeds — a
    container that failed to stop still holds its port and its creds, so its
    state is kept for the next pass to retry.

Port allocation uses the `PortAllocator` seam. RC3b ships a minimal in-process
`RangePortAllocator`; the production flock-backed `/data/openhands/
mcp-ports.json` registry is T-AP2-RC5 and will drop in via the same protocol.

The function NEVER raises out. Every failure — including an injected
`DockerRunner` that itself throws — becomes an `ActionRecord` with
`success=False`. This mirrors Part 1's reconciler contract (PRD §10 T-AP-G3):
the 60s timer must never see an unhandled exception. Failed actions are also
logged at WARNING level so operators see them without parsing the return value.

Hardening: BOTH `user_safe_id` and `project_name` are re-validated here
(defence-in-depth) per the T-AP-E5 lesson. The id reaching this layer is
already expected to be safe (Part 1 derives `user_safe_id` from
`github:<numeric-id>`; the API derives `project_safe_id` from the friendly
name). So this layer VALIDATES and REJECTS — it does NOT normalise. Normalising
(`foo_bar` -> `foo-bar`) here would silently alias two distinct raw identities
onto the same container / secrets path, which for category B means one user's
DB container could be reused for another's intent. Anything not already
matching `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` yields a single skip action and no
docker call / no filesystem touch.

Container naming is INJECTIVE. PRD §4.4's literal template
`oh-mcp-dbmcp-${user_safe_id}-${project_safe_id}` joins every component with
`-`, but both ids legitimately contain `-` (Part 1 derives `user_safe_id`
from `github:<numeric-id>` -> `github-<numeric-id>`), so a hyphen join is NOT
injective: `(user='a-b', project='c')` and `(user='a', project='b-c')` both
collapse onto `oh-mcp-dbmcp-a-b-c`. For category B that aliasing is a
cross-user isolation failure (one user's DB container silently reused for
another's intent). RC3b therefore separates the user and project components
with `_` — a character the safe-id regex can never produce — so distinct
(user, project) pairs always get distinct container names (see
`_container_name`; this is a deliberate, documented deviation from the PRD's
literal hyphen template, justified by the PRD template being non-injective).
Identity is ALSO tracked structurally (`DbmcpContainerInfo`): every create
records the full (user, project) pair, and `inspect_existing_state` recovers
it on cold boot by cross-referencing the secrets tree — so opt-out can always
locate and delete the credential file even though a `docker ps` line is just
an opaque container name.
"""
from __future__ import annotations

import logging
import re
from dataclasses import dataclass, field
from enum import Enum
from pathlib import Path
from typing import Protocol

from .per_user_desired_state import PerUserPerProjectContainerEntry
from .reconciler import DockerRunner, real_docker_runner

logger = logging.getLogger(__name__)


# ─── Constants ───────────────────────────────────────────────────────────────


CATEGORY_B_MCPS: frozenset[str] = frozenset({'dbmcp'})
"""The closed set of category-B MCPs RC3b knows how to provision."""

DEFAULT_DBMCP_IMAGE = 'pockethands-mcp-dbmcp:from-catalog'
"""Tag produced by `reconciler._build_image` for the built-locally dbmcp entry."""

DEFAULT_CONTAINER_PORT = 5050
"""DBMCP container's internal listen port (catalog `dbmcp.yml` -> `port`)."""

# Validator (not a normaliser): first char alphanumeric (rejects leading `-`),
# rest `[A-Za-z0-9-]`, total length 1..32. Rejects '', '.', '..', '/', '\\',
# '_', whitespace, and anything else. Mirrors `windows_bridge._is_safe_user_id`.
SAFE_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9-]{0,31}$')


def _validated_safe_id(raw: object) -> str | None:
    """Return `raw` unchanged iff it is already a safe id, else None.

    REJECTS rather than normalises (see module docstring): a value that needs
    fixing must not be silently aliased onto a different container / secrets
    path. T-AP-E5 path-traversal + argv-injection guard. Applied to both
    `user_safe_id` and `project_safe_id`.
    """
    if not isinstance(raw, str):
        return None
    return raw if SAFE_ID_RE.match(raw) else None


# ─── Port allocation seam ────────────────────────────────────────────────────


class PortAllocator(Protocol):
    """Thin protocol so tests inject a recorder and T-AP2-RC5 can later drop in
    the flock-backed `/data/openhands/mcp-ports.json` registry unchanged.

    `owner` is an opaque label (RC3b passes the container name): the production
    registry records it so a crash-recovery scan can map a published port back
    to its container. The minimal `RangePortAllocator` stores it too.

    `reserve` marks a port in-use WITHOUT picking one — used by cold-boot
    recovery (RC3c) to register the ports of containers already running before
    the reconciler started, so a fresh allocation never collides with a live
    container. The flock-backed T-AP2-RC5 registry honours the same method.
    """

    def allocate(self, owner: str) -> int: ...
    def release(self, port: int) -> None: ...
    def reserve(self, port: int, owner: str) -> None: ...


@dataclass
class RangePortAllocator:
    """Minimal in-process allocator over an inclusive `[lo, hi]` port range.

    RC3b only needs *a* free port per container. The production flock-backed
    registry (crash-safe, recovers from running containers on boot) is
    T-AP2-RC5; it will replace this via the same `PortAllocator` protocol.
    `in_use` maps an allocated port to its `owner` so RC5 has a head start on
    the registry shape.
    """

    lo: int = 5000
    hi: int = 5999
    in_use: dict[int, str] = field(default_factory=dict)

    def allocate(self, owner: str) -> int:
        for port in range(self.lo, self.hi + 1):
            if port not in self.in_use:
                self.in_use[port] = owner
                return port
        raise RuntimeError(
            f'dbmcp port range [{self.lo}, {self.hi}] exhausted '
            f'({len(self.in_use)} in use)'
        )

    def release(self, port: int) -> None:
        self.in_use.pop(port, None)

    def reserve(self, port: int, owner: str) -> None:
        """Mark `port` in-use without allocating it (cold-boot recovery).

        Idempotent — a port already recorded keeps its original owner, so
        re-running a reconcile pass never disturbs the registry.
        """
        self.in_use.setdefault(port, owner)


# ─── Action vocabulary ───────────────────────────────────────────────────────


class ActionKind(str, Enum):
    CREATE_DBMCP_CONTAINER = 'create_dbmcp_container'
    REMOVE_DBMCP_CONTAINER = 'remove_dbmcp_container'
    SKIP_INVALID_USER_SAFE_ID = 'skip_invalid_user_safe_id'
    SKIP_INVALID_PROJECT_ID = 'skip_invalid_project_id'
    SKIP_MISSING_SECRETS_FILE = 'skip_missing_secrets_file'


@dataclass(frozen=True)
class ActionRecord:
    """One audited operation. Tests assert ordered lists of these."""

    kind: ActionKind
    mcp_name: str
    user_safe_id: str
    project_safe_id: str | None = None
    container_name: str | None = None
    env_file: str | None = None
    port: int | None = None
    success: bool = True
    error: str | None = None


# ─── Existing-state snapshot ─────────────────────────────────────────────────


@dataclass
class DbmcpContainerInfo:
    """Full identity of one running per-user-per-project DBMCP container.

    Recorded by `_create_dbmcp_container` so the remove path can locate the
    secrets `.env` exactly. On cold boot, `inspect_existing_state` reconstructs
    it by cross-referencing the secrets tree (a `docker ps` line is just an
    opaque container name).
    """

    mcp_name: str
    # user/project are None only when a cold-boot scan could not recover them
    # (no matching secrets file, or an ambiguous name collision).
    user_safe_id: str | None
    project_safe_id: str | None
    port: int | None = None


@dataclass
class CategoryBExistingState:
    """What the reconciler sees on the server BEFORE acting.

    `existing_containers` maps a per-user-per-project container name to its
    `DbmcpContainerInfo`. `apply_category_b_actions` mutates this in place so
    tests can run the function twice on the same state to assert idempotency.
    """

    existing_containers: dict[str, DbmcpContainerInfo] = field(default_factory=dict)


def _recover_identities_from_secrets(
    secrets_root: Path, mcp_name: str
) -> dict[str, DbmcpContainerInfo]:
    """Map `oh-mcp-${mcp}-${user}-${project}` -> identity from the secrets tree.

    Walks `${secrets_root}/<user>/<mcp>/<project>.env` and computes the
    container name each (user, project) pair WOULD produce. A name that two
    distinct pairs both produce is dropped (ambiguous — cannot be resolved
    safely). Used by `inspect_existing_state` to give cold-boot scans the
    identity needed to delete credentials on opt-out.
    """
    by_container: dict[str, DbmcpContainerInfo] = {}
    ambiguous: set[str] = set()
    if not secrets_root.exists():
        return by_container
    for user_dir in sorted(secrets_root.iterdir()):
        if not user_dir.is_dir():
            continue
        mcp_dir = user_dir / mcp_name
        if not mcp_dir.is_dir():
            continue
        for env in sorted(mcp_dir.glob('*.env')):
            project = env.name[: -len('.env')]
            cname = _container_name(mcp_name, user_dir.name, project)
            info = DbmcpContainerInfo(
                mcp_name=mcp_name,
                user_safe_id=user_dir.name,
                project_safe_id=project,
                port=None,
            )
            if cname in ambiguous:
                continue
            prior = by_container.get(cname)
            if prior is not None and prior != info:
                del by_container[cname]
                ambiguous.add(cname)
            else:
                by_container[cname] = info
    return by_container


def inspect_existing_state(
    secrets_root: Path,
    *,
    docker_runner: DockerRunner = real_docker_runner,
    mcp_name: str = 'dbmcp',
) -> CategoryBExistingState:
    """Cold-boot scan — list `oh-mcp-${mcp_name}-*` containers + recover identity.

    Container names come from `docker ps`. Identity (user/project) is recovered
    by cross-referencing the secrets tree under `secrets_root` — so opt-out
    after a reconciler restart can still locate and delete the credential file
    (the container name alone is not back-parseable: hyphenated `user_safe_id`).
    Ports are left `None`: rebuilding the port registry is T-AP2-RC5's job.
    Never raises — a docker / filesystem failure yields a best-effort state and
    a warning.
    """
    state = CategoryBExistingState()
    prefix = f'oh-mcp-{mcp_name}-'
    try:
        ps = docker_runner(
            ['docker', 'ps', '--all', '--format', '{{.Names}}'],
            timeout=15,
        )
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        logger.warning(
            'category_b inspect_existing_state: docker ps runner raised — %s',
            exc,
        )
        return state
    if ps.returncode != 0:
        logger.warning(
            'category_b inspect_existing_state: docker ps failed rc=%s err=%s',
            ps.returncode, (ps.stderr or ps.stdout or '')[-200:],
        )
        return state

    try:
        identities = _recover_identities_from_secrets(secrets_root, mcp_name)
    except OSError as exc:
        logger.warning(
            'category_b inspect_existing_state: secrets-tree scan failed — %s',
            exc,
        )
        identities = {}

    for line in (ps.stdout or '').splitlines():
        name = line.strip()
        if not name.startswith(prefix) or name in state.existing_containers:
            continue
        state.existing_containers[name] = identities.get(
            name,
            DbmcpContainerInfo(
                mcp_name=mcp_name,
                user_safe_id=None,
                project_safe_id=None,
                port=None,
            ),
        )
    return state


# ─── Runtime container (DI seam for tests) ───────────────────────────────────


@dataclass
class CategoryBRuntime:
    """Everything `apply_category_b_actions` needs from the outside world.

    `secrets_root` is the FileSecretsStore root the API layer (T-AP2-API3)
    writes per-user `.env` files under. The reconciler only READS from it
    (mounts via `--env-file`) and DELETES `.env` files on opt-out.
    """

    secrets_root: Path
    docker_runner: DockerRunner = real_docker_runner
    port_allocator: PortAllocator = field(default_factory=RangePortAllocator)
    image: str = DEFAULT_DBMCP_IMAGE
    container_port: int = DEFAULT_CONTAINER_PORT


# ─── Path / name helpers ─────────────────────────────────────────────────────


def _container_name(mcp_name: str, user_safe_id: str, project_safe_id: str) -> str:
    """`oh-mcp-${mcp_name}-${user_safe_id}_${project_safe_id}` — INJECTIVE.

    DELIBERATE DEVIATION from PRD §4.4's literal template
    `oh-mcp-dbmcp-${user_safe_id}-${project_safe_id}`: that template joins
    every component with `-`, but `user_safe_id` and `project_safe_id` both
    legitimately contain `-`, so a hyphen join is NOT injective —
    `(user='a-b', project='c')` and `(user='a', project='b-c')` both collapse
    to `oh-mcp-dbmcp-a-b-c`. For category B that aliasing is a cross-user
    isolation failure. The user/project boundary therefore uses `_`, a
    character the safe-id regex `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` can never
    produce — making the name injective. Docker permits `_` in container
    names. `mcp_name` is a closed-set value (`dbmcp`) with no `-`, so the
    `oh-mcp-${mcp_name}-` prefix stays unambiguous.
    """
    return f'oh-mcp-{mcp_name}-{user_safe_id}_{project_safe_id}'


def _secrets_path(
    secrets_root: Path, user_safe_id: str, mcp_name: str, project_safe_id: str
) -> Path:
    """`${secrets_root}/${user_safe_id}/${mcp_name}/${project_safe_id}.env`."""
    return secrets_root / user_safe_id / mcp_name / f'{project_safe_id}.env'


# ─── Internal create/remove helpers ──────────────────────────────────────────


def _create_dbmcp_container(
    mcp_name: str,
    user_safe_id: str,
    project_safe_id: str,
    runtime: CategoryBRuntime,
    state: CategoryBExistingState,
) -> ActionRecord:
    container = _container_name(mcp_name, user_safe_id, project_safe_id)
    env_file = _secrets_path(runtime.secrets_root, user_safe_id, mcp_name, project_safe_id)

    # The reconciler must NEVER launch a DBMCP container without its creds —
    # docker would fail the `--env-file` mount, and a credential-less DBMCP
    # crash-loops. The API layer (T-AP2-API3) writes this file before enqueue.
    if not env_file.is_file():
        return ActionRecord(
            kind=ActionKind.SKIP_MISSING_SECRETS_FILE,
            mcp_name=mcp_name,
            user_safe_id=user_safe_id,
            project_safe_id=project_safe_id,
            container_name=container,
            env_file=str(env_file),
            success=False,
            error=f'secrets file {env_file} not found — container not launched',
        )

    try:
        port = runtime.port_allocator.allocate(container)
    except Exception as exc:  # noqa: BLE001 — allocator may raise on exhaustion
        return ActionRecord(
            kind=ActionKind.CREATE_DBMCP_CONTAINER,
            mcp_name=mcp_name,
            user_safe_id=user_safe_id,
            project_safe_id=project_safe_id,
            container_name=container,
            env_file=str(env_file),
            success=False,
            error=f'port allocation failed: {type(exc).__name__}: {exc}'[-200:],
        )

    # Publish on loopback ONLY (PRD §4.4 — "registers localhost:${port}"). A
    # DBMCP container holds live SQL Server SA credentials; binding its port to
    # 0.0.0.0 would expose the DB bridge to anything that can reach the host.
    argv = [
        'docker', 'run', '-d',
        '--name', container,
        '--env-file', str(env_file),
        '--restart', 'unless-stopped',
        '-p', f'127.0.0.1:{port}:{runtime.container_port}',
        runtime.image,
    ]
    try:
        result = runtime.docker_runner(argv, timeout=120)
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        runtime.port_allocator.release(port)
        return ActionRecord(
            kind=ActionKind.CREATE_DBMCP_CONTAINER,
            mcp_name=mcp_name,
            user_safe_id=user_safe_id,
            project_safe_id=project_safe_id,
            container_name=container,
            env_file=str(env_file),
            success=False,
            error=f'docker run runner raised: {type(exc).__name__}: {exc}'[-200:],
        )

    if result.returncode == 0:
        state.existing_containers[container] = DbmcpContainerInfo(
            mcp_name=mcp_name,
            user_safe_id=user_safe_id,
            project_safe_id=project_safe_id,
            port=port,
        )
        return ActionRecord(
            kind=ActionKind.CREATE_DBMCP_CONTAINER,
            mcp_name=mcp_name,
            user_safe_id=user_safe_id,
            project_safe_id=project_safe_id,
            container_name=container,
            env_file=str(env_file),
            port=port,
        )

    # Launch failed — give the port back so a retry can reuse it.
    runtime.port_allocator.release(port)
    return ActionRecord(
        kind=ActionKind.CREATE_DBMCP_CONTAINER,
        mcp_name=mcp_name,
        user_safe_id=user_safe_id,
        project_safe_id=project_safe_id,
        container_name=container,
        env_file=str(env_file),
        port=port,
        success=False,
        error=f'docker run failed rc={result.returncode}: '
              f'{(result.stderr or result.stdout or "")[-200:]}',
    )


def _remove_dbmcp_container(
    container: str,
    info: DbmcpContainerInfo,
    runtime: CategoryBRuntime,
    state: CategoryBExistingState,
) -> ActionRecord:
    """`docker rm -f` then — only on success — delete the secrets `.env` and
    release the port.

    PRD §4.4 — opt-out cleanup is immediate and total: credentials must not
    linger, so there is no archive. If `docker rm -f` does NOT succeed the
    container may still be running on its port with its creds mounted, so the
    port is kept allocated, the `.env` is left alone, and the container stays
    in `state` for the next pass to retry — never a phantom-free port.
    """
    try:
        rm = runtime.docker_runner(['docker', 'rm', '-f', container], timeout=60)
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        return ActionRecord(
            kind=ActionKind.REMOVE_DBMCP_CONTAINER,
            mcp_name=info.mcp_name,
            user_safe_id=info.user_safe_id or container,
            project_safe_id=info.project_safe_id,
            container_name=container,
            port=info.port,
            success=False,
            error=f'docker rm runner raised: {type(exc).__name__}: {exc}'[-200:],
        )

    if rm.returncode != 0:
        # Container may still be live — keep its port + state for a retry.
        return ActionRecord(
            kind=ActionKind.REMOVE_DBMCP_CONTAINER,
            mcp_name=info.mcp_name,
            user_safe_id=info.user_safe_id or container,
            project_safe_id=info.project_safe_id,
            container_name=container,
            port=info.port,
            success=False,
            error=f'docker rm -f failed rc={rm.returncode}: '
                  f'{(rm.stderr or rm.stdout or "")[-160:]} — port + state kept',
        )

    # Container is gone — now safe to delete the credential file + free the port.
    errors: list[str] = []
    env_file: Path | None = None
    if info.user_safe_id is not None and info.project_safe_id is not None:
        env_file = _secrets_path(
            runtime.secrets_root,
            info.user_safe_id,
            info.mcp_name,
            info.project_safe_id,
        )
        try:
            if env_file.is_file():
                env_file.unlink()
        except OSError as exc:
            errors.append(f'secrets unlink failed: {exc}'[-120:])
    else:
        errors.append(
            'container identity unknown (cold-boot scan, no matching secrets '
            'file) — no .env to delete'
        )

    if info.port is not None:
        runtime.port_allocator.release(info.port)
    state.existing_containers.pop(container, None)

    return ActionRecord(
        kind=ActionKind.REMOVE_DBMCP_CONTAINER,
        mcp_name=info.mcp_name,
        user_safe_id=info.user_safe_id or container,
        project_safe_id=info.project_safe_id,
        container_name=container,
        env_file=str(env_file) if env_file is not None else None,
        port=info.port,
        success=not errors,
        error='; '.join(errors) if errors else None,
    )


# ─── Public entrypoint ───────────────────────────────────────────────────────


def apply_category_b_actions(
    desired_entries: list[PerUserPerProjectContainerEntry],
    state: CategoryBExistingState,
    runtime: CategoryBRuntime,
) -> list[ActionRecord]:
    """Drive create → remove for category-B per-user-per-project containers.

    Order within a single pass (asserted by the integration test):
      1. CREATE — desired containers that do not yet exist, sorted by
                  (user_safe_id, project_safe_id) for determinism.
      2. REMOVE — existing `oh-mcp-dbmcp-*` containers no longer desired,
                  sorted by container name.

    `state` is mutated in place — tests can run the function twice on the same
    state to assert idempotency. NEVER raises: any unexpected exception from a
    helper is captured as a `success=False` ActionRecord (the reconciler's 60s
    timer must never see an unhandled exception). Failed actions are logged.
    """
    actions: list[ActionRecord] = []

    # Resolve + validate every desired (mcp, user, project) triple. Build the
    # set of container names we WANT, keyed for the remove diff.
    desired_containers: set[str] = set()
    create_plan: list[tuple[str, str, str]] = []  # (mcp, user_safe, project_safe)
    seen_triples: set[tuple[str, str, str]] = set()

    raw_triples = sorted(
        {
            (e.mcp_name, e.user_safe_id, e.project_name)
            for e in desired_entries
            if e.mcp_name in CATEGORY_B_MCPS
        }
    )

    for mcp_name, user_raw, project_raw in raw_triples:
        user_safe = _validated_safe_id(user_raw)
        if user_safe is None:
            actions.append(ActionRecord(
                kind=ActionKind.SKIP_INVALID_USER_SAFE_ID,
                mcp_name=mcp_name,
                user_safe_id=str(user_raw),
                project_safe_id=str(project_raw),
                success=False,
                error=f'rejected user_safe_id {user_raw!r}',
            ))
            continue
        project_safe = _validated_safe_id(project_raw)
        if project_safe is None:
            actions.append(ActionRecord(
                kind=ActionKind.SKIP_INVALID_PROJECT_ID,
                mcp_name=mcp_name,
                user_safe_id=user_safe,
                project_safe_id=str(project_raw),
                success=False,
                error=f'rejected project_safe_id {project_raw!r}',
            ))
            continue

        triple = (mcp_name, user_safe, project_safe)
        if triple in seen_triples:
            continue  # literal duplicate desired entry — keep one
        seen_triples.add(triple)
        desired_containers.add(_container_name(mcp_name, user_safe, project_safe))
        create_plan.append(triple)

    # ── CREATE phase ────────────────────────────────────────────────────────
    for mcp_name, user_safe, project_safe in sorted(
        create_plan, key=lambda t: (t[1], t[2], t[0])
    ):
        container = _container_name(mcp_name, user_safe, project_safe)
        if container in state.existing_containers:
            continue  # idempotent — already running
        try:
            actions.append(
                _create_dbmcp_container(mcp_name, user_safe, project_safe, runtime, state)
            )
        except Exception as exc:  # noqa: BLE001 — apply must never raise
            actions.append(ActionRecord(
                kind=ActionKind.CREATE_DBMCP_CONTAINER,
                mcp_name=mcp_name,
                user_safe_id=user_safe,
                project_safe_id=project_safe,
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
            actions.append(_remove_dbmcp_container(container, info, runtime, state))
        except Exception as exc:  # noqa: BLE001 — apply must never raise
            actions.append(ActionRecord(
                kind=ActionKind.REMOVE_DBMCP_CONTAINER,
                mcp_name=info.mcp_name,
                user_safe_id=info.user_safe_id or container,
                project_safe_id=info.project_safe_id,
                container_name=container,
                success=False,
                error=f'unexpected exception in remove: '
                      f'{type(exc).__name__}: {exc}'[-200:],
            ))

    # ── Structured logging — every failure surfaced, plus a summary line ────
    failed = [a for a in actions if not a.success]
    for a in failed:
        logger.warning(
            'category_b_action_failed kind=%s container=%s user=%s project=%s '
            'error=%s',
            a.kind.value, a.container_name, a.user_safe_id, a.project_safe_id,
            a.error,
        )
    by_kind: dict[str, int] = {}
    for a in actions:
        by_kind[a.kind.value] = by_kind.get(a.kind.value, 0) + 1
    logger.info(
        'category_b_actions_summary total=%d succeeded=%d failed=%d %s',
        len(actions),
        len(actions) - len(failed),
        len(failed),
        ' '.join(f'{k}={v}' for k, v in sorted(by_kind.items())) or 'no_actions',
    )
    return actions
