"""Integration test for T-MP-34 (PRD §7.3 / AC-PU-6) — opt-OUT cleanup.

The mirror image of the two-user opt-IN keystone (`test_background_reconciler
_two_users.py`): there, two users opt in and four per-user containers come up.
Here we start from that provisioned state and then **user B un-opts** both of
their MCPs — Obsidian and Playwright — and assert the next `reconciler_tick`
TEARS THEM DOWN per each YAML's `cleanup_on_optout.strategy`, while leaving
user A's containers (and storage) completely untouched (no cross-talk).

Opt-out is LEVEL-TRIGGERED, not event-triggered: there is no "remove" job: we
simply rewrite user B's settings JSON to drop the opt-ins, and the next tick's
`build_desired_state` no longer lists B's containers, so `apply_category_c
_actions` diffs them against the still-live `docker ps` state and removes them.

The two MCPs exercise the two opt-out cleanup shapes that actually delete vs.
preserve per-user storage:

  * **Playwright** → `hard_delete_immediate` (BIND volume): `docker rm -f` the
    container, then `shutil.rmtree` the per-user host bind dir
    `${playwright_data_root}/${user}` and release the port. Ephemeral — nothing
    is kept.
  * **Obsidian** → `container_hard_then_vault_archive` (NONE volume kind): the
    container is `docker rm -f`'d, but the user's vault lives on the Windows
    host and is reached over the REST bridge, so there is no per-user volume for
    the reconciler to delete — it is "archived" by being left alone. (The
    tracker line's shorthand "archive_then_delete" refers to this
    vault-archive-then-eventual-GC intent; the IMPLEMENTED strategy enum is
    `VAULT_ARCHIVE` / `container_hard_then_vault_archive`, and the assertions
    below pin the implemented behaviour: container gone, NO volume touched.)

This is the in-loop, DockerRunner-stubbed variant of AC-PU-6. The real-docker
variant (the container actually disappearing from `docker ps` + the bind dir
gone on the host) is Joseph's E2E job per Phase 6 (T-MP-47).
"""
from __future__ import annotations

import asyncio
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest
import yaml

from openhands.server.mcp_catalog.background_reconciler import reconciler_tick
from openhands.server.mcp_catalog.per_user_category_c_actions import (
    ActionKind,
    CategoryCRuntime,
    default_category_c_configs,
)
from openhands.server.mcp_catalog.reconciler import CompletedRun

pytestmark = pytest.mark.integration


# ─── Argv parsing helpers (a `docker run`/`-p`/`-v` argv is flag/value pairs) ─


def _flag_value(argv: list[str], flag: str) -> str | None:
    """First value following `flag` in `argv`, or None."""
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None


def _flag_values(argv: list[str], flag: str) -> list[str]:
    """Every value following each occurrence of `flag` in `argv`."""
    out: list[str] = []
    for i, tok in enumerate(argv):
        if tok == flag and i + 1 < len(argv):
            out.append(argv[i + 1])
    return out


# ─── Stateful fake docker — replays created containers through `docker ps` ────


@dataclass
class StatefulFakeDocker:
    """Records every docker shell-out AND tracks live containers + volumes.

    Identical in spirit to the `test_background_reconciler_two_users` stub: `run`
    registers the container under its `--name` with a synthesised `docker ps`
    Ports column derived from its `-p 127.0.0.1:<host>:<cport>` publish, `ps`
    replays those registrations so a later tick's cold-boot scan recovers them,
    and `rm` removes the named container. The opt-OUT path leans on `rm`: the
    removed container must DISAPPEAR from the replayed `docker ps` so the tick
    after it stays idempotent (nothing left to remove).
    """

    calls: list[list[str]] = field(default_factory=list)
    containers: dict[str, str] = field(default_factory=dict)  # name -> Ports col
    named_volumes: set[str] = field(default_factory=set)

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
            name = _flag_value(argv, '--name')
            ports = ''
            pub = _flag_value(argv, '-p')  # e.g. 127.0.0.1:8700:8765
            if pub:
                host_part, _, cport = pub.rpartition(':')
                ports = f'{host_part}->{cport}/tcp'  # 127.0.0.1:8700->8765/tcp
            for mount in _flag_values(argv, '-v'):
                src = mount.split(':', 1)[0]
                if not src.startswith('/'):  # named volume, not a host bind path
                    self.named_volumes.add(src)
            if name:
                self.containers[name] = ports
            return CompletedRun(0)
        if sub == 'ps':
            out = '\n'.join(f'{n}|{p}' for n, p in sorted(self.containers.items()))
            return CompletedRun(0, stdout=out)
        if sub == 'rm':
            self.containers.pop(argv[-1], None)  # `docker rm -f <name>`
            return CompletedRun(0)
        return CompletedRun(0)

    def runs(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'run']

    def rms(self) -> list[list[str]]:
        return [c for c in self.calls if len(c) > 1 and c[1] == 'rm']


