"""Category-D shared-container actions (T-AP2-RC3d, PRD §4.7 + §8).

RC1 (`per_user_desired_state.py`) builds the READ-ONLY desired-state list.
RC3a/b/c wired the category-A (knowledge-state), category-B (DBMCP) and
category-C (Playwright + Marionette) action layers. This module is the
category-D layer — the simplest of the four.

Category D is "stateless tools" (PRD §2 / §4.7):

  Category D — Stateless tools  (shadcn, magic, …)
    Pure function calls, no state. ONE global container, shared by every
    user. No isolation needed. This is exactly what Part 1's catalog model
    already handles correctly.

So RC3d is a PASS-THROUGH layer. Its only job is "ensure the ONE shared
container `oh-mcp-${mcp_name}` exists" — and, on the remove side, "ensure it
is gone once no user wants it". It does:

  * NO per-user container  — the container name carries no `user_safe_id`;
  * NO per-user volume dir — a stateless tool stores nothing, so there is
    no bind mount at all;
  * NO per-user port pool  — there is exactly ONE container, so its host
    port is a fixed value from the catalog, not a pool allocation;
  * NO Sentinel prefix / NO Android AVD / NO secrets file.

That deliberate ABSENCE is the tracker exit criterion ("integration test
asserts no per-user resources created for a category-D entry"): there is no
`user_safe_id` parameter anywhere in this module, so per-user resources are
unrepresentable here by construction.

Which MCPs are category D? PRD §4.7 says the set is open-ended — "shadcn,
magic, etc. — currently not in catalog, but the model is open". RC3d does not
hard-code a closed set: the runtime's `mcp_configs` dict IS the set of
category-D MCPs the caller has wired. A `SharedContainerEntry` whose
`mcp_name` is not in `mcp_configs` is simply ignored — category A ALSO emits
`SharedContainerEntry` for its shared container, and RC3d must leave those for
the category-A layer (RC3a). Production wires `mcp_configs` from the catalog
YAMLs whose `isolation.category` is `D`.

`apply_category_d_actions` consumes the FULL mixed desired-state list (the
exact `DesiredStateReport.entries` RC1 produces). It picks out only the
`SharedContainerEntry` items for configured category-D MCPs; every per-user
entry type (`PerUserResourceEntry`, `PerUserContainerEntry`,
`PerUserPerProjectContainerEntry`) flows straight past untouched. Feeding the
whole list in is what lets the integration test prove the pass-through
property — RC3d sees per-user entries for several users and still creates
exactly one shared container with no per-user resources.

The function NEVER raises out. Every failure — including an injected
`DockerRunner` that itself throws — becomes an `ActionRecord` with
`success=False`. This mirrors Part 1's reconciler contract (PRD §10 T-AP-G3):
the 60s timer must never see an unhandled exception. Failed actions are also
logged at WARNING level.
"""
from __future__ import annotations

import logging
from dataclasses import dataclass, field
from enum import Enum

from .per_user_desired_state import DesiredStateEntry, SharedContainerEntry
from .reconciler import DockerRunner, real_docker_runner

logger = logging.getLogger(__name__)


# ─── Per-MCP configuration ───────────────────────────────────────────────────


@dataclass(frozen=True)
class CategoryDMcpConfig:
    """Everything RC3d needs to launch one MCP's single shared container.

    `host_port` is a FIXED value (not a pool allocation) — category D runs
    exactly one container per MCP, shared by all users, reachable at one
    stable URL (PRD §4.7 "all users share the URL"). It is published on
    loopback only. `command` / `extra_run_args` mirror the category-C config
    knobs. There is deliberately NO `data_root` field: a stateless tool
    stores nothing per user, so RC3d never binds a volume.
    """

    mcp_name: str
    image: str
    container_port: int           # MCP server's internal listen port
    host_port: int                # fixed loopback host port (one shared container)
    command: tuple[str, ...] = ()
    extra_run_args: tuple[str, ...] = ()


def default_category_d_configs() -> dict[str, CategoryDMcpConfig]:
    """Production defaults for category-D MCPs.

    Returns an EMPTY dict: as of Part 2 no catalog YAML carries
    `isolation.category: D` (Part 1's five entries were reclassified to
    A/B/C and Marionette joined as C — PRD §2 line 63). PRD §4.7 keeps the
    door open for future stateless entries (shadcn, magic, …); when one is
    added to the catalog, production wires its `CategoryDMcpConfig` here (or
    builds the dict straight from the catalog YAMLs). Tests inject their own
    configs directly.
    """
    return {}


