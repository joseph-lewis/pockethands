"""Property-based idempotency test for the reconciler (T-AP2-RC4, PRD §8.2).

PRD §8.2 — "Idempotent operations":

    Every create/archive/delete operation MUST be idempotent. Re-running
    reconcile() with no opt-in changes is a no-op. This is critical because
    the reconciler runs on boot AND on settings-file-change AND on a 60s
    timer. Tested in T-AP2-RC4 with property-based testing (run reconciler
    100 times in random order, assert state is identical at each fixed-point).

There is no single `reconcile()` symbol in the codebase: the PRD §8.1
pseudocode is realised as four independent per-category action layers —
`apply_category_a_actions` (RC3a, per-user knowledge resources),
`apply_category_b_actions` (RC3b, DBMCP per-user-per-project containers),
`apply_category_c_actions` (RC3c, Playwright/Marionette per-user containers)
and `apply_category_d_actions` (RC3d, stateless shared containers). Each
consumes the RC1 desired-state list, mutates its own `*ExistingState` in
place, and is documented as safe to "run twice on the same state to assert
idempotency".

A reconcile PASS here is "run all four layers once". This module drives that
combined pass with Hypothesis:

  1. Generate a random world — a set of users, each opted into a random
     subset of MCPs across all four categories (DBMCP opt-ins carry random
     project lists). The desired-state stays CONSTANT for the whole test —
     PRD §8.2's premise is "no opt-in changes".
  2. Run one converging pass.
  3. Run 99 MORE passes (100 total). Each pass shuffles BOTH the desired-entry
     list AND the order the four category layers run in — "random order".
  4. Assert every post-convergence pass is a true no-op: it emits ZERO
     `ActionRecord`s and leaves a byte-identical state snapshot — the
     fixed point never moves.

A second property asserts convergence is ORDER-INDEPENDENT: two fully
independent reconcile sessions fed the same opt-ins (but shuffled
differently) converge to the same state — including identical port
allocations, because every layer sorts its create plan internally.

All side effects are faked: a recording `FakeDocker` (every `docker`
shell-out returns success), a recording `FakeSentinelCaller`, a recording
`FakeWindowsBridge`, and `tempfile` dirs for the on-disk vault/palace/volume
roots. No real Docker daemon, no real network.
"""
from __future__ import annotations

import random
import tempfile
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import pytest
from hypothesis import given, settings
from hypothesis import strategies as st