# ─── Fixture builders ─────────────────────────────────────────────────────────

USER_A = 'alice'
USER_B = 'bob'

ALICE_CONTAINERS = {'oh-mcp-mempalace-alice', 'oh-mcp-sentinel-alice'}
BOB_CONTAINERS = {'oh-mcp-obsidian-bob', 'oh-mcp-playwright-bob'}
ALL_CONTAINERS = ALICE_CONTAINERS | BOB_CONTAINERS


def _write_catalog_yaml(catalog_dir: Path, name: str, rtype: str) -> None:
    """Minimal category-C catalog entry — desired-state reads only category +
    per_user_resource.type; the launch shape comes from the runtime configs."""
    body: dict[str, Any] = {
        'name': name,
        'image': f'pockethands-mcp-{name}:from-catalog',
        'port': 9000,
        'description': f'fixture entry for {name}',
        'isolation': {
            'category': 'C',
            'per_user_resource': {'type': rtype, 'template': '${user_safe_id}/'},
        },
    }
    (catalog_dir / f'{name}.yml').write_text(yaml.safe_dump(body))


def _write_settings_json(settings_dir: Path, user_safe_id: str, opt_ins: list[str]) -> None:
    """(Re)write a user's settings JSON. Rewriting with a SHORTER `opt_ins` list
    is exactly how a user opts out — the reconcile is level-triggered off it."""
    (settings_dir / f'{user_safe_id}.json').write_text(json.dumps({
        'user_id': user_safe_id,
        'agent_settings': {
            'mcp_opt_ins': opt_ins,
            'mcp_resources': {},
            'mcp_opt_in_history': [],
        },
    }))


def _build_fixture(tmp_path: Path) -> tuple[Path, Path, Path, CategoryCRuntime, StatefulFakeDocker]:
    """Two-user opt-in fixture: A→mempalace+sentinel, B→obsidian+playwright."""
    catalog_dir = tmp_path / 'catalog'
    catalog_dir.mkdir()
    _write_catalog_yaml(catalog_dir, 'mempalace', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'sentinel', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'obsidian', 'container_per_user')
    _write_catalog_yaml(catalog_dir, 'playwright', 'container_per_user')

    settings_dir = tmp_path / 'settings'
    settings_dir.mkdir()
    _write_settings_json(settings_dir, USER_A, ['mempalace', 'sentinel'])
    _write_settings_json(settings_dir, USER_B, ['obsidian', 'playwright'])

    docker = StatefulFakeDocker()
    runtime = CategoryCRuntime(
        # Point the BIND data roots (playwright/sentinel) at tmp_path so the
        # per-user `mkdir` (create) and `rmtree` (hard-delete opt-out) land
        # under the test sandbox, not the production `/data`.
        mcp_configs=default_category_c_configs(
            playwright_data_root=tmp_path / 'playwright',
            marionette_data_root=tmp_path / 'marionette',
            sentinel_data_root=tmp_path / 'sentinel',
        ),
        docker_runner=docker,
    )
    queue_path = tmp_path / 'reconciler-queue.json'
    return settings_dir, catalog_dir, queue_path, runtime, docker


def _tick(settings_dir: Path, catalog_dir: Path, runtime: CategoryCRuntime, queue_path: Path) -> Any:
    return asyncio.run(reconciler_tick(
        settings_dir=settings_dir,
        catalog_dir=catalog_dir,
        runtime=runtime,
        queue_path=queue_path,
    ))


# ─── Headline: B opts out → both B containers torn down per their strategies ──