# ─── Action vocabulary ───────────────────────────────────────────────────────


class ActionKind(str, Enum):
    CREATE_SHARED_CONTAINER = 'create_shared_container'
    REMOVE_SHARED_CONTAINER = 'remove_shared_container'


@dataclass(frozen=True)
class ActionRecord:
    """One audited operation. Tests assert ordered lists of these.

    Note the fields: `mcp_name`, `container_name`, `host_port` — and NO
    `user_safe_id`, NO `volume_path`. Category D has no per-user resources,
    so the record has nothing per-user to carry.
    """

    kind: ActionKind
    mcp_name: str
    container_name: str
    host_port: int | None = None
    success: bool = True
    error: str | None = None


# ─── Existing-state snapshot ─────────────────────────────────────────────────


@dataclass
class CategoryDSharedContainerInfo:
    """Identity of one running category-D shared container.

    The container name is exactly `oh-mcp-${mcp_name}` (no per-user suffix),
    so a cold-boot `docker ps` scan recovers `mcp_name` by exact match
    against the configured category-D MCP names.
    """

    mcp_name: str


@dataclass
class CategoryDExistingState:
    """What the reconciler sees on the server BEFORE acting.

    `existing_containers` maps `oh-mcp-${mcp_name}` to its
    `CategoryDSharedContainerInfo`. `apply_category_d_actions` mutates this in
    place so tests can run the function twice on the same state to assert
    idempotency.
    """

    existing_containers: dict[str, CategoryDSharedContainerInfo] = field(
        default_factory=dict
    )


# ─── Runtime container (DI seam for tests) ───────────────────────────────────


@dataclass
class CategoryDRuntime:
    """Everything `apply_category_d_actions` needs from the outside world.

    `mcp_configs` doubles as the closed set of category-D MCPs RC3d will act
    on — a `SharedContainerEntry` whose `mcp_name` is absent here is left for
    the category-A layer (RC3a). There is no port allocator and no
    windows-bridge seam: category D allocates nothing per user.
    """

    mcp_configs: dict[str, CategoryDMcpConfig]
    docker_runner: DockerRunner = real_docker_runner


# ─── Name helper ─────────────────────────────────────────────────────────────


def _container_name(mcp_name: str) -> str:
    """`oh-mcp-${mcp_name}` — the ONE shared container for a category-D MCP.

    No `user_safe_id` component: category D is a single global container.
    MCP names carry no `-`, so distinct MCPs always get distinct names.
    """
    return f'oh-mcp-{mcp_name}'


# ─── Existing-state inspection ───────────────────────────────────────────────


def inspect_existing_state(
    category_d_mcp_names: set[str] | frozenset[str],
    *,
    docker_runner: DockerRunner = real_docker_runner,
) -> CategoryDExistingState:
    """Cold-boot scan — list `oh-mcp-${mcp}` containers for configured D MCPs.

    `category_d_mcp_names` is the set of MCP names the runtime treats as
    category D (typically `runtime.mcp_configs.keys()`). A `docker ps` name
    is recorded only if it EXACTLY equals `oh-mcp-${mcp}` for one of those
    names — so a category-C per-user container `oh-mcp-playwright-joseph`
    never gets mistaken for a shared one. Never raises: a docker failure
    yields an empty best-effort state and a warning.
    """
    state = CategoryDExistingState()
    wanted = {_container_name(m): m for m in category_d_mcp_names}
    if not wanted:
        return state
    try:
        ps = docker_runner(
            ['docker', 'ps', '--all', '--format', '{{.Names}}'],
            timeout=15,
        )
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        logger.warning(
            'category_d inspect_existing_state: docker ps runner raised — %s',
            exc,
        )
        return state
    if ps.returncode != 0:
        logger.warning(
            'category_d inspect_existing_state: docker ps failed rc=%s err=%s',
            ps.returncode, (ps.stderr or ps.stdout or '')[-200:],
        )
        return state

    for line in (ps.stdout or '').splitlines():
        name = line.strip()
        mcp_name = wanted.get(name)
        if mcp_name is not None and name not in state.existing_containers:
            state.existing_containers[name] = CategoryDSharedContainerInfo(
                mcp_name=mcp_name,
            )
    return state