from openhands.server.mcp_catalog.per_user_category_a_actions import (
    CategoryARuntime,
    CategoryAExistingState,
    apply_category_a_actions,
)
from openhands.server.mcp_catalog.per_user_category_b_actions import (
    CategoryBRuntime,
    CategoryBExistingState,
    RangePortAllocator,
    apply_category_b_actions,
)
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    CategoryCRuntime,
    CategoryCExistingState,
    AvdInfo,
    apply_category_c_actions,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.per_user_category_d_actions import (
    CategoryDMcpConfig,
    CategoryDRuntime,
    CategoryDExistingState,
    apply_category_d_actions,
)
from openhands.server.mcp_catalog.per_user_desired_state import (
    DesiredStateEntry,
    PerUserContainerEntry,
    PerUserPerProjectContainerEntry,
    PerUserResourceEntry,
    SharedContainerEntry,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── The world model ─────────────────────────────────────────────────────────

# A small pool of valid `user_safe_id`s — every value matches the strict
# `^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` regex all four layers validate against, so
# no layer ever emits a SKIP_INVALID_* record. Adversarial ids are already
# covered by each category's own test module; RC4 isolates the idempotency
# property of the REAL create/archive/delete operations.
USERS: tuple[str, ...] = ('joseph-lewis', 'brother', 'alice', 'bob-2', 'carol3')
PROJECTS: tuple[str, ...] = ('prod', 'staging', 'dev-1')

CAT_A_MCPS: tuple[str, ...] = ('obsidian', 'mempalace', 'sentinel')
CAT_B_MCPS: tuple[str, ...] = ('dbmcp',)
CAT_C_MCPS: tuple[str, ...] = ('playwright', 'marionette')
CAT_D_MCPS: tuple[str, ...] = ('shadcn', 'magic')
ALL_MCPS: tuple[str, ...] = CAT_A_MCPS + CAT_B_MCPS + CAT_C_MCPS + CAT_D_MCPS

# Informational `resource_type` strings on the desired-state entries — the
# value is logged only; it does not affect any create/remove decision.
_A_RESOURCE_TYPE = {
    'obsidian': 'vault_dir',
    'mempalace': 'palace_dir',
    'sentinel': 'sentinel_project_prefix',
}
_C_RESOURCE_TYPE = {
    'playwright': 'container_per_user',
    'marionette': 'emulator_avd',
}

# A single deterministic UTC `now` — pins category A's archive reaper so its
# DELETE phase is a stable function of the (empty) archive set.
_FIXED_NOW = datetime(2026, 5, 21, 14, 30, 0, tzinfo=timezone.utc)


# ─── Fakes ───────────────────────────────────────────────────────────────────


@dataclass
class FakeDocker:
    """Records every `docker` shell-out; every subcommand reports success.

    Shared by all four category layers in a combined pass. `run`/`rm` always
    return rc=0 so the happy-path create/remove logic runs to completion;
    `ps` returns empty (the layers are driven from explicit state here, not a
    cold-boot scan).
    """

    calls: list[list[str]] = field(default_factory=list)

    def __call__(
        self,
        argv: list[str],
        *,
        cwd: Path | None = None,
        timeout: Any = None,
    ) -> CompletedRun:
        self.calls.append(list(argv))
        return CompletedRun(0)


@dataclass
class FakeSentinelCaller:
    """Records category-A Sentinel prefix ensure/soft-delete/hard-delete."""

    ensure_calls: list[str] = field(default_factory=list)
    soft_delete_calls: list[str] = field(default_factory=list)
    hard_delete_calls: list[str] = field(default_factory=list)

    def ensure_prefix(self, user_safe_id: str) -> None:
        self.ensure_calls.append(user_safe_id)

    def soft_delete_prefix(self, user_safe_id: str) -> None:
        self.soft_delete_calls.append(user_safe_id)

    def hard_delete_prefix(self, user_safe_id: str) -> None:
        self.hard_delete_calls.append(user_safe_id)


@dataclass
class FakeWindowsBridge:
    """Records category-C Marionette AVD clone/delete; deterministic ports."""

    cloned: list[str] = field(default_factory=list)
    deleted: list[str] = field(default_factory=list)
    _ports: dict[str, int] = field(default_factory=dict)

    def clone_avd(self, user_safe_id: str) -> AvdInfo:
        self.cloned.append(user_safe_id)
        if user_safe_id not in self._ports:
            self._ports[user_safe_id] = 5554 + 2 * len(self._ports)
        return AvdInfo(
            avd_name=f'AVD_{user_safe_id}_Pixel6API34',
            adb_port=self._ports[user_safe_id],
        )

    def delete_avd(self, user_safe_id: str) -> None:
        self.deleted.append(user_safe_id)


def _category_d_configs() -> dict[str, CategoryDMcpConfig]:
    """Two hypothetical category-D MCPs (shadcn, magic) — PRD §4.7. No catalog
    YAML carries `isolation.category: D` yet, so the test injects its own."""
    return {
        'shadcn': CategoryDMcpConfig(
            mcp_name='shadcn', image='oh-mcp-shadcn:latest',
            container_port=8940, host_port=6300,
        ),
        'magic': CategoryDMcpConfig(
            mcp_name='magic', image='oh-mcp-magic:latest',
            container_port=8941, host_port=6301,
        ),
    }


# ─── The combined reconcile ──────────────────────────────────────────────────


@dataclass
class _ReconcileWorld:
    """One reconcile session — the four layers' state + runtimes, the constant
    desired-state list, and the recording fakes they all share."""

    desired_entries: list[DesiredStateEntry]

    state_a: CategoryAExistingState
    state_b: CategoryBExistingState
    state_c: CategoryCExistingState
    state_d: CategoryDExistingState

    runtime_a: CategoryARuntime
    runtime_b: CategoryBRuntime
    runtime_c: CategoryCRuntime
    runtime_d: CategoryDRuntime

    docker: FakeDocker
    sentinel: FakeSentinelCaller
    bridge: FakeWindowsBridge


def _build_desired_entries(
    spec: dict[str, dict[str, list[str]]],
) -> list[DesiredStateEntry]:
    """Build the RC1 desired-state list from an opt-in `spec`.

    `spec` maps `user_safe_id -> {"mcps": [...], "projects": [...]}`. The
    mapping below mirrors the PRD §8.1 pseudocode exactly: category A and D
    each emit one shared `SharedContainerEntry` per MCP (deduped across
    users), category A additionally a `PerUserResourceEntry` per user,
    category B a `PerUserPerProjectContainerEntry` per (user, project), and
    category C a `PerUserContainerEntry` per user.
    """
    entries: list[DesiredStateEntry] = []
    shared_seen: set[str] = set()
    for user, opts in spec.items():
        for mcp in opts['mcps']:
            if mcp in CAT_A_MCPS:
                if mcp not in shared_seen:
                    entries.append(SharedContainerEntry(mcp))
                    shared_seen.add(mcp)
                entries.append(
                    PerUserResourceEntry(mcp, user, _A_RESOURCE_TYPE[mcp])
                )
            elif mcp in CAT_B_MCPS:
                for project in opts['projects']:
                    entries.append(
                        PerUserPerProjectContainerEntry(mcp, user, project)
                    )
            elif mcp in CAT_C_MCPS:
                entries.append(
                    PerUserContainerEntry(mcp, user, _C_RESOURCE_TYPE[mcp])
                )
            elif mcp in CAT_D_MCPS:
                if mcp not in shared_seen:
                    entries.append(SharedContainerEntry(mcp))
                    shared_seen.add(mcp)
    return entries


def _build_world(
    spec: dict[str, dict[str, list[str]]],
    base_dir: Path,
) -> _ReconcileWorld:
    """Materialise a fresh reconcile session for `spec` rooted at `base_dir`.

    Pre-creates the per-user-per-project DBMCP secrets `.env` files the
    category-B layer requires — without them RC3b emits SKIP_MISSING_SECRETS
    instead of provisioning, so the idempotency of the real create path would
    never be exercised.
    """
    vault_root = base_dir / 'vaults'
    palace_root = base_dir / 'palaces'
    secrets_root = base_dir / 'secrets'
    pw_root = base_dir / 'playwright'
    mar_root = base_dir / 'marionette'
    for d in (vault_root, palace_root, secrets_root, pw_root, mar_root):
        d.mkdir(parents=True, exist_ok=True)

    # Seed DBMCP credential files for every (user, project) opted into dbmcp.
    for user, opts in spec.items():
        if 'dbmcp' not in opts['mcps']:
            continue
        for project in opts['projects']:
            env_file = secrets_root / user / 'dbmcp' / f'{project}.env'
            env_file.parent.mkdir(parents=True, exist_ok=True)
            env_file.write_text('DBMCP_TARGETS=Server=db;User=sa;Password=x;\n')

    docker = FakeDocker()
    sentinel = FakeSentinelCaller()
    bridge = FakeWindowsBridge()

    return _ReconcileWorld(
        desired_entries=_build_desired_entries(spec),
        state_a=CategoryAExistingState(),
        state_b=CategoryBExistingState(),
        state_c=CategoryCExistingState(),
        state_d=CategoryDExistingState(),
        runtime_a=CategoryARuntime(
            vault_root=vault_root,
            palace_root=palace_root,
            sentinel_caller=sentinel,
            clock=lambda: _FIXED_NOW,
            docker_runner=docker,
        ),
        runtime_b=CategoryBRuntime(
            secrets_root=secrets_root,
            docker_runner=docker,
            port_allocator=RangePortAllocator(lo=5000, hi=5999),
        ),
        runtime_c=CategoryCRuntime(
            mcp_configs=default_category_c_configs(
                playwright_data_root=pw_root,
                marionette_data_root=mar_root,
            ),
            docker_runner=docker,
            windows_bridge=bridge,
        ),
        runtime_d=CategoryDRuntime(
            mcp_configs=_category_d_configs(),
            docker_runner=docker,
        ),
        docker=docker,
        sentinel=sentinel,
        bridge=bridge,
    )


def _combined_reconcile(world: _ReconcileWorld, rng: random.Random) -> list[Any]:
    """One full reconcile pass — all four category layers, in random order.

    The desired-entry list is shuffled, and the order the four layers run in
    is shuffled, both from `rng`. Each layer filters the shuffled list down to
    the entry type it owns (category D takes the whole mixed list by design).
    Returns every `ActionRecord` produced across the pass.
    """
    entries = list(world.desired_entries)
    rng.shuffle(entries)

    def _run_a() -> list[Any]:
        return apply_category_a_actions(
            [e for e in entries if isinstance(e, PerUserResourceEntry)],
            world.state_a, world.runtime_a,
        )

    def _run_b() -> list[Any]:
        return apply_category_b_actions(
            [e for e in entries if isinstance(e, PerUserPerProjectContainerEntry)],
            world.state_b, world.runtime_b,
        )

    def _run_c() -> list[Any]:
        return apply_category_c_actions(
            [e for e in entries if isinstance(e, PerUserContainerEntry)],
            world.state_c, world.runtime_c,
        )

    def _run_d() -> list[Any]:
        # Category D consumes the FULL mixed list (it filters internally).
        return apply_category_d_actions(entries, world.state_d, world.runtime_d)

    layers = [_run_a, _run_b, _run_c, _run_d]
    rng.shuffle(layers)

    actions: list[Any] = []
    for layer in layers:
        actions.extend(layer())
    return actions


def _snapshot(world: _ReconcileWorld) -> tuple:
    """A hashable, comparable canonical snapshot of all four layers' state.

    Covers every persisted resource — vault/palace dirs, sentinel prefixes,
    archives, every per-user(-per-project) container with its identity AND
    allocated port, and every port allocator's registry — so a drift in any
    of them (including a re-allocated port) fails the equality assertion.
    """
    a = world.state_a
    b = world.state_b
    c = world.state_c
    d = world.state_d
    return (
        ('A.vaults', tuple(sorted(a.existing_vault_dirs))),
        ('A.palaces', tuple(sorted(a.existing_palace_dirs))),
        ('A.sentinel', tuple(sorted(a.existing_sentinel_prefixes))),
        ('A.archives', tuple(sorted(
            (r.mcp_name, r.user_safe_id, r.archived_at.isoformat())
            for r in a.archives
        ))),
        ('B.containers', tuple(sorted(
            (name, i.mcp_name, i.user_safe_id, i.project_safe_id, i.port)
            for name, i in b.existing_containers.items()
        ))),
        ('B.ports', tuple(sorted(world.runtime_b.port_allocator.in_use.items()))),
        ('C.containers', tuple(sorted(
            (name, i.mcp_name, i.user_safe_id, i.port)
            for name, i in c.existing_containers.items()
        ))),
        ('C.ports', tuple(sorted(
            (mcp, tuple(sorted(getattr(alloc, 'in_use', {}).items())))
            for mcp, alloc in world.runtime_c.port_allocators.items()
        ))),
        ('D.containers', tuple(sorted(
            (name, i.mcp_name) for name, i in d.existing_containers.items()
        ))),
    )


# ─── Hypothesis strategy ─────────────────────────────────────────────────────


@st.composite
def opt_in_specs(draw: st.DrawFn) -> dict[str, dict[str, list[str]]]:
    """Generate a random opt-in world.

    A subset of users; each opted into a random subset of all MCPs; a DBMCP
    opt-in carries a non-empty random subset of projects (an empty project
    list would make RC3b a no-op for that user — uninteresting here).
    """
    users = draw(st.lists(
        st.sampled_from(USERS), unique=True, min_size=0, max_size=len(USERS),
    ))
    spec: dict[str, dict[str, list[str]]] = {}
    for user in users:
        mcps = draw(st.lists(
            st.sampled_from(ALL_MCPS), unique=True,
            min_size=0, max_size=len(ALL_MCPS),
        ))
        projects: list[str] = []
        if 'dbmcp' in mcps:
            projects = draw(st.lists(
                st.sampled_from(PROJECTS), unique=True,
                min_size=1, max_size=len(PROJECTS),
            ))
        spec[user] = {'mcps': mcps, 'projects': projects}
    return spec


# ─── Property: idempotent over 100 random-order passes ───────────────────────


@settings(max_examples=60, deadline=None)
@given(spec=opt_in_specs())
def test_reconcile_is_idempotent_over_100_random_order_passes(
    spec: dict[str, dict[str, list[str]]],
) -> None:
    """PRD §8.2 — run the reconciler 100 times in random order; state stays at
    the same fixed point and every post-convergence pass is a true no-op."""
    with tempfile.TemporaryDirectory() as td:
        world = _build_world(spec, Path(td))

        # Pass 1 — converge from the empty initial state.
        _combined_reconcile(world, random.Random(1))
        fixed_point = _snapshot(world)

        # Passes 2..100 — each with a fresh random entry + layer ordering.
        for pass_no in range(2, 101):
            actions = _combined_reconcile(world, random.Random(pass_no))

            # A converged reconcile with no opt-in changes emits NOTHING:
            # every create is skipped (resource exists), every remove is
            # skipped (still desired). Any record here is an idempotency bug.
            assert actions == [], (
                f'pass {pass_no} emitted {len(actions)} action(s) on an '
                f'already-converged state: {actions}'
            )

            # ...and the persisted state never moves off the fixed point.
            assert _snapshot(world) == fixed_point, (
                f'state drifted on pass {pass_no}'
            )


# ─── Property: convergence is order-independent ──────────────────────────────


@settings(max_examples=40, deadline=None)
@given(spec=opt_in_specs())
def test_convergence_is_order_independent(
    spec: dict[str, dict[str, list[str]]],
) -> None:
    """Two independent reconcile sessions fed the SAME opt-ins but shuffled
    differently converge to a byte-identical state — including identical port
    allocations, since every layer sorts its create plan internally."""
    with tempfile.TemporaryDirectory() as td1, tempfile.TemporaryDirectory() as td2:
        world1 = _build_world(spec, Path(td1))
        world2 = _build_world(spec, Path(td2))

        # Different shuffle seeds — and several passes each, so any transient
        # order sensitivity would surface.
        for pass_no in range(1, 6):
            _combined_reconcile(world1, random.Random(pass_no))
            _combined_reconcile(world2, random.Random(1000 + pass_no))

        snap1 = _snapshot(world1)
        snap2 = _snapshot(world2)
        # The temp-dir prefixes differ between the two sessions; compare every
        # snapshot field EXCEPT the absolute-path-bearing ones, which are
        # equal up to that prefix. Vault/palace/sentinel/port state carry no
        # absolute paths, so compare those directly.
        path_free = {'A.vaults', 'A.palaces', 'A.sentinel', 'B.ports',
                     'C.ports', 'D.containers'}
        fields1 = {k: v for k, v in snap1}
        fields2 = {k: v for k, v in snap2}
        for key in path_free:
            assert fields1[key] == fields2[key], (
                f'order-dependent divergence in {key}: '
                f'{fields1[key]} != {fields2[key]}'
            )
        # Container identities (sans the temp-dir-free fields above) must
        # match on count and on every non-path component.
        assert len(fields1['B.containers']) == len(fields2['B.containers'])
        assert len(fields1['C.containers']) == len(fields2['C.containers'])
        b1 = [(n, m, u, p, port) for (n, m, u, p, port) in fields1['B.containers']]
        b2 = [(n, m, u, p, port) for (n, m, u, p, port) in fields2['B.containers']]
        assert b1 == b2
        c1 = [(n, m, u, port) for (n, m, u, port) in fields1['C.containers']]
        c2 = [(n, m, u, port) for (n, m, u, port) in fields2['C.containers']]
        assert c1 == c2


# ─── Explicit examples (fast, deterministic regression anchors) ──────────────


def test_empty_world_is_a_stable_no_op() -> None:
    """No users / no opt-ins — every pass is empty, the state never moves."""
    with tempfile.TemporaryDirectory() as td:
        world = _build_world({}, Path(td))
        _combined_reconcile(world, random.Random(1))
        fixed_point = _snapshot(world)
        for pass_no in range(2, 101):
            assert _combined_reconcile(world, random.Random(pass_no)) == []
        assert _snapshot(world) == fixed_point


def test_dense_world_across_all_four_categories_is_idempotent() -> None:
    """A hand-built world exercising all four categories at once: two users
    opted into every MCP, with multi-project DBMCP. 100 random-order passes
    after convergence emit nothing and never move the fixed point."""
    spec = {
        'joseph-lewis': {
            'mcps': list(ALL_MCPS),
            'projects': ['prod', 'staging'],
        },
        'brother': {
            'mcps': list(ALL_MCPS),
            'projects': ['dev-1'],
        },
    }
    with tempfile.TemporaryDirectory() as td:
        world = _build_world(spec, Path(td))
        first = _combined_reconcile(world, random.Random(1))
        # Convergence pass actually did work — sanity check the test exercises
        # real create paths, not a vacuous no-op.
        assert any(getattr(a, 'success', True) for a in first)
        assert world.docker.calls, 'expected docker create calls on pass 1'
        fixed_point = _snapshot(world)

        for pass_no in range(2, 101):
            assert _combined_reconcile(world, random.Random(pass_no)) == []
            assert _snapshot(world) == fixed_point