def test_opt_out_removes_both_user_b_containers_with_correct_cleanup(tmp_path: Path) -> None:
    """B un-opts Obsidian + Playwright → next tick removes both, alice intact."""
    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)

    # Tick 1 — cold boot provisions all four containers (the opt-IN baseline).
    first = _tick(settings_dir, catalog_dir, runtime, queue_path)
    assert first.ok
    assert set(docker.containers) == ALL_CONTAINERS
    assert all(a.kind is ActionKind.CREATE_C_CONTAINER for a in first.actions)
    playwright_dir = tmp_path / 'playwright' / USER_B
    sentinel_dir = tmp_path / 'sentinel' / USER_A
    assert playwright_dir.is_dir()  # BIND dir created on the opt-in
    assert sentinel_dir.is_dir()    # alice's BIND dir, must survive opt-out
    rms_before = len(docker.rms())

    # ── User B opts OUT of BOTH MCPs (rewrite settings to an empty opt-in). ──
    _write_settings_json(settings_dir, USER_B, [])

    # Tick 2 — opt-out reconcile.
    second = _tick(settings_dir, catalog_dir, runtime, queue_path)
    assert second.ok and second.error is None

    # Desired state is now just alice's two containers.
    assert second.desired_containers == 2

    # Exactly two REMOVE actions, both successful, no creates this tick.
    assert len(second.actions) == 2
    assert all(a.kind is ActionKind.REMOVE_C_CONTAINER for a in second.actions)
    assert all(a.success for a in second.actions)
    assert second.failed() == []
    removed_names = {a.container_name for a in second.actions}
    assert removed_names == BOB_CONTAINERS

    # Live docker state: bob's two containers are gone; alice's two remain.
    assert set(docker.containers) == ALICE_CONTAINERS

    # Both removals went through `docker rm -f <name>` (and only bob's).
    rm_targets = {c[-1] for c in docker.rms()[rms_before:]}
    assert rm_targets == BOB_CONTAINERS
    for c in docker.rms()[rms_before:]:
        assert c[:3] == ['docker', 'rm', '-f']

    by_container = {a.container_name: a for a in second.actions}

    # ── Playwright: hard_delete_immediate (BIND) — bind dir is rmtree'd. ──
    pw = by_container['oh-mcp-playwright-bob']
    assert pw.mcp_name == 'playwright'
    assert pw.volume_path == str(playwright_dir)  # the dir it cleaned up
    assert pw.volume_name is None
    assert not playwright_dir.exists()             # hard delete actually removed it
    assert 6000 <= (pw.port or 0) <= 6099          # the freed port was recovered

    # ── Obsidian: container_hard_then_vault_archive (NONE vol) — vault left be. ──
    obs = by_container['oh-mcp-obsidian-bob']
    assert obs.mcp_name == 'obsidian'
    assert obs.volume_path is None   # no per-user volume; vault on Windows host
    assert obs.volume_name is None
    assert 3000 <= (obs.port or 0) <= 3099

    # ── No cross-talk: alice's storage is untouched by bob's opt-out. ──
    assert sentinel_dir.is_dir()
    assert 'oh-mcp-mempalace-alice-data' in docker.named_volumes


def test_opt_out_is_idempotent_after_teardown(tmp_path: Path) -> None:
    """Re-running the tick after B's opt-out takes NO further action (AC-PU-5).

    Once bob's containers are gone from the replayed `docker ps`, a third tick
    sees only alice's two desired containers already live — zero creates, zero
    removes — so the teardown does not thrash.
    """
    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)

    _tick(settings_dir, catalog_dir, runtime, queue_path)          # opt-in
    _write_settings_json(settings_dir, USER_B, [])
    _tick(settings_dir, catalog_dir, runtime, queue_path)          # opt-out
    assert set(docker.containers) == ALICE_CONTAINERS

    for _ in range(2):
        again = _tick(settings_dir, catalog_dir, runtime, queue_path)
        assert again.ok and again.error is None
        assert again.desired_containers == 2
        assert again.actions == []                                  # nothing to do
        assert set(docker.containers) == ALICE_CONTAINERS


def test_partial_opt_out_removes_only_the_dropped_mcp(tmp_path: Path) -> None:
    """B drops ONLY Playwright but keeps Obsidian → only Playwright is removed.

    Guards the diff granularity: opt-out is per-(user, mcp), not all-or-nothing
    for a user. Obsidian-bob stays live; its BIND-less storage is never touched.
    """
    settings_dir, catalog_dir, queue_path, runtime, docker = _build_fixture(tmp_path)

    _tick(settings_dir, catalog_dir, runtime, queue_path)          # opt-in (4 up)
    assert set(docker.containers) == ALL_CONTAINERS
    playwright_dir = tmp_path / 'playwright' / USER_B
    assert playwright_dir.is_dir()

    # B keeps Obsidian, drops Playwright.
    _write_settings_json(settings_dir, USER_B, ['obsidian'])

    report = _tick(settings_dir, catalog_dir, runtime, queue_path)
    assert report.ok
    assert report.desired_containers == 3                          # A:2 + B:obsidian
    assert len(report.actions) == 1
    only = report.actions[0]
    assert only.kind is ActionKind.REMOVE_C_CONTAINER
    assert only.container_name == 'oh-mcp-playwright-bob'
    assert only.success

    assert set(docker.containers) == ALICE_CONTAINERS | {'oh-mcp-obsidian-bob'}
    assert not playwright_dir.exists()                             # hard-deleted