# ─── Internal create/remove helpers ──────────────────────────────────────────


def _build_run_argv(
    container: str,
    cfg: CategoryDMcpConfig,
) -> list[str]:
    """Assemble the `docker run` argv for one category-D shared container.

    The host port is published on LOOPBACK ONLY — the container is reached by
    the OpenHands runtime over localhost. `--security-opt
    no-new-privileges:true` blocks in-container privilege escalation. There
    is deliberately NO `-v` bind mount: a stateless tool persists nothing, so
    there is no per-user (or shared) volume to create — which is exactly the
    "no per-user resources" property RC3d guarantees.
    """
    argv = [
        'docker', 'run', '-d',
        '--name', container,
        '--restart', 'unless-stopped',
        '--security-opt', 'no-new-privileges:true',
        '-p', f'127.0.0.1:{cfg.host_port}:{cfg.container_port}',
    ]
    argv += list(cfg.extra_run_args)
    argv.append(cfg.image)
    argv += list(cfg.command)
    return argv


def _create_shared_container(
    mcp_name: str,
    cfg: CategoryDMcpConfig,
    runtime: CategoryDRuntime,
    state: CategoryDExistingState,
) -> ActionRecord:
    """`docker run -d` the ONE shared container for a category-D MCP.

    Nothing to roll back on failure — there is no port allocation, no
    `mkdir`, no AVD. A non-zero `docker run` (or a throwing runner) becomes a
    `success=False` record; the no-raise contract holds.
    """
    container = _container_name(mcp_name)
    try:
        result = runtime.docker_runner(_build_run_argv(container, cfg), timeout=120)
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        return ActionRecord(
            kind=ActionKind.CREATE_SHARED_CONTAINER,
            mcp_name=mcp_name,
            container_name=container,
            host_port=cfg.host_port,
            success=False,
            error=f'docker run runner raised: {type(exc).__name__}: '
                  f'{exc}'[-200:],
        )

    if result.returncode != 0:
        return ActionRecord(
            kind=ActionKind.CREATE_SHARED_CONTAINER,
            mcp_name=mcp_name,
            container_name=container,
            host_port=cfg.host_port,
            success=False,
            error=f'docker run failed rc={result.returncode}: '
                  f'{(result.stderr or result.stdout or "")[-200:]}',
        )

    state.existing_containers[container] = CategoryDSharedContainerInfo(
        mcp_name=mcp_name,
    )
    return ActionRecord(
        kind=ActionKind.CREATE_SHARED_CONTAINER,
        mcp_name=mcp_name,
        container_name=container,
        host_port=cfg.host_port,
    )


def _remove_shared_container(
    container: str,
    info: CategoryDSharedContainerInfo,
    runtime: CategoryDRuntime,
    state: CategoryDExistingState,
) -> ActionRecord:
    """`docker rm -f` the shared container once no user wants the MCP.

    There is no volume to `rmtree`, no AVD to delete, no pool port to
    release — category D owns no per-user resources — so removal is just the
    `docker rm`. If `docker rm -f` does NOT succeed the container may still
    be live, so its state entry is KEPT for the next pass to retry.
    """
    try:
        rm = runtime.docker_runner(['docker', 'rm', '-f', container], timeout=60)
    except Exception as exc:  # noqa: BLE001 — no-raise contract; runner may throw
        return ActionRecord(
            kind=ActionKind.REMOVE_SHARED_CONTAINER,
            mcp_name=info.mcp_name,
            container_name=container,
            success=False,
            error=f'docker rm runner raised: {type(exc).__name__}: '
                  f'{exc}'[-200:],
        )

    if rm.returncode != 0:
        # Container may still be live — keep its state entry for a retry.
        return ActionRecord(
            kind=ActionKind.REMOVE_SHARED_CONTAINER,
            mcp_name=info.mcp_name,
            container_name=container,
            success=False,
            error=f'docker rm -f failed rc={rm.returncode}: '
                  f'{(rm.stderr or rm.stdout or "")[-160:]} — state kept',
        )

    state.existing_containers.pop(container, None)
    return ActionRecord(
        kind=ActionKind.REMOVE_SHARED_CONTAINER,
        mcp_name=info.mcp_name,
        container_name=container,
    )


# ─── Public entrypoint ───────────────────────────────────────────────────────


def apply_category_d_actions(
    desired_entries: list[DesiredStateEntry],
    state: CategoryDExistingState,
    runtime: CategoryDRuntime,
) -> list[ActionRecord]:
    """Drive create → remove for category-D shared containers.

    `desired_entries` is the FULL mixed desired-state list (RC1's
    `DesiredStateReport.entries`). RC3d acts ONLY on `SharedContainerEntry`
    items whose `mcp_name` is a configured category-D MCP; every per-user
    entry type — and every `SharedContainerEntry` for a category-A MCP — is
    ignored (the pass-through property: category D has no per-user logic).

    Order within a single pass (asserted by the integration test):
      1. CREATE — configured category-D MCPs that are desired (≥1 user opted
                  in) but whose shared container is not yet running, sorted
                  by `mcp_name` for determinism.
      2. REMOVE — running shared containers no longer desired, sorted by
                  container name.

    `state` is mutated in place — tests can run the function twice on the
    same state to assert idempotency. NEVER raises: any unexpected exception
    from a helper is captured as a `success=False` ActionRecord (the
    reconciler's 60s timer must never see an unhandled exception). Failed
    actions are logged.
    """
    actions: list[ActionRecord] = []

    # Resolve the set of category-D MCPs that are DESIRED. A SharedContainerEntry
    # whose mcp_name is not in mcp_configs belongs to category A — ignore it.
    desired_mcps: set[str] = set()
    ignored_shared = 0
    ignored_per_user = 0
    for entry in desired_entries:
        if isinstance(entry, SharedContainerEntry):
            if entry.mcp_name in runtime.mcp_configs:
                desired_mcps.add(entry.mcp_name)
            else:
                ignored_shared += 1
        else:
            # PerUserResourceEntry / PerUserContainerEntry /
            # PerUserPerProjectContainerEntry — category D has no per-user
            # logic, so these flow straight past.
            ignored_per_user += 1

    desired_containers = {_container_name(m) for m in desired_mcps}

    # ── CREATE phase ────────────────────────────────────────────────────────
    for mcp_name in sorted(desired_mcps):
        container = _container_name(mcp_name)
        if container in state.existing_containers:
            continue  # idempotent — shared container already running
        cfg = runtime.mcp_configs[mcp_name]
        try:
            actions.append(
                _create_shared_container(mcp_name, cfg, runtime, state)
            )
        except Exception as exc:  # noqa: BLE001 — apply must never raise
            actions.append(ActionRecord(
                kind=ActionKind.CREATE_SHARED_CONTAINER,
                mcp_name=mcp_name,
                container_name=container,
                # `cfg` is in scope here — carry its port so the failure
                # logger reports the configured host_port, not None.
                host_port=cfg.host_port,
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
            actions.append(
                _remove_shared_container(container, info, runtime, state)
            )
        except Exception as exc:  # noqa: BLE001 — apply must never raise
            actions.append(ActionRecord(
                kind=ActionKind.REMOVE_SHARED_CONTAINER,
                mcp_name=info.mcp_name,
                container_name=container,
                success=False,
                error=f'unexpected exception in remove: '
                      f'{type(exc).__name__}: {exc}'[-200:],
            ))

    # ── Structured logging — every failure surfaced, plus a summary line ────
    failed = [a for a in actions if not a.success]
    for a in failed:
        logger.warning(
            'category_d_action_failed kind=%s container=%s mcp=%s '
            'host_port=%s error=%s',
            a.kind.value, a.container_name, a.mcp_name, a.host_port, a.error,
        )
    by_kind: dict[str, int] = {}
    for a in actions:
        by_kind[a.kind.value] = by_kind.get(a.kind.value, 0) + 1
    logger.info(
        'category_d_actions_summary total=%d succeeded=%d failed=%d '
        'ignored_non_d_shared=%d ignored_per_user=%d %s',
        len(actions),
        len(actions) - len(failed),
        len(failed),
        ignored_shared,
        ignored_per_user,
        ' '.join(f'{k}={v}' for k, v in sorted(by_kind.items())) or 'no_actions',
    )
    return actions
